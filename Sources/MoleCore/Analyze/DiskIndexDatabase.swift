import Darwin
import Foundation
import SQLite3

// MARK: - SQLite On-Disk Index Database (Stage p17)

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// C-callable SQLite scalar function `mole_contains_fold(haystack, needle)` matching
/// `AnalyzeListPagination`'s case-insensitive + diacritic-insensitive substring match.
private func moleSQLiteContainsFold(
    _ context: OpaquePointer?,
    _ argc: Int32,
    _ argv: UnsafeMutablePointer<OpaquePointer?>?
) {
    guard argc == 2, let argv,
          let rawHaystack = sqlite3_value_text(argv[0]),
          let rawNeedle = sqlite3_value_text(argv[1])
    else {
        sqlite3_result_int(context, 0)
        return
    }
    let haystack = String(cString: rawHaystack)
    let needle = String(cString: rawNeedle)
    if needle.isEmpty {
        sqlite3_result_int(context, 1)
        return
    }
    let matched = haystack.range(of: needle, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    sqlite3_result_int(context, matched ? 1 : 0)
}

public struct DiskIndexNodeRow: Sendable, Equatable {
    public let id: Int64
    public let parent: Int64
    public let name: String
    public let flags: Int64
    public let device: UInt64
    public let inode: UInt64
    public let mtimeSec: Int64
    public let mtimeNsec: Int64
    public let allocatedBytes: Int64
    public let apparentBytes: Int64
    public let fileCount: Int64

    public var isDir: Bool { DiskIndexNodeFlags.isDir(flags) }
    public var scanStatus: ScanStatus { DiskIndexNodeFlags.scanStatus(flags) }
    public var category: DiskItemCategory { DiskIndexNodeFlags.category(flags) }
    public var isHardLink: Bool { DiskIndexNodeFlags.isHardLink(flags) }

    public init(
        id: Int64,
        parent: Int64,
        name: String,
        flags: Int64,
        device: UInt64,
        inode: UInt64,
        mtimeSec: Int64,
        mtimeNsec: Int64,
        allocatedBytes: Int64,
        apparentBytes: Int64,
        fileCount: Int64
    ) {
        self.id = id
        self.parent = parent
        self.name = name
        self.flags = flags
        self.device = device
        self.inode = inode
        self.mtimeSec = mtimeSec
        self.mtimeNsec = mtimeNsec
        self.allocatedBytes = allocatedBytes
        self.apparentBytes = apparentBytes
        self.fileCount = fileCount
    }
}

public struct DiskIndexAggregateBucket: Sendable, Equatable {
    public let category: DiskItemCategory
    public let fileCount: Int64
    public let allocatedBytes: Int64
    public let apparentBytes: Int64

    public init(
        category: DiskItemCategory,
        fileCount: Int64,
        allocatedBytes: Int64,
        apparentBytes: Int64
    ) {
        self.category = category
        self.fileCount = fileCount
        self.allocatedBytes = allocatedBytes
        self.apparentBytes = apparentBytes
    }
}

/// Compact WAL-mode SQLite database backing a single scan root/volume.
///
/// Design highlights (inspired by DiskTree `index.rs` + adapted for persistence & low RSS):
/// - `mmap_size = 0`, `cache_size = -8192` (~8 MB cap), `temp_store = FILE` to keep RSS bounded.
/// - Stores directories fully; compacts small files into `dir_aggregates` per category so
///   totals, all 3 measure modes, and p16 category breakdowns stay exact while DB stays compact.
/// - Schema versioned via `PRAGMA user_version`; mismatches/corruption trigger clean recreate.
public final class DiskIndexDatabase: @unchecked Sendable {
    public static let schemaVersion: Int32 = 1
    public static let ownPartialFlagBit: Int64 = 1 << 8

    public let databaseURL: URL
    private let lock = NSRecursiveLock()
    private var db: OpaquePointer?

    // Cached prepared statements for hot paths (finalized on close/deinit)
    private var stmtInsertNode: OpaquePointer?
    private var stmtInsertNodeAuto: OpaquePointer?
    private var stmtUpdateDirMeta: OpaquePointer?
    private var stmtUpsertAggregate: OpaquePointer?
    private var stmtDeleteDirDirectFiles: OpaquePointer?
    private var stmtDeleteDirAggregates: OpaquePointer?
    private var stmtChildSums: OpaquePointer?
    private var stmtAggSums: OpaquePointer?
    private var stmtUpdateDirRollup: OpaquePointer?
    private var stmtLookupChild: OpaquePointer?
    private var stmtSelectNodeByID: OpaquePointer?
    private var stmtInsertHardLink: OpaquePointer?
    private var stmtInsertUnreadable: OpaquePointer?

    private init(databaseURL: URL, db: OpaquePointer) {
        self.databaseURL = databaseURL
        self.db = db
    }

    deinit {
        close()
    }

    // MARK: - Open / Schema Version / Recreate

    public static func openOrCreate(
        at url: URL,
        resetIfVersionMismatch: Bool = true
    ) throws -> DiskIndexDatabase {
        let parentDir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parentDir, withIntermediateDirectories: true)

        do {
            let opened = try openInternal(at: url, createIfMissing: true)
            let version = try opened.readUserVersionUnlocked()
            if version == 0 {
                try opened.initializeSchemaUnlocked()
                return opened
            }
            if version == schemaVersion && opened.hasRequiredTablesUnlocked() {
                try opened.applyRuntimePragmasUnlocked()
                return opened
            }
            opened.close()
            guard resetIfVersionMismatch else {
                throw DiskIndexError.corruptOrIncompatibleSchema("user_version=\(version), expected=\(schemaVersion)")
            }
        } catch let err as DiskIndexError {
            guard resetIfVersionMismatch else { throw err }
        } catch {
            guard resetIfVersionMismatch else { throw error }
        }

        // Clean recreate on schema version mismatch or corruption
        removeDatabaseFilesUnchecked(at: url)
        let recreated = try openInternal(at: url, createIfMissing: true)
        try recreated.initializeSchemaUnlocked()
        return recreated
    }

    /// Opens an existing index database for inspection/reading without recreating on mismatch.
    public static func openExisting(at url: URL) throws -> DiskIndexDatabase {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw DiskIndexError.openFailed("文件不存在：\(url.path)")
        }
        let opened = try openInternal(at: url, createIfMissing: false)
        let version = try opened.readUserVersionUnlocked()
        guard version == schemaVersion, opened.hasRequiredTablesUnlocked() else {
            opened.close()
            throw DiskIndexError.corruptOrIncompatibleSchema("user_version=\(version), expected=\(schemaVersion)")
        }
        try opened.applyRuntimePragmasUnlocked()
        return opened
    }

    private static func openInternal(at url: URL, createIfMissing: Bool) throws -> DiskIndexDatabase {
        var handle: OpaquePointer?
        let openFlags = SQLITE_OPEN_READWRITE | (createIfMissing ? SQLITE_OPEN_CREATE : 0) | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(url.path, &handle, openFlags, nil)
        guard rc == SQLITE_OK, let validHandle = handle else {
            let msg = handle.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "sqlite3_open_v2 failed (\(rc))"
            if let handle { sqlite3_close_v2(handle) }
            throw DiskIndexError.openFailed(msg)
        }

        sqlite3_busy_timeout(validHandle, 5_000)

        let fnRC = sqlite3_create_function_v2(
            validHandle,
            "mole_contains_fold",
            2,
            SQLITE_UTF8 | SQLITE_DETERMINISTIC,
            nil,
            moleSQLiteContainsFold,
            nil,
            nil,
            nil
        )
        if fnRC != SQLITE_OK {
            let msg = String(cString: sqlite3_errmsg(validHandle))
            sqlite3_close_v2(validHandle)
            throw DiskIndexError.sqlError(code: fnRC, message: msg)
        }

        return DiskIndexDatabase(databaseURL: url, db: validHandle)
    }

    static func removeDatabaseFilesUnchecked(at url: URL) {
        let fm = FileManager.default
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        for path in paths {
            if fm.fileExists(atPath: path) {
                try? fm.removeItem(atPath: path)
            }
        }
    }

    /// Total bytes occupied on disk by the `.sqlite` file plus its `-wal` and `-shm` sidecars.
    public static func totalDiskBytes(at url: URL) -> Int64 {
        let paths = [url.path, url.path + "-wal", url.path + "-shm"]
        var total: Int64 = 0
        for path in paths {
            var st = Darwin.stat()
            if path.withCString({ Darwin.lstat($0, &st) }) == 0 {
                total += max(0, Int64(st.st_size))
            }
        }
        return total
    }

    public func close() {
        lock.lock()
        defer { lock.unlock() }
        finalizeCachedStatementsUnlocked()
        if let db {
            sqlite3_close_v2(db)
            self.db = nil
        }
    }

    private func finalizeCachedStatementsUnlocked() {
        let stmts: [OpaquePointer?] = [
            stmtInsertNode, stmtInsertNodeAuto, stmtUpdateDirMeta, stmtUpsertAggregate,
            stmtDeleteDirDirectFiles, stmtDeleteDirAggregates,
            stmtChildSums, stmtAggSums, stmtUpdateDirRollup,
            stmtLookupChild, stmtSelectNodeByID, stmtInsertHardLink, stmtInsertUnreadable,
        ]
        for s in stmts {
            if let s { sqlite3_finalize(s) }
        }
        stmtInsertNode = nil
        stmtInsertNodeAuto = nil
        stmtUpdateDirMeta = nil
        stmtUpsertAggregate = nil
        stmtDeleteDirDirectFiles = nil
        stmtDeleteDirAggregates = nil
        stmtChildSums = nil
        stmtAggSums = nil
        stmtUpdateDirRollup = nil
        stmtLookupChild = nil
        stmtSelectNodeByID = nil
        stmtInsertHardLink = nil
        stmtInsertUnreadable = nil
    }

    private func applyRuntimePragmasUnlocked() throws {
        try execUnlocked("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA temp_store = FILE;
            PRAGMA mmap_size = 0;
            PRAGMA cache_size = -8192;
            PRAGMA foreign_keys = OFF;
            """)
    }

    private func initializeSchemaUnlocked() throws {
        try execUnlocked("""
            PRAGMA page_size = 4096;
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA temp_store = FILE;
            PRAGMA mmap_size = 0;
            PRAGMA cache_size = -8192;
            PRAGMA foreign_keys = OFF;

            CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY NOT NULL,
                value TEXT NOT NULL
            ) WITHOUT ROWID;

            CREATE TABLE IF NOT EXISTS nodes (
                id INTEGER PRIMARY KEY,
                parent INTEGER NOT NULL,
                name TEXT NOT NULL,
                flags INTEGER NOT NULL,
                dev INTEGER NOT NULL,
                ino INTEGER NOT NULL,
                mtime_sec INTEGER NOT NULL,
                mtime_nsec INTEGER NOT NULL,
                alloc INTEGER NOT NULL,
                apparent INTEGER NOT NULL,
                files INTEGER NOT NULL
            );
            CREATE UNIQUE INDEX IF NOT EXISTS idx_nodes_parent_name ON nodes(parent, name);

            CREATE TABLE IF NOT EXISTS dir_aggregates (
                dir_id INTEGER NOT NULL,
                category INTEGER NOT NULL,
                file_count INTEGER NOT NULL,
                alloc INTEGER NOT NULL,
                apparent INTEGER NOT NULL,
                PRIMARY KEY (dir_id, category)
            ) WITHOUT ROWID;

            CREATE TABLE IF NOT EXISTS unreadable_paths (
                id INTEGER PRIMARY KEY,
                path TEXT NOT NULL,
                reason TEXT NOT NULL,
                errno_code INTEGER NOT NULL,
                is_cloud INTEGER NOT NULL
            );

            CREATE TABLE IF NOT EXISTS hardlinks (
                dev INTEGER NOT NULL,
                ino INTEGER NOT NULL,
                PRIMARY KEY (dev, ino)
            ) WITHOUT ROWID;

            PRAGMA user_version = \(Self.schemaVersion);
            """)
    }

    private func readUserVersionUnlocked() throws -> Int32 {
        let stmt = try prepareUnlocked("PRAGMA user_version;")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else {
            throw lastErrorUnlocked()
        }
        return sqlite3_column_int(stmt, 0)
    }

    public func readUserVersion() throws -> Int32 {
        lock.lock()
        defer { lock.unlock() }
        return try readUserVersionUnlocked()
    }

    private func hasRequiredTablesUnlocked() -> Bool {
        guard let stmt = try? prepareUnlocked(
            "SELECT COUNT(*) FROM sqlite_master WHERE type='table' AND name IN ('meta','nodes','dir_aggregates','unreadable_paths','hardlinks');"
        ) else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return false }
        return sqlite3_column_int(stmt, 0) == 5
    }

    // MARK: - Transactions & Maintenance

    public func withTransaction<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        try execUnlocked("BEGIN IMMEDIATE;")
        do {
            let value = try body()
            try execUnlocked("COMMIT;")
            return value
        } catch {
            _ = try? execUnlocked("ROLLBACK;")
            throw error
        }
    }

    /// Clears all data tables inside the current database to prepare a fresh full scan
    /// without deleting and recreating the file descriptor.
    public func resetAllDataTables() throws {
        lock.lock()
        defer { lock.unlock() }
        try execUnlocked("""
            DELETE FROM nodes;
            DELETE FROM dir_aggregates;
            DELETE FROM unreadable_paths;
            DELETE FROM hardlinks;
            DELETE FROM meta;
            """)
    }

    /// Checkpoints WAL and optionally runs `VACUUM` if freelist pages exceed 20% (or > 1000 pages)
    /// to keep disk footprint minimal on near-full volumes.
    public func checkpointAndCompactIfNeeded(forceVacuum: Bool = false) throws {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        // Finalize all cached statements first so nothing holds a WAL read mark during TRUNCATE.
        finalizeCachedStatementsUnlocked()

        var logFrames: Int32 = 0
        var ckptFrames: Int32 = 0
        _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &ckptFrames)

        let pageCount = querySingleInt64Unlocked("PRAGMA page_count;")
        let freelistCount = querySingleInt64Unlocked("PRAGMA freelist_count;")
        let shouldVacuum = forceVacuum
            || (freelistCount > 1000)
            || (pageCount > 100 && freelistCount * 5 >= pageCount)

        if shouldVacuum {
            try execUnlocked("VACUUM;")
            _ = sqlite3_wal_checkpoint_v2(db, nil, SQLITE_CHECKPOINT_TRUNCATE, &logFrames, &ckptFrames)
        }
        _ = try? execUnlocked("PRAGMA shrink_memory;")
    }

    private func querySingleInt64Unlocked(_ sql: String) -> Int64 {
        guard let stmt = try? prepareUnlocked(sql) else { return 0 }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
        return sqlite3_column_int64(stmt, 0)
    }

    // MARK: - Metadata Read / Write

    public func saveMetadata(_ meta: DiskIndexMetadata) throws {
        lock.lock()
        defer { lock.unlock() }
        let pairs: [(String, String)] = [
            ("root_path", meta.rootPath),
            ("volume_uuid", meta.volumeUUID),
            ("root_dev", String(meta.rootDevice)),
            ("fsevents_uuid", meta.fsEventsUUID ?? ""),
            ("fsevents_last_id", String(meta.fsEventsLastEventID)),
            ("last_scan_at", String(format: "%.6f", meta.lastScanAt.timeIntervalSince1970)),
            ("last_accessed_at", String(format: "%.6f", meta.lastAccessedAt.timeIntervalSince1970)),
            ("scan_duration", String(format: "%.6f", meta.scanDuration)),
            ("total_files", String(meta.totalFiles)),
            ("total_directories", String(meta.totalDirectories)),
            ("total_allocated", String(meta.totalAllocatedBytes)),
            ("total_apparent", String(meta.totalApparentBytes)),
            ("total_unreadable", String(meta.totalUnreadableCount)),
            ("skipped_cloud", String(meta.skippedCloudCount)),
            ("hardlink_dupes", String(meta.hardLinkDuplicatesSkipped)),
            ("used_bulk_api", meta.usedBulkAPI ? "1" : "0"),
            ("is_whole_volume", meta.isWholeVolume ? "1" : "0"),
            ("stored_node_count", String(meta.storedNodeCount)),
            ("aggregated_file_count", String(meta.aggregatedFileCount)),
        ]
        let stmt = try prepareUnlocked("INSERT OR REPLACE INTO meta(key, value) VALUES (?1, ?2);")
        defer { sqlite3_finalize(stmt) }
        for (k, v) in pairs {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, k, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, v, -1, sqliteTransient)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorUnlocked()
            }
        }
    }

    public func touchLastAccessedAt(_ date: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        guard let stmt = try? prepareUnlocked("INSERT OR REPLACE INTO meta(key, value) VALUES ('last_accessed_at', ?1);") else {
            return
        }
        defer { sqlite3_finalize(stmt) }
        let val = String(format: "%.6f", date.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 1, val, -1, sqliteTransient)
        _ = sqlite3_step(stmt)
    }

    public func loadMetadata() throws -> DiskIndexMetadata? {
        lock.lock()
        defer { lock.unlock() }
        return try loadMetadataUnlocked()
    }

    private func loadMetadataUnlocked() throws -> DiskIndexMetadata? {
        let stmt = try prepareUnlocked("SELECT key, value FROM meta;")
        defer { sqlite3_finalize(stmt) }
        var map: [String: String] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let kPtr = sqlite3_column_text(stmt, 0),
                  let vPtr = sqlite3_column_text(stmt, 1)
            else { continue }
            map[String(cString: kPtr)] = String(cString: vPtr)
        }
        guard let rootPath = map["root_path"], !rootPath.isEmpty else {
            return nil
        }
        let fseUUID = map["fsevents_uuid"]
        let lastScanEpoch = Double(map["last_scan_at"] ?? "") ?? 0
        let lastAccessEpoch = Double(map["last_accessed_at"] ?? "") ?? lastScanEpoch
        return DiskIndexMetadata(
            rootPath: rootPath,
            volumeUUID: map["volume_uuid"] ?? "",
            rootDevice: UInt64(map["root_dev"] ?? "") ?? 0,
            fsEventsUUID: (fseUUID?.isEmpty == false) ? fseUUID : nil,
            fsEventsLastEventID: UInt64(map["fsevents_last_id"] ?? "") ?? 0,
            lastScanAt: Date(timeIntervalSince1970: lastScanEpoch),
            lastAccessedAt: Date(timeIntervalSince1970: lastAccessEpoch),
            scanDuration: Double(map["scan_duration"] ?? "") ?? 0,
            totalFiles: Int64(map["total_files"] ?? "") ?? 0,
            totalDirectories: Int64(map["total_directories"] ?? "") ?? 0,
            totalAllocatedBytes: Int64(map["total_allocated"] ?? "") ?? 0,
            totalApparentBytes: Int64(map["total_apparent"] ?? "") ?? 0,
            totalUnreadableCount: Int(map["total_unreadable"] ?? "") ?? 0,
            skippedCloudCount: Int(map["skipped_cloud"] ?? "") ?? 0,
            hardLinkDuplicatesSkipped: Int(map["hardlink_dupes"] ?? "") ?? 0,
            usedBulkAPI: map["used_bulk_api"] == "1",
            isWholeVolume: map["is_whole_volume"] == "1",
            storedNodeCount: Int64(map["stored_node_count"] ?? "") ?? 0,
            aggregatedFileCount: Int64(map["aggregated_file_count"] ?? "") ?? 0
        )
    }

    // MARK: - Low-Level Node & Aggregate Writes (Single Writer Batched Transactions)

    public func insertNode(
        explicitID: Int64? = nil,
        parent: Int64,
        name: String,
        flags: Int64,
        device: UInt64,
        inode: UInt64,
        mtimeSec: Int64,
        mtimeNsec: Int64,
        allocatedBytes: Int64,
        apparentBytes: Int64,
        fileCount: Int64
    ) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        return try insertNodeUnlocked(
            explicitID: explicitID,
            parent: parent,
            name: name,
            flags: flags,
            device: device,
            inode: inode,
            mtimeSec: mtimeSec,
            mtimeNsec: mtimeNsec,
            allocatedBytes: allocatedBytes,
            apparentBytes: apparentBytes,
            fileCount: fileCount
        )
    }

    private func insertNodeUnlocked(
        explicitID: Int64?,
        parent: Int64,
        name: String,
        flags: Int64,
        device: UInt64,
        inode: UInt64,
        mtimeSec: Int64,
        mtimeNsec: Int64,
        allocatedBytes: Int64,
        apparentBytes: Int64,
        fileCount: Int64
    ) throws -> Int64 {
        if let explicitID {
            let stmt = try cachedStatement(&stmtInsertNode, sql: """
                INSERT OR REPLACE INTO nodes(id, parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11);
                """)
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, explicitID)
            sqlite3_bind_int64(stmt, 2, parent)
            sqlite3_bind_text(stmt, 3, name, -1, sqliteTransient)
            sqlite3_bind_int64(stmt, 4, flags)
            sqlite3_bind_int64(stmt, 5, Int64(bitPattern: device))
            sqlite3_bind_int64(stmt, 6, Int64(bitPattern: inode))
            sqlite3_bind_int64(stmt, 7, mtimeSec)
            sqlite3_bind_int64(stmt, 8, mtimeNsec)
            sqlite3_bind_int64(stmt, 9, allocatedBytes)
            sqlite3_bind_int64(stmt, 10, apparentBytes)
            sqlite3_bind_int64(stmt, 11, fileCount)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorUnlocked()
            }
            return explicitID
        } else {
            let stmt = try cachedStatement(&stmtInsertNodeAuto, sql: """
                INSERT INTO nodes(parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files)
                VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10);
                """)
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_int64(stmt, 1, parent)
            sqlite3_bind_text(stmt, 2, name, -1, sqliteTransient)
            sqlite3_bind_int64(stmt, 3, flags)
            sqlite3_bind_int64(stmt, 4, Int64(bitPattern: device))
            sqlite3_bind_int64(stmt, 5, Int64(bitPattern: inode))
            sqlite3_bind_int64(stmt, 6, mtimeSec)
            sqlite3_bind_int64(stmt, 7, mtimeNsec)
            sqlite3_bind_int64(stmt, 8, allocatedBytes)
            sqlite3_bind_int64(stmt, 9, apparentBytes)
            sqlite3_bind_int64(stmt, 10, fileCount)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw lastErrorUnlocked()
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    public func updateDirectoryMetadata(
        id: Int64,
        flags: Int64,
        device: UInt64,
        inode: UInt64,
        mtimeSec: Int64,
        mtimeNsec: Int64
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try cachedStatement(
            &stmtUpdateDirMeta,
            sql: "UPDATE nodes SET flags = ?2, dev = ?3, ino = ?4, mtime_sec = ?5, mtime_nsec = ?6 WHERE id = ?1;"
        )
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        sqlite3_bind_int64(stmt, 1, id)
        sqlite3_bind_int64(stmt, 2, flags)
        sqlite3_bind_int64(stmt, 3, Int64(bitPattern: device))
        sqlite3_bind_int64(stmt, 4, Int64(bitPattern: inode))
        sqlite3_bind_int64(stmt, 5, mtimeSec)
        sqlite3_bind_int64(stmt, 6, mtimeNsec)
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw lastErrorUnlocked()
        }
    }

    /// Fast-path insert for brand-new full scans where `dirID` has no prior files or aggregates.
    public func insertDirectFilesAndAggregatesFresh(
        forDirID dirID: Int64,
        files: [(id: Int64?, name: String, flags: Int64, device: UInt64, inode: UInt64, allocated: Int64, apparent: Int64)],
        aggregates: [DiskIndexAggregateBucket]
    ) throws {
        lock.lock()
        defer { lock.unlock() }
        try insertDirectFilesAndAggregatesBodyUnlocked(forDirID: dirID, files: files, aggregates: aggregates)
    }

    /// Replaces all direct non-directory file rows and aggregate buckets of `dirID`.
    public func replaceDirectFilesAndAggregates(
        forDirID dirID: Int64,
        files: [(id: Int64?, name: String, flags: Int64, device: UInt64, inode: UInt64, allocated: Int64, apparent: Int64)],
        aggregates: [DiskIndexAggregateBucket]
    ) throws {
        lock.lock()
        defer { lock.unlock() }

        let delFiles = try cachedStatement(
            &stmtDeleteDirDirectFiles,
            sql: "DELETE FROM nodes WHERE parent = ?1 AND (flags & 1) = 0;"
        )
        sqlite3_reset(delFiles)
        sqlite3_bind_int64(delFiles, 1, dirID)
        guard sqlite3_step(delFiles) == SQLITE_DONE else { throw lastErrorUnlocked() }

        let delAggs = try cachedStatement(
            &stmtDeleteDirAggregates,
            sql: "DELETE FROM dir_aggregates WHERE dir_id = ?1;"
        )
        sqlite3_reset(delAggs)
        sqlite3_bind_int64(delAggs, 1, dirID)
        guard sqlite3_step(delAggs) == SQLITE_DONE else { throw lastErrorUnlocked() }

        try insertDirectFilesAndAggregatesBodyUnlocked(forDirID: dirID, files: files, aggregates: aggregates)
    }

    private func insertDirectFilesAndAggregatesBodyUnlocked(
        forDirID dirID: Int64,
        files: [(id: Int64?, name: String, flags: Int64, device: UInt64, inode: UInt64, allocated: Int64, apparent: Int64)],
        aggregates: [DiskIndexAggregateBucket]
    ) throws {
        for f in files {
            _ = try insertNodeUnlocked(
                explicitID: f.id,
                parent: dirID,
                name: f.name,
                flags: f.flags,
                device: f.device,
                inode: f.inode,
                mtimeSec: 0,
                mtimeNsec: 0,
                allocatedBytes: f.allocated,
                apparentBytes: f.apparent,
                fileCount: 1
            )
        }

        if !aggregates.isEmpty {
            let insAgg = try cachedStatement(&stmtUpsertAggregate, sql: """
                INSERT OR REPLACE INTO dir_aggregates(dir_id, category, file_count, alloc, apparent)
                VALUES (?1, ?2, ?3, ?4, ?5);
                """)
            for bucket in aggregates where bucket.fileCount > 0 {
                sqlite3_reset(insAgg)
                sqlite3_clear_bindings(insAgg)
                sqlite3_bind_int64(insAgg, 1, dirID)
                sqlite3_bind_int64(insAgg, 2, DiskIndexNodeFlags.categoryCode(bucket.category))
                sqlite3_bind_int64(insAgg, 3, bucket.fileCount)
                sqlite3_bind_int64(insAgg, 4, bucket.allocatedBytes)
                sqlite3_bind_int64(insAgg, 5, bucket.apparentBytes)
                guard sqlite3_step(insAgg) == SQLITE_DONE else { throw lastErrorUnlocked() }
            }
        }
    }

    public func insertHardLink(device: UInt64, inode: UInt64) throws {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try cachedStatement(
            &stmtInsertHardLink,
            sql: "INSERT OR IGNORE INTO hardlinks(dev, ino) VALUES (?1, ?2);"
        )
        sqlite3_reset(stmt)
        sqlite3_bind_int64(stmt, 1, Int64(bitPattern: device))
        sqlite3_bind_int64(stmt, 2, Int64(bitPattern: inode))
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastErrorUnlocked() }
    }

    public func insertUnreadablePaths(_ items: [UnreadableScanPath]) throws {
        guard !items.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        let stmt = try cachedStatement(
            &stmtInsertUnreadable,
            sql: "INSERT INTO unreadable_paths(path, reason, errno_code, is_cloud) VALUES (?1, ?2, ?3, ?4);"
        )
        for item in items {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
            sqlite3_bind_text(stmt, 1, item.path, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, item.reason, -1, sqliteTransient)
            sqlite3_bind_int(stmt, 3, item.errnoCode)
            sqlite3_bind_int(stmt, 4, item.isCloudPlaceholder ? 1 : 0)
            guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastErrorUnlocked() }
        }
    }

    public func deleteUnreadablePaths(underPrefix rawPath: String) throws {
        lock.lock()
        defer { lock.unlock() }
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        let prefix = norm == "/" ? "/%" : "\(norm)/%"
        let stmt = try prepareUnlocked("DELETE FROM unreadable_paths WHERE path = ?1 OR path LIKE ?2;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, norm, -1, sqliteTransient)
        sqlite3_bind_text(stmt, 2, prefix, -1, sqliteTransient)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw lastErrorUnlocked() }
    }

    /// Iteratively deletes `rootNodeID` and all its descendant nodes and `dir_aggregates`
    /// without recursion (safe for arbitrarily deep trees).
    @discardableResult
    public func deleteSubtree(rootNodeID: Int64) throws -> Int {
        lock.lock()
        defer { lock.unlock() }
        var queue: [Int64] = [rootNodeID]
        var toDelete: [Int64] = []
        var cursor = 0

        let childStmt = try prepareUnlocked("SELECT id FROM nodes WHERE parent = ?1;")
        defer { sqlite3_finalize(childStmt) }

        while cursor < queue.count {
            let current = queue[cursor]
            cursor += 1
            toDelete.append(current)

            sqlite3_reset(childStmt)
            sqlite3_bind_int64(childStmt, 1, current)
            while sqlite3_step(childStmt) == SQLITE_ROW {
                queue.append(sqlite3_column_int64(childStmt, 0))
            }
        }

        let delNode = try prepareUnlocked("DELETE FROM nodes WHERE id = ?1;")
        let delAgg = try prepareUnlocked("DELETE FROM dir_aggregates WHERE dir_id = ?1;")
        defer {
            sqlite3_finalize(delNode)
            sqlite3_finalize(delAgg)
        }

        for id in toDelete {
            sqlite3_reset(delAgg)
            sqlite3_bind_int64(delAgg, 1, id)
            guard sqlite3_step(delAgg) == SQLITE_DONE else { throw lastErrorUnlocked() }

            sqlite3_reset(delNode)
            sqlite3_bind_int64(delNode, 1, id)
            guard sqlite3_step(delNode) == SQLITE_DONE else { throw lastErrorUnlocked() }
        }
        return toDelete.count
    }

    // MARK: - Bottom-Up Rollup (Zero Full-Tree RAM)

    /// Rolls up every directory in the DB in descending `id` order (invariant on fresh full scan:
    /// every child has `id > parent`), reading only 512 directory IDs at a time.
    public func rollupAllDirectories() throws {
        lock.lock()
        defer { lock.unlock() }
        var beforeID = Int64.max
        let batchStmt = try prepareUnlocked(
            "SELECT id, flags FROM nodes WHERE (flags & 1) = 1 AND id < ?1 ORDER BY id DESC LIMIT 512;"
        )
        defer { sqlite3_finalize(batchStmt) }

        while true {
            var batch: [(Int64, Int64)] = []
            batch.reserveCapacity(512)
            sqlite3_reset(batchStmt)
            sqlite3_bind_int64(batchStmt, 1, beforeID)
            while sqlite3_step(batchStmt) == SQLITE_ROW {
                batch.append((sqlite3_column_int64(batchStmt, 0), sqlite3_column_int64(batchStmt, 1)))
            }
            if batch.isEmpty { break }
            beforeID = batch.last!.0
            for (dirID, flags) in batch {
                try rollupSingleDirectoryUnlocked(dirID: dirID, existingFlags: flags)
            }
        }
    }

    /// Re-aggregates a set of dirty directories and all their ancestors up to root,
    /// ordered deepest-first so every parent sees already-updated child totals.
    public func rollupAncestors(of dirtyDirIDs: Set<Int64>) throws {
        guard !dirtyDirIDs.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }

        // Collect every dirty node + its ancestor chain with depth
        var depthByID: [Int64: Int] = [:]
        var flagsByID: [Int64: Int64] = [:]

        func computeDepth(_ id: Int64) throws -> Int {
            if let cached = depthByID[id] { return cached }
            guard let row = try selectNodeByIDUnlocked(id) else {
                depthByID[id] = -1
                return -1
            }
            flagsByID[id] = row.flags
            if row.parent < 0 {
                depthByID[id] = 0
                return 0
            }
            let pDepth = try computeDepth(row.parent)
            let d = pDepth + 1
            depthByID[id] = d
            return d
        }

        for id in dirtyDirIDs {
            _ = try computeDepth(id)
        }

        let ordered = depthByID
            .filter { $0.value >= 0 && flagsByID[$0.key] != nil }
            .sorted { lhs, rhs in
                if lhs.value != rhs.value { return lhs.value > rhs.value }
                return lhs.key > rhs.key
            }

        for (dirID, _) in ordered {
            if let flags = flagsByID[dirID], DiskIndexNodeFlags.isDir(flags) {
                try rollupSingleDirectoryUnlocked(dirID: dirID, existingFlags: flags)
            }
        }
    }

    private func rollupSingleDirectoryUnlocked(dirID: Int64, existingFlags: Int64) throws {
        let childStmt = try cachedStatement(&stmtChildSums, sql: """
            SELECT
                COALESCE(SUM(alloc), 0),
                COALESCE(SUM(apparent), 0),
                COALESCE(SUM(files), 0),
                COALESCE(MAX(CASE WHEN (flags & 6) != 0 THEN 1 ELSE 0 END), 0)
            FROM nodes WHERE parent = ?1;
            """)
        sqlite3_reset(childStmt)
        sqlite3_bind_int64(childStmt, 1, dirID)
        var childAlloc: Int64 = 0
        var childApparent: Int64 = 0
        var childFiles: Int64 = 0
        var hasIncompleteChild = false
        if sqlite3_step(childStmt) == SQLITE_ROW {
            childAlloc = sqlite3_column_int64(childStmt, 0)
            childApparent = sqlite3_column_int64(childStmt, 1)
            childFiles = sqlite3_column_int64(childStmt, 2)
            hasIncompleteChild = sqlite3_column_int64(childStmt, 3) != 0
        }

        let aggStmt = try cachedStatement(&stmtAggSums, sql: """
            SELECT
                COALESCE(SUM(alloc), 0),
                COALESCE(SUM(apparent), 0),
                COALESCE(SUM(file_count), 0)
            FROM dir_aggregates WHERE dir_id = ?1;
            """)
        sqlite3_reset(aggStmt)
        sqlite3_bind_int64(aggStmt, 1, dirID)
        var aggAlloc: Int64 = 0
        var aggApparent: Int64 = 0
        var aggFiles: Int64 = 0
        if sqlite3_step(aggStmt) == SQLITE_ROW {
            aggAlloc = sqlite3_column_int64(aggStmt, 0)
            aggApparent = sqlite3_column_int64(aggStmt, 1)
            aggFiles = sqlite3_column_int64(aggStmt, 2)
        }

        let currentStatus = DiskIndexNodeFlags.scanStatus(existingFlags)
        let ownPartial = (existingFlags & Self.ownPartialFlagBit) != 0
        let resolvedStatus: ScanStatus
        if currentStatus == .unavailable {
            resolvedStatus = .unavailable
        } else if ownPartial || hasIncompleteChild {
            resolvedStatus = .partial
        } else {
            resolvedStatus = .complete
        }

        var nextFlags = (existingFlags & ~DiskIndexNodeFlags.scanStatusMask)
        nextFlags |= (DiskIndexNodeFlags.scanStatusCode(resolvedStatus) << 1)

        let upd = try cachedStatement(
            &stmtUpdateDirRollup,
            sql: "UPDATE nodes SET alloc = ?2, apparent = ?3, files = ?4, flags = ?5 WHERE id = ?1;"
        )
        sqlite3_reset(upd)
        sqlite3_bind_int64(upd, 1, dirID)
        sqlite3_bind_int64(upd, 2, childAlloc + aggAlloc)
        sqlite3_bind_int64(upd, 3, childApparent + aggApparent)
        sqlite3_bind_int64(upd, 4, childFiles + aggFiles)
        sqlite3_bind_int64(upd, 5, nextFlags)
        guard sqlite3_step(upd) == SQLITE_DONE else { throw lastErrorUnlocked() }
    }

    // MARK: - Structural Lookups & Counts

    public func rootNode() throws -> DiskIndexNodeRow? {
        lock.lock()
        defer { lock.unlock() }
        return try selectNodeByIDUnlocked(0)
    }

    public func node(byID id: Int64) throws -> DiskIndexNodeRow? {
        lock.lock()
        defer { lock.unlock() }
        return try selectNodeByIDUnlocked(id)
    }

    public func nodeID(forPath rawPath: String, rootPath rawRoot: String) throws -> Int64? {
        lock.lock()
        defer { lock.unlock() }
        return try nodeIDUnlocked(forPath: rawPath, rootPath: rawRoot)
    }

    private func nodeIDUnlocked(forPath rawPath: String, rootPath rawRoot: String) throws -> Int64? {
        let normRoot = NativeDiskScanTree.normalizePath(rawRoot)
        let norm: String = {
            if normRoot == "/" {
                return WholeVolumeScanPolicy.normalizeFSEventPath(rawPath, forScanRoot: "/")
            }
            return NativeDiskScanTree.normalizePath(rawPath)
        }()
        if norm == normRoot {
            return (try selectNodeByIDUnlocked(0)) != nil ? 0 : nil
        }
        let relative: Substring
        if normRoot == "/" {
            guard norm.hasPrefix("/") else { return nil }
            relative = norm.dropFirst()
        } else {
            guard norm.hasPrefix(normRoot + "/") else { return nil }
            relative = norm.dropFirst(normRoot.count + 1)
        }
        var currentID: Int64 = 0
        for part in relative.split(separator: "/") {
            let name = String(part)
            guard let childID = try childIDUnlocked(parent: currentID, name: name) else {
                return nil
            }
            currentID = childID
        }
        return currentID
    }

    private func childIDUnlocked(parent: Int64, name: String) throws -> Int64? {
        let stmt = try cachedStatement(
            &stmtLookupChild,
            sql: "SELECT id FROM nodes WHERE parent = ?1 AND name = ?2;"
        )
        sqlite3_reset(stmt)
        sqlite3_bind_int64(stmt, 1, parent)
        sqlite3_bind_text(stmt, 2, name, -1, sqliteTransient)
        if sqlite3_step(stmt) == SQLITE_ROW {
            return sqlite3_column_int64(stmt, 0)
        }
        return nil
    }

    private func selectNodeByIDUnlocked(_ id: Int64) throws -> DiskIndexNodeRow? {
        let stmt = try cachedStatement(&stmtSelectNodeByID, sql: """
            SELECT id, parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files
            FROM nodes WHERE id = ?1;
            """)
        sqlite3_reset(stmt)
        sqlite3_bind_int64(stmt, 1, id)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return readNodeRow(stmt)
    }

    public func directChildDirectories(of parentID: Int64) throws -> [DiskIndexNodeRow] {
        lock.lock()
        defer { lock.unlock() }
        let stmt = try prepareUnlocked("""
            SELECT id, parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files
            FROM nodes WHERE parent = ?1 AND (flags & 1) = 1;
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, parentID)
        var rows: [DiskIndexNodeRow] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readNodeRow(stmt))
        }
        return rows
    }

    public func countStats() throws -> (storedNodes: Int64, storedDirs: Int64, aggregatedFiles: Int64, unreadableRows: Int) {
        lock.lock()
        defer { lock.unlock() }
        let storedNodes = querySingleInt64Unlocked("SELECT COUNT(*) FROM nodes;")
        let storedDirs = querySingleInt64Unlocked("SELECT COUNT(*) FROM nodes WHERE (flags & 1) = 1;")
        let aggFiles = querySingleInt64Unlocked("SELECT COALESCE(SUM(file_count), 0) FROM dir_aggregates;")
        let unreadable = Int(querySingleInt64Unlocked("SELECT COUNT(*) FROM unreadable_paths;"))
        return (storedNodes, storedDirs, aggFiles, unreadable)
    }

    public func countDirectorySubtree(dirID: Int64) throws -> Int64 {
        lock.lock()
        defer { lock.unlock() }
        var queue: [Int64] = [dirID]
        var cursor = 0
        var count: Int64 = 0
        let stmt = try prepareUnlocked("SELECT id FROM nodes WHERE parent = ?1 AND (flags & 1) = 1;")
        defer { sqlite3_finalize(stmt) }
        while cursor < queue.count {
            let cur = queue[cursor]
            cursor += 1
            count += 1
            sqlite3_reset(stmt)
            sqlite3_bind_int64(stmt, 1, cur)
            while sqlite3_step(stmt) == SQLITE_ROW {
                queue.append(sqlite3_column_int64(stmt, 0))
            }
        }
        return count
    }

    // MARK: - Bounded UI Queries (Treemap Snapshot, 80-Item List Page, Category Breakdown)

    public func querySnapshot(
        at rawPath: String,
        mode: DiskMeasureMode,
        maxDirectEntries: Int = 200
    ) throws -> AnalyzeSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let meta = try loadMetadataUnlocked() else { return nil }
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        guard let dirID = try nodeIDUnlocked(forPath: norm, rootPath: meta.rootPath),
              let dirRow = try selectNodeByIDUnlocked(dirID),
              dirRow.isDir
        else {
            return nil
        }

        let effectiveLimit = max(2, maxDirectEntries)
        let aggTotals = try directAggregateTotalsUnlocked(dirID: dirID)
        let storedTotalCount = try directStoredCountUnlocked(parentID: dirID)

        let orderSQL = orderByClause(for: mode)
        let fetchLimit = effectiveLimit + 1
        let stmt = try prepareUnlocked("""
            SELECT id, parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files
            FROM nodes
            WHERE parent = ?1
            ORDER BY \(orderSQL)
            LIMIT ?2;
            """)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, dirID)
        sqlite3_bind_int64(stmt, 2, Int64(fetchLimit))

        var rows: [DiskIndexNodeRow] = []
        rows.reserveCapacity(min(fetchLimit, Int(storedTotalCount)))
        while sqlite3_step(stmt) == SQLITE_ROW {
            rows.append(readNodeRow(stmt))
        }

        let needsAggregateBucket = (aggTotals.fileCount > 0) || (storedTotalCount > Int64(effectiveLimit))
        let directKeepLimit = needsAggregateBucket ? (effectiveLimit - 1) : effectiveLimit
        let keptRows = rows.prefix(directKeepLimit)

        var entries: [AnalyzeEntry] = []
        entries.reserveCapacity(keptRows.count + (needsAggregateBucket ? 1 : 0))

        var keptAlloc: Int64 = 0
        var keptApparent: Int64 = 0
        var keptFiles: Int64 = 0
        for row in keptRows {
            let childPath = norm == "/" ? "/\(row.name)" : "\(norm)/\(row.name)"
            entries.append(makeAnalyzeEntry(from: row, path: childPath))
            keptAlloc += row.allocatedBytes
            keptApparent += row.apparentBytes
            keptFiles += row.fileCount
        }

        if needsAggregateBucket {
            let overflowStoredCount = max(0, storedTotalCount - Int64(keptRows.count))
            let bucketItemCount = overflowStoredCount + aggTotals.fileCount
            let bucketAlloc = max(0, dirRow.allocatedBytes - keptAlloc)
            let bucketApparent = max(0, dirRow.apparentBytes - keptApparent)
            let bucketFiles = max(0, dirRow.fileCount - keptFiles)
            let bucketIncomplete = overflowStoredCount > 0 && dirRow.scanStatus != .complete
            entries.append(
                AnalyzeEntry(
                    scanStatus: bucketIncomplete ? .partial : .complete,
                    name: "其他 \(bucketItemCount) 项",
                    path: "",
                    size: bucketAlloc,
                    isDir: false,
                    insight: false,
                    cleanable: false,
                    isAggregate: true,
                    apparentSize: bucketApparent,
                    fileCount: bucketFiles,
                    category: .other
                )
            )
        }

        let scopedUnreadable = try queryUnreadablePathsUnlocked(under: norm, rootPath: meta.rootPath, limit: 200)
        let scopedTotalUnreadable = (norm == meta.rootPath) ? max(meta.totalUnreadableCount, scopedUnreadable.count) : scopedUnreadable.count
        let effectiveStatus: ScanStatus = {
            if dirRow.scanStatus != .complete { return dirRow.scanStatus }
            if scopedTotalUnreadable > 0 { return .partial }
            return .complete
        }()

        return AnalyzeSnapshot(
            scanStatus: effectiveStatus,
            path: norm,
            overview: false,
            entries: entries,
            totalSize: dirRow.allocatedBytes,
            totalApparentSize: dirRow.apparentBytes,
            totalFileCount: dirRow.fileCount,
            unreadablePaths: scopedUnreadable,
            totalUnreadableCount: scopedTotalUnreadable,
            skippedCloudCount: norm == meta.rootPath ? meta.skippedCloudCount : 0,
            isNativeScan: true
        )
    }

    /// Bounded 80-item list page query straight from SQLite (never loads full directory into RAM).
    public func queryListPage(
        at rawPath: String,
        mode: DiskMeasureMode,
        filterQuery: String,
        categoryFilter: DiskItemCategory?,
        pageIndex: Int,
        pageSize: Int = AnalyzeListPagination.defaultPageSize
    ) throws -> AnalyzeListPage? {
        lock.lock()
        defer { lock.unlock() }
        guard let meta = try loadMetadataUnlocked() else { return nil }
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        guard let dirID = try nodeIDUnlocked(forPath: norm, rootPath: meta.rootPath),
              let dirRow = try selectNodeByIDUnlocked(dirID),
              dirRow.isDir
        else {
            return nil
        }

        let safePageSize = max(1, pageSize)
        let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFiltered = !trimmed.isEmpty || categoryFilter != nil
        let catCode: Int64 = categoryFilter.map { DiskIndexNodeFlags.categoryCode($0) } ?? -1

        let storedTotalCount = Int(try directStoredCountUnlocked(parentID: dirID))
        let aggTotals = try directAggregateTotalsUnlocked(dirID: dirID)
        let hasAggRow = !isFiltered && aggTotals.fileCount > 0

        let matchingStoredCount: Int
        if isFiltered {
            let cntStmt = try prepareUnlocked("""
                SELECT COUNT(*) FROM nodes
                WHERE parent = ?1
                  AND (?2 = -1 OR ((flags >> 3) & 15) = ?2)
                  AND (?3 = '' OR mole_contains_fold(name, ?3) = 1);
                """)
            defer { sqlite3_finalize(cntStmt) }
            sqlite3_bind_int64(cntStmt, 1, dirID)
            sqlite3_bind_int64(cntStmt, 2, catCode)
            sqlite3_bind_text(cntStmt, 3, trimmed, -1, sqliteTransient)
            matchingStoredCount = sqlite3_step(cntStmt) == SQLITE_ROW ? Int(sqlite3_column_int64(cntStmt, 0)) : 0
        } else {
            matchingStoredCount = storedTotalCount
        }

        let totalMatching = matchingStoredCount + (hasAggRow ? 1 : 0)
        let totalPages = max(1, (totalMatching + safePageSize - 1) / safePageSize)
        let safePage = min(max(0, pageIndex), totalPages - 1)
        let start = safePage * safePageSize
        let end = min(totalMatching, start + safePageSize)

        var entries: [AnalyzeEntry] = []
        let orderSQL = orderByClause(for: mode)

        if start < matchingStoredCount {
            let rowsToFetch = min(safePageSize, matchingStoredCount - start)
            let pageStmt: OpaquePointer
            if isFiltered {
                pageStmt = try prepareUnlocked("""
                    SELECT id, parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files
                    FROM nodes
                    WHERE parent = ?1
                      AND (?2 = -1 OR ((flags >> 3) & 15) = ?2)
                      AND (?3 = '' OR mole_contains_fold(name, ?3) = 1)
                    ORDER BY \(orderSQL)
                    LIMIT ?4 OFFSET ?5;
                    """)
                sqlite3_bind_int64(pageStmt, 1, dirID)
                sqlite3_bind_int64(pageStmt, 2, catCode)
                sqlite3_bind_text(pageStmt, 3, trimmed, -1, sqliteTransient)
                sqlite3_bind_int64(pageStmt, 4, Int64(rowsToFetch))
                sqlite3_bind_int64(pageStmt, 5, Int64(start))
            } else {
                pageStmt = try prepareUnlocked("""
                    SELECT id, parent, name, flags, dev, ino, mtime_sec, mtime_nsec, alloc, apparent, files
                    FROM nodes
                    WHERE parent = ?1
                    ORDER BY \(orderSQL)
                    LIMIT ?2 OFFSET ?3;
                    """)
                sqlite3_bind_int64(pageStmt, 1, dirID)
                sqlite3_bind_int64(pageStmt, 2, Int64(rowsToFetch))
                sqlite3_bind_int64(pageStmt, 3, Int64(start))
            }
            defer { sqlite3_finalize(pageStmt) }
            while sqlite3_step(pageStmt) == SQLITE_ROW {
                let row = readNodeRow(pageStmt)
                let childPath = norm == "/" ? "/\(row.name)" : "\(norm)/\(row.name)"
                entries.append(makeAnalyzeEntry(from: row, path: childPath))
            }
        }

        // Append the compacted small-files bucket on the last unfiltered page so totals & visibility stay exact
        if hasAggRow && end == totalMatching && entries.count < safePageSize {
            entries.append(
                AnalyzeEntry(
                    scanStatus: .complete,
                    name: "其他 \(aggTotals.fileCount) 项",
                    path: "",
                    size: aggTotals.allocatedBytes,
                    isDir: false,
                    insight: false,
                    cleanable: false,
                    isAggregate: true,
                    apparentSize: aggTotals.apparentBytes,
                    fileCount: aggTotals.fileCount,
                    category: .other
                )
            )
        }

        let unfilteredCount = storedTotalCount + Int(aggTotals.fileCount)

        return AnalyzeListPage(
            entries: entries,
            pageIndex: safePage,
            pageSize: safePageSize,
            totalMatchingCount: totalMatching,
            totalUnfilteredCount: unfilteredCount,
            totalPages: totalPages,
            startIndex: start,
            endIndex: end,
            filterQuery: trimmed,
            categoryFilter: categoryFilter
        )
    }

    /// Exact category breakdown combining stored direct children + per-category `dir_aggregates`.
    public func queryCategoryBreakdowns(
        at rawPath: String,
        mode: DiskMeasureMode
    ) throws -> [DiskCategoryBreakdown] {
        lock.lock()
        defer { lock.unlock() }
        guard let meta = try loadMetadataUnlocked() else { return [] }
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        guard let dirID = try nodeIDUnlocked(forPath: norm, rootPath: meta.rootPath) else {
            return []
        }

        var counts: [DiskItemCategory: Int] = [:]
        var metrics: [DiskItemCategory: Int64] = [:]
        var bytes: [DiskItemCategory: Int64] = [:]
        var totalMetric: Int64 = 0

        let nodeStmt = try prepareUnlocked("""
            SELECT ((flags >> 3) & 15) AS cat,
                   COUNT(*),
                   COALESCE(SUM(alloc), 0),
                   COALESCE(SUM(apparent), 0),
                   COALESCE(SUM(files), 0)
            FROM nodes
            WHERE parent = ?1
            GROUP BY cat;
            """)
        defer { sqlite3_finalize(nodeStmt) }
        sqlite3_bind_int64(nodeStmt, 1, dirID)
        while sqlite3_step(nodeStmt) == SQLITE_ROW {
            let cat = DiskIndexNodeFlags.category(fromCode: Int(sqlite3_column_int(nodeStmt, 0)))
            let cnt = Int(sqlite3_column_int64(nodeStmt, 1))
            let alloc = max(0, sqlite3_column_int64(nodeStmt, 2))
            let appar = max(0, sqlite3_column_int64(nodeStmt, 3))
            let files = max(0, sqlite3_column_int64(nodeStmt, 4))
            let metric: Int64 = switch mode {
            case .allocated: alloc
            case .apparent: appar
            case .fileCount: files
            }
            counts[cat, default: 0] += cnt
            metrics[cat, default: 0] += metric
            bytes[cat, default: 0] += alloc
            totalMetric += metric
        }

        let aggStmt = try prepareUnlocked("""
            SELECT category,
                   COALESCE(SUM(file_count), 0),
                   COALESCE(SUM(alloc), 0),
                   COALESCE(SUM(apparent), 0)
            FROM dir_aggregates
            WHERE dir_id = ?1
            GROUP BY category;
            """)
        defer { sqlite3_finalize(aggStmt) }
        sqlite3_bind_int64(aggStmt, 1, dirID)
        while sqlite3_step(aggStmt) == SQLITE_ROW {
            let cat = DiskIndexNodeFlags.category(fromCode: Int(sqlite3_column_int(aggStmt, 0)))
            let cnt = Int(sqlite3_column_int64(aggStmt, 1))
            let alloc = max(0, sqlite3_column_int64(aggStmt, 2))
            let appar = max(0, sqlite3_column_int64(aggStmt, 3))
            let metric: Int64 = switch mode {
            case .allocated: alloc
            case .apparent: appar
            case .fileCount: Int64(cnt)
            }
            counts[cat, default: 0] += cnt
            metrics[cat, default: 0] += metric
            bytes[cat, default: 0] += alloc
            totalMetric += metric
        }

        let allOrder = Dictionary(uniqueKeysWithValues: DiskItemCategory.allCases.enumerated().map { ($1, $0) })

        return counts.keys
            .map { cat in
                let metric = metrics[cat, default: 0]
                let share = totalMetric > 0 ? Double(metric) / Double(totalMetric) : 0
                return DiskCategoryBreakdown(
                    category: cat,
                    itemCount: counts[cat, default: 0],
                    totalMetricValue: metric,
                    totalBytes: bytes[cat, default: 0],
                    share: share
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalMetricValue != rhs.totalMetricValue {
                    return lhs.totalMetricValue > rhs.totalMetricValue
                }
                if lhs.totalBytes != rhs.totalBytes {
                    return lhs.totalBytes > rhs.totalBytes
                }
                if lhs.itemCount != rhs.itemCount {
                    return lhs.itemCount > rhs.itemCount
                }
                return (allOrder[lhs.category] ?? 0) < (allOrder[rhs.category] ?? 0)
            }
    }

    public func queryUnreadablePaths(under rawPath: String, limit: Int = 200) throws -> [UnreadableScanPath] {
        lock.lock()
        defer { lock.unlock() }
        guard let meta = try loadMetadataUnlocked() else { return [] }
        return try queryUnreadablePathsUnlocked(under: rawPath, rootPath: meta.rootPath, limit: limit)
    }

    private func queryUnreadablePathsUnlocked(
        under rawPath: String,
        rootPath: String,
        limit: Int
    ) throws -> [UnreadableScanPath] {
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        let stmt: OpaquePointer
        if norm == rootPath {
            stmt = try prepareUnlocked(
                "SELECT path, reason, errno_code, is_cloud FROM unreadable_paths ORDER BY id LIMIT ?1;"
            )
            sqlite3_bind_int64(stmt, 1, Int64(limit))
        } else {
            let prefix = norm == "/" ? "/%" : "\(norm)/%"
            stmt = try prepareUnlocked(
                "SELECT path, reason, errno_code, is_cloud FROM unreadable_paths WHERE path = ?1 OR path LIKE ?2 ORDER BY id LIMIT ?3;"
            )
            sqlite3_bind_text(stmt, 1, norm, -1, sqliteTransient)
            sqlite3_bind_text(stmt, 2, prefix, -1, sqliteTransient)
            sqlite3_bind_int64(stmt, 3, Int64(limit))
        }
        defer { sqlite3_finalize(stmt) }
        var result: [UnreadableScanPath] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let p = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
            let r = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
            let code = sqlite3_column_int(stmt, 2)
            let isCloud = sqlite3_column_int(stmt, 3) != 0
            result.append(UnreadableScanPath(path: p, reason: r, errnoCode: code, isCloudPlaceholder: isCloud))
        }
        return result
    }

    // MARK: - Private SQL Helpers

    private func directStoredCountUnlocked(parentID: Int64) throws -> Int64 {
        let stmt = try prepareUnlocked("SELECT COUNT(*) FROM nodes WHERE parent = ?1;")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, parentID)
        return sqlite3_step(stmt) == SQLITE_ROW ? sqlite3_column_int64(stmt, 0) : 0
    }

    private func directAggregateTotalsUnlocked(dirID: Int64) throws -> (fileCount: Int64, allocatedBytes: Int64, apparentBytes: Int64) {
        let stmt = try cachedStatement(&stmtAggSums, sql: """
            SELECT
                COALESCE(SUM(alloc), 0),
                COALESCE(SUM(apparent), 0),
                COALESCE(SUM(file_count), 0)
            FROM dir_aggregates WHERE dir_id = ?1;
            """)
        sqlite3_reset(stmt)
        sqlite3_bind_int64(stmt, 1, dirID)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, 0, 0) }
        return (
            fileCount: sqlite3_column_int64(stmt, 2),
            allocatedBytes: sqlite3_column_int64(stmt, 0),
            apparentBytes: sqlite3_column_int64(stmt, 1)
        )
    }

    private func orderByClause(for mode: DiskMeasureMode) -> String {
        let primary: String = switch mode {
        case .allocated: "alloc"
        case .apparent: "apparent"
        case .fileCount: "files"
        }
        return "\(primary) DESC, alloc DESC, CASE WHEN (flags & 6) = 4 THEN 0 ELSE 1 END ASC, name COLLATE NOCASE ASC"
    }

    private func makeAnalyzeEntry(from row: DiskIndexNodeRow, path: String) -> AnalyzeEntry {
        AnalyzeEntry(
            scanStatus: row.scanStatus,
            name: row.name,
            path: path,
            size: row.allocatedBytes,
            isDir: row.isDir,
            insight: false,
            cleanable: false,
            isAggregate: false,
            apparentSize: row.apparentBytes,
            fileCount: row.fileCount,
            category: row.category
        )
    }

    private func readNodeRow(_ stmt: OpaquePointer) -> DiskIndexNodeRow {
        let name = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
        return DiskIndexNodeRow(
            id: sqlite3_column_int64(stmt, 0),
            parent: sqlite3_column_int64(stmt, 1),
            name: name,
            flags: sqlite3_column_int64(stmt, 3),
            device: UInt64(bitPattern: sqlite3_column_int64(stmt, 4)),
            inode: UInt64(bitPattern: sqlite3_column_int64(stmt, 5)),
            mtimeSec: sqlite3_column_int64(stmt, 6),
            mtimeNsec: sqlite3_column_int64(stmt, 7),
            allocatedBytes: sqlite3_column_int64(stmt, 8),
            apparentBytes: sqlite3_column_int64(stmt, 9),
            fileCount: sqlite3_column_int64(stmt, 10)
        )
    }

    private func cachedStatement(_ slot: inout OpaquePointer?, sql: String) throws -> OpaquePointer {
        if let existing = slot {
            return existing
        }
        let stmt = try prepareUnlocked(sql)
        slot = stmt
        return stmt
    }

    private func prepareUnlocked(_ sql: String) throws -> OpaquePointer {
        guard let db else {
            throw DiskIndexError.openFailed("数据库句柄已关闭")
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let valid = stmt else {
            throw lastErrorUnlocked(fallbackCode: rc)
        }
        return valid
    }

    private func execUnlocked(_ sql: String) throws {
        guard let db else {
            throw DiskIndexError.openFailed("数据库句柄已关闭")
        }
        var errPtr: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &errPtr)
        if rc != SQLITE_OK {
            let msg = errPtr.map { String(cString: $0) } ?? String(cString: sqlite3_errmsg(db))
            if let errPtr { sqlite3_free(errPtr) }
            throw DiskIndexError.sqlError(code: rc, message: msg)
        }
    }

    private func lastErrorUnlocked(fallbackCode: Int32 = SQLITE_ERROR) -> DiskIndexError {
        guard let db else {
            return .sqlError(code: fallbackCode, message: "database closed")
        }
        let code = sqlite3_errcode(db)
        let msg = String(cString: sqlite3_errmsg(db))
        return .sqlError(code: code != 0 ? code : fallbackCode, message: msg)
    }
}
