import Darwin
import Foundation
import os

// MARK: - Bounded-Memory LRU Query Session (Stage p17)

/// Bounded-memory read session over a single on-disk SQLite index database.
/// Keeps only a tiny LRU of hot directories (default capacity: 16) in RAM while
/// serving treemap snapshots, 80-item list pages, filters, and category breakdowns
/// directly from SQLite.
public final class DiskIndexQuerySession: @unchecked Sendable {
    private struct CacheKey: Hashable {
        let path: String
        let mode: DiskMeasureMode
    }

    private struct CachedDirectoryView {
        let snapshot: AnalyzeSnapshot
        let breakdowns: [DiskCategoryBreakdown]
    }

    public let databaseURL: URL
    public let metadata: DiskIndexMetadata
    private let database: DiskIndexDatabase
    private let lruCapacity: Int
    private let cacheLock = OSAllocatedUnfairLock(initialState: LRUState())

    private struct LRUState {
        var map: [CacheKey: CachedDirectoryView] = [:]
        var order: [CacheKey] = []
    }

    public init(databaseURL: URL, lruCapacity: Int = 16) throws {
        let db = try DiskIndexDatabase.openExisting(at: databaseURL)
        guard let meta = try db.loadMetadata() else {
            db.close()
            throw DiskIndexError.corruptOrIncompatibleSchema("缺少索引元数据")
        }
        db.touchLastAccessedAt(Date())
        self.databaseURL = databaseURL
        self.metadata = meta
        self.database = db
        self.lruCapacity = max(2, lruCapacity)
    }

    deinit {
        close()
    }

    public var rootPath: String {
        metadata.rootPath
    }

    public func contains(path rawPath: String) -> Bool {
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        if norm == metadata.rootPath { return true }
        if metadata.rootPath == "/" { return norm.hasPrefix("/") }
        return norm.hasPrefix(metadata.rootPath + "/")
    }

    public func snapshotAndBreakdowns(
        at rawPath: String,
        mode: DiskMeasureMode,
        maxDirectEntries: Int = 200
    ) throws -> (snapshot: AnalyzeSnapshot, breakdowns: [DiskCategoryBreakdown])? {
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        let key = CacheKey(path: norm, mode: mode)

        if let hit = cacheLock.withLock({ state -> CachedDirectoryView? in
            guard let found = state.map[key] else { return nil }
            state.order.removeAll { $0 == key }
            state.order.append(key)
            return found
        }) {
            return (hit.snapshot, hit.breakdowns)
        }

        guard let snap = try database.querySnapshot(at: norm, mode: mode, maxDirectEntries: maxDirectEntries) else {
            return nil
        }
        let breakdowns = try database.queryCategoryBreakdowns(at: norm, mode: mode)
        let entry = CachedDirectoryView(snapshot: snap, breakdowns: breakdowns)

        cacheLock.withLock { state in
            state.map[key] = entry
            state.order.removeAll { $0 == key }
            state.order.append(key)
            while state.order.count > lruCapacity {
                let oldest = state.order.removeFirst()
                state.map.removeValue(forKey: oldest)
            }
        }
        return (snap, breakdowns)
    }

    public func listPage(
        at rawPath: String,
        mode: DiskMeasureMode,
        filterQuery: String,
        categoryFilter: DiskItemCategory?,
        pageIndex: Int,
        pageSize: Int = AnalyzeListPagination.defaultPageSize
    ) throws -> AnalyzeListPage? {
        try database.queryListPage(
            at: rawPath,
            mode: mode,
            filterQuery: filterQuery,
            categoryFilter: categoryFilter,
            pageIndex: pageIndex,
            pageSize: pageSize
        )
    }

    public func invalidateCache() {
        cacheLock.withLock { state in
            state.map.removeAll()
            state.order.removeAll()
        }
    }

    public func close() {
        invalidateCache()
        database.close()
    }
}

// MARK: - Persistent Index Manager (Safe Storage, Discovery, Clear & Auto-Prune)

public struct DiskIndexManager: Sendable {
    public let indexDirectoryURL: URL

    public init(indexDirectoryURL: URL = DiskIndexManager.defaultIndexDirectoryURL()) {
        self.indexDirectoryURL = indexDirectoryURL
    }

    /// Standard storage directory: `~/Library/Application Support/MoleGUI/index/`.
    public static func defaultIndexDirectoryURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("MoleGUI", isDirectory: true)
            .appendingPathComponent("index", isDirectory: true)
    }

    public func ensureIndexDirectoryExists() throws {
        try FileManager.default.createDirectory(at: indexDirectoryURL, withIntermediateDirectories: true)
    }

    /// Deterministic DB path for `rootPath` on its current volume.
    public func databaseURL(forRoot rawRoot: String) -> URL {
        let normRoot = NativeDiskScanTree.normalizePath(rawRoot)
        let volUUID = DiskIndexVolumeIdentity.volumeIdentifier(for: normRoot)
        let filename = DiskIndexVolumeIdentity.databaseFilename(forRoot: normRoot, volumeUUID: volUUID)
        return indexDirectoryURL.appendingPathComponent(filename, isDirectory: false)
    }

    /// Lists all valid MoleGUI SQLite index databases under `indexDirectoryURL`, sorted newest-scanned first.
    public func listIndexes() -> [DiskIndexEntryInfo] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexDirectoryURL.path),
              let contents = try? fm.contentsOfDirectory(
                  at: indexDirectoryURL,
                  includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey],
                  options: [.skipsHiddenFiles]
              )
        else {
            return []
        }

        var items: [DiskIndexEntryInfo] = []
        for url in contents where url.pathExtension == "sqlite" {
            guard isSafeRegularIndexFile(url) else { continue }
            guard let db = try? DiskIndexDatabase.openExisting(at: url) else { continue }
            let meta = try? db.loadMetadata()
            db.close()
            guard let meta else { continue }

            let totalBytes = DiskIndexDatabase.totalDiskBytes(at: url)
            items.append(
                DiskIndexEntryInfo(
                    databaseURL: url,
                    filename: url.lastPathComponent,
                    rootPath: meta.rootPath,
                    volumeUUID: meta.volumeUUID,
                    sizeBytes: totalBytes,
                    lastScanAt: meta.lastScanAt,
                    lastAccessedAt: meta.lastAccessedAt,
                    totalFiles: meta.totalFiles,
                    totalDirectories: meta.totalDirectories,
                    storedNodeCount: meta.storedNodeCount,
                    aggregatedFileCount: meta.aggregatedFileCount,
                    isWholeVolume: meta.isWholeVolume,
                    hasFSEventsCursor: (meta.fsEventsUUID != nil && meta.fsEventsLastEventID > 0)
                )
            )
        }

        return items.sorted { lhs, rhs in
            if lhs.lastScanAt != rhs.lastScanAt { return lhs.lastScanAt > rhs.lastScanAt }
            return lhs.rootPath < rhs.rootPath
        }
    }

    /// Finds the best existing on-disk index covering `rawPath` on the same volume:
    /// prefers exact root match, then most specific enclosing root (longest `rootPath`), then freshest.
    public func bestMatchingIndex(forPath rawPath: String) -> DiskIndexEntryInfo? {
        let norm = NativeDiskScanTree.normalizePath(rawPath)
        let targetVol = DiskIndexVolumeIdentity.volumeIdentifier(for: norm)

        // Fast O(1) probe for exact root match first
        let exactURL = databaseURL(forRoot: norm)
        if FileManager.default.fileExists(atPath: exactURL.path),
           isSafeRegularIndexFile(exactURL),
           let db = try? DiskIndexDatabase.openExisting(at: exactURL) {
            let meta = try? db.loadMetadata()
            db.close()
            if let meta, meta.rootPath == norm, meta.volumeUUID == targetVol {
                return DiskIndexEntryInfo(
                    databaseURL: exactURL,
                    filename: exactURL.lastPathComponent,
                    rootPath: meta.rootPath,
                    volumeUUID: meta.volumeUUID,
                    sizeBytes: DiskIndexDatabase.totalDiskBytes(at: exactURL),
                    lastScanAt: meta.lastScanAt,
                    lastAccessedAt: meta.lastAccessedAt,
                    totalFiles: meta.totalFiles,
                    totalDirectories: meta.totalDirectories,
                    storedNodeCount: meta.storedNodeCount,
                    aggregatedFileCount: meta.aggregatedFileCount,
                    isWholeVolume: meta.isWholeVolume,
                    hasFSEventsCursor: (meta.fsEventsUUID != nil && meta.fsEventsLastEventID > 0)
                )
            }
        }

        // Otherwise check all indexes for an enclosing root on the same volume
        let all = listIndexes()
        let enclosing = all.filter { entry in
            guard entry.volumeUUID == targetVol else { return false }
            if entry.rootPath == norm { return true }
            if entry.rootPath == "/" { return norm.hasPrefix("/") && !PathSafety.isExternalVolume(norm) }
            return norm.hasPrefix(entry.rootPath + "/")
        }
        return enclosing.sorted { lhs, rhs in
            if lhs.rootPath.count != rhs.rootPath.count {
                return lhs.rootPath.count > rhs.rootPath.count
            }
            return lhs.lastScanAt > rhs.lastScanAt
        }.first
    }

    /// Returns all existing indexes covering `affectedPaths` (used after Trash/PermanentDelete/Undo
    /// so every covering index DB stays consistent).
    public func indexesCovering(paths rawPaths: [String]) -> [DiskIndexEntryInfo] {
        let norms = rawPaths.map { NativeDiskScanTree.normalizePath($0) }
        guard !norms.isEmpty else { return [] }
        return listIndexes().filter { entry in
            norms.contains { p in
                if p == entry.rootPath { return true }
                if entry.rootPath == "/" { return p.hasPrefix("/") && !PathSafety.isExternalVolume(p) }
                return p.hasPrefix(entry.rootPath + "/")
            }
        }
    }

    public func totalIndexBytes() -> Int64 {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(at: indexDirectoryURL, includingPropertiesForKeys: nil) else {
            return 0
        }
        var total: Int64 = 0
        for url in contents where isAllowedIndexFilename(url.lastPathComponent) {
            var st = Darwin.stat()
            if url.path.withCString({ Darwin.lstat($0, &st) }) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                total += max(0, Int64(st.st_size))
            }
        }
        return total
    }

    // MARK: - Strict Safe Deletion & Auto-Prune (Requirement 5)

    /// Validates that `fileURL` is strictly a direct regular SQLite index file inside
    /// `indexDirectoryURL` (rejecting symlinks, directories, path traversal, and any file outside).
    public func validateIndexFileForDeletion(_ fileURL: URL) throws {
        let filename = fileURL.lastPathComponent
        guard isAllowedIndexFilename(filename),
              !filename.contains("/"),
              filename != ".",
              filename != ".."
        else {
            throw DiskIndexError.unsafeIndexDeletionPath(fileURL.path)
        }

        let canonicalIndexDir = indexDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let canonicalParent = fileURL.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL.path

        guard canonicalParent == canonicalIndexDir else {
            throw DiskIndexError.unsafeIndexDeletionPath(fileURL.path)
        }

        // Check via lstat that the target (if present) is a regular file, NEVER a symlink or directory
        var st = Darwin.stat()
        let rc = fileURL.path.withCString { Darwin.lstat($0, &st) }
        if rc == 0 {
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                throw DiskIndexError.unsafeIndexDeletionPath(fileURL.path)
            }
        }
    }

    private func isSafeRegularIndexFile(_ fileURL: URL) -> Bool {
        (try? validateIndexFileForDeletion(fileURL)) != nil
    }

    private func isAllowedIndexFilename(_ name: String) -> Bool {
        name.hasSuffix(".sqlite") || name.hasSuffix(".sqlite-wal") || name.hasSuffix(".sqlite-shm")
    }

    /// Safely removes a single index database and its `-wal`/`-shm` sidecars after strict path validation.
    @discardableResult
    public func deleteIndex(at dbURL: URL) throws -> Int64 {
        try validateIndexFileForDeletion(dbURL)
        guard dbURL.pathExtension == "sqlite" else {
            throw DiskIndexError.unsafeIndexDeletionPath(dbURL.path)
        }
        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let shmURL = URL(fileURLWithPath: dbURL.path + "-shm")
        try validateIndexFileForDeletion(walURL)
        try validateIndexFileForDeletion(shmURL)

        let bytesBefore = DiskIndexDatabase.totalDiskBytes(at: dbURL)
        let fm = FileManager.default
        for url in [dbURL, walURL, shmURL] {
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
        }
        return bytesBefore
    }

    /// Clears ONLY MoleGUI's own SQLite index files inside `indexDirectoryURL`.
    @discardableResult
    public func clearAllIndexes() throws -> (removedCount: Int, reclaimedBytes: Int64) {
        let fm = FileManager.default
        guard fm.fileExists(atPath: indexDirectoryURL.path) else {
            return (0, 0)
        }
        let contents = try fm.contentsOfDirectory(at: indexDirectoryURL, includingPropertiesForKeys: nil)
        var removedDBs = 0
        var reclaimedBytes: Int64 = 0

        for url in contents {
            guard isAllowedIndexFilename(url.lastPathComponent) else { continue }
            try validateIndexFileForDeletion(url)
            var st = Darwin.stat()
            if url.path.withCString({ Darwin.lstat($0, &st) }) == 0, (st.st_mode & S_IFMT) == S_IFREG {
                reclaimedBytes += max(0, Int64(st.st_size))
                if url.pathExtension == "sqlite" {
                    removedDBs += 1
                }
                try fm.removeItem(at: url)
            }
        }
        return (removedDBs, reclaimedBytes)
    }

    /// Auto-prunes stale indexes (older than `policy.maxAgeDays`) and enforces `policy.maxTotalBytes`
    /// by removing least-recently-accessed indexes first, never removing `excluding` active DBs.
    @discardableResult
    public func pruneIfNeeded(
        policy: DiskIndexPrunePolicy = .default,
        excluding excludedURLs: Set<URL> = [],
        referenceDate: Date = Date()
    ) -> DiskIndexPruneResult {
        let excludedPaths = Set(excludedURLs.map { $0.resolvingSymlinksInPath().standardizedFileURL.path })
        let all = listIndexes()
        let cutoff = referenceDate.addingTimeInterval(-Double(policy.maxAgeDays) * 86_400.0)

        var removedCount = 0
        var reclaimedBytes: Int64 = 0
        var survivors: [DiskIndexEntryInfo] = []

        // Pass 1: remove indexes older than maxAgeDays (based on lastAccessedAt)
        for entry in all {
            let normPath = entry.databaseURL.resolvingSymlinksInPath().standardizedFileURL.path
            if !excludedPaths.contains(normPath) && entry.lastAccessedAt < cutoff {
                if let freed = try? deleteIndex(at: entry.databaseURL) {
                    removedCount += 1
                    reclaimedBytes += freed
                    continue
                }
            }
            survivors.append(entry)
        }

        // Pass 2: enforce maxTotalBytes cap (oldest lastAccessedAt first)
        var totalBytes = survivors.reduce(Int64(0)) { $0 + $1.sizeBytes }
        if totalBytes > policy.maxTotalBytes {
            let oldestFirst = survivors.sorted { $0.lastAccessedAt < $1.lastAccessedAt }
            var kept: [DiskIndexEntryInfo] = []
            for entry in oldestFirst {
                let normPath = entry.databaseURL.resolvingSymlinksInPath().standardizedFileURL.path
                if totalBytes > policy.maxTotalBytes && !excludedPaths.contains(normPath) {
                    if let freed = try? deleteIndex(at: entry.databaseURL) {
                        removedCount += 1
                        reclaimedBytes += freed
                        totalBytes = max(0, totalBytes - entry.sizeBytes)
                        continue
                    }
                }
                kept.append(entry)
            }
            survivors = kept
        }

        return DiskIndexPruneResult(
            removedCount: removedCount,
            reclaimedBytes: reclaimedBytes,
            remainingCount: survivors.count,
            remainingBytes: max(0, totalBytes)
        )
    }
}
