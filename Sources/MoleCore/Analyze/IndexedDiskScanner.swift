import Darwin
import Foundation
import os

// MARK: - Indexed Persistent Disk Scanner (Stage p17)

public struct IndexedDiskScanOptions: Sendable, Equatable {
    public let workerCount: Int
    public let useBulkAPI: Bool
    public let maxReportedUnreadablePaths: Int
    public let progressIntervalMilliseconds: Int
    public let heartbeatIntervalMilliseconds: Int
    public let compactionPolicy: DiskIndexCompactionPolicy
    public let useFSEvents: Bool
    public let forceFullScan: Bool
    /// Optional explicit directory paths to treat as dirty during incremental fallback/testing.
    public let hintedChangedDirectories: Set<String>

    public init(
        workerCount: Int = 4,
        useBulkAPI: Bool = true,
        maxReportedUnreadablePaths: Int = 200,
        progressIntervalMilliseconds: Int = 80,
        heartbeatIntervalMilliseconds: Int = 200,
        compactionPolicy: DiskIndexCompactionPolicy = .standard,
        useFSEvents: Bool = true,
        forceFullScan: Bool = false,
        hintedChangedDirectories: Set<String> = []
    ) {
        self.workerCount = min(max(workerCount, 1), 8)
        self.useBulkAPI = useBulkAPI
        self.maxReportedUnreadablePaths = max(1, maxReportedUnreadablePaths)
        self.progressIntervalMilliseconds = max(20, progressIntervalMilliseconds)
        self.heartbeatIntervalMilliseconds = max(50, heartbeatIntervalMilliseconds)
        self.compactionPolicy = compactionPolicy
        self.useFSEvents = useFSEvents
        self.forceFullScan = forceFullScan
        self.hintedChangedDirectories = hintedChangedDirectories
    }
}

public final class IndexedDiskScanHandle: @unchecked Sendable {
    public let progressStream: AsyncStream<NativeDiskScanProgress>
    public let resultTask: Task<DiskIndexScanSummary, Error>
    private let onCancel: @Sendable () -> Void

    public init(
        progressStream: AsyncStream<NativeDiskScanProgress>,
        resultTask: Task<DiskIndexScanSummary, Error>,
        onCancel: @escaping @Sendable () -> Void
    ) {
        self.progressStream = progressStream
        self.resultTask = resultTask
        self.onCancel = onCancel
    }

    public func cancel() {
        onCancel()
    }
}

/// Persistent SQLite-backed concurrent disk scanner with bounded memory,
/// compact small-file aggregation, FSEvents + mtime incremental updates,
/// whole-volume (`/`) firmlink handling, and post-removal/undo index patching.
public struct IndexedDiskScanner: Sendable {
    private let dirReader: NativeDirectoryReading
    private let fsEventsReader: FSEventsHistoryReading

    public init(
        dirReader: NativeDirectoryReading = LiveMacOSDirectoryReader(),
        fsEventsReader: FSEventsHistoryReading = LiveFSEventsHistoryReader()
    ) {
        self.dirReader = dirReader
        self.fsEventsReader = fsEventsReader
    }

    public func startScan(
        rootPath: String,
        databaseURL: URL,
        options: IndexedDiskScanOptions = IndexedDiskScanOptions()
    ) -> IndexedDiskScanHandle {
        let (stream, continuation) = AsyncStream<NativeDiskScanProgress>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        let reader = self.dirReader
        let fseReader = self.fsEventsReader

        let resultTask = Task<DiskIndexScanSummary, Error> {
            try await withCheckedThrowingContinuation { resultContinuation in
                let coordQueue = DispatchQueue(
                    label: "com.wszf.MoleGUI.indexedDiskScanner.coord",
                    qos: .userInitiated
                )
                coordQueue.async {
                    do {
                        let summary = try Self.runSynchronously(
                            rootPath: rootPath,
                            databaseURL: databaseURL,
                            options: options,
                            reader: reader,
                            fsEventsReader: fseReader,
                            cancelFlag: cancelFlag,
                            progressContinuation: continuation
                        )
                        continuation.finish()
                        resultContinuation.resume(returning: summary)
                    } catch {
                        continuation.finish()
                        resultContinuation.resume(throwing: error)
                    }
                }
            }
        }

        return IndexedDiskScanHandle(
            progressStream: stream,
            resultTask: resultTask,
            onCancel: {
                cancelFlag.withLock { $0 = true }
                resultTask.cancel()
            }
        )
    }

    /// Synchronous convenience API for CLI benchmarks, tests, and background tasks.
    public func scanSynchronously(
        rootPath: String,
        databaseURL: URL,
        options: IndexedDiskScanOptions = IndexedDiskScanOptions()
    ) throws -> DiskIndexScanSummary {
        let (_, continuation) = AsyncStream<NativeDiskScanProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        defer { continuation.finish() }
        return try Self.runSynchronously(
            rootPath: rootPath,
            databaseURL: databaseURL,
            options: options,
            reader: dirReader,
            fsEventsReader: fsEventsReader,
            cancelFlag: cancelFlag,
            progressContinuation: continuation
        )
    }

    // MARK: - Post-Removal & Post-Undo Index Updates (Requirement 6)

    /// Updates an existing SQLite index in-place after files/directories were moved to Trash
    /// or permanently deleted: deletes removed subtree rows, rescans affected parent dirs
    /// (so `dir_aggregates`, top-N files, and mtime stay accurate), and re-aggregates ancestors.
    public func applyRemovedPaths(
        _ rawPaths: [String],
        databaseURL: URL,
        compactionPolicy: DiskIndexCompactionPolicy = .standard
    ) throws -> DiskIndexMetadata? {
        guard !rawPaths.isEmpty else { return nil }
        let db = try DiskIndexDatabase.openExisting(at: databaseURL)
        defer { db.close() }
        guard let oldMeta = try db.loadMetadata() else { return nil }

        let normRoot = oldMeta.rootPath
        let normalizedTargets = rawPaths
            .map { NativeDiskScanTree.normalizePath($0) }
            .filter { Self.path($0, isInsideOrEqual: normRoot) }
        guard !normalizedTargets.isEmpty else { return oldMeta }

        var dirtyDirIDs: Set<Int64> = []
        var parentPathsToRescan: Set<String> = []
        var seenHardLinks: Set<FileIdentity> = []

        try db.withTransaction {
            for target in normalizedTargets {
                if target == normRoot { continue }
                if let nodeID = try db.nodeID(forPath: target, rootPath: normRoot),
                   let row = try db.node(byID: nodeID) {
                    if row.parent >= 0 {
                        dirtyDirIDs.insert(row.parent)
                    }
                    try db.deleteSubtree(rootNodeID: nodeID)
                }
                try db.deleteUnreadablePaths(underPrefix: target)
                let parentPath = NativeDiskScanTree.normalizePath((target as NSString).deletingLastPathComponent)
                if Self.path(parentPath, isInsideOrEqual: normRoot) {
                    parentPathsToRescan.insert(parentPath)
                }
            }

            let buffer = BulkDirBuffer()
            for parentPath in parentPathsToRescan.sorted() {
                guard let parentID = try db.nodeID(forPath: parentPath, rootPath: normRoot) else { continue }
                if case .success(let parentStat) = dirReader.lstatEntry(at: parentPath),
                   parentStat.kind == .directory {
                    try Self.rescanDirectoryDirectInTransaction(
                        db: db,
                        dirID: parentID,
                        dirPath: parentPath,
                        dirStat: parentStat,
                        rootPath: normRoot,
                        rootDevice: oldMeta.rootDevice,
                        policy: compactionPolicy,
                        reader: dirReader,
                        buffer: buffer,
                        seenHardLinks: &seenHardLinks,
                        recursiveNewSubdirs: true,
                        dirtyDirIDs: &dirtyDirIDs
                    )
                    dirtyDirIDs.insert(parentID)
                }
            }

            try db.rollupAncestors(of: dirtyDirIDs)
        }

        let updated = try Self.refreshAndSaveMetadata(
            db: db,
            previous: oldMeta,
            fsEventsReader: fsEventsReader,
            scanDuration: oldMeta.scanDuration,
            usedBulkAPI: oldMeta.usedBulkAPI,
            skippedCloudDelta: 0,
            hardLinkDupesDelta: 0
        )
        try db.checkpointAndCompactIfNeeded()
        return updated
    }

    /// Updates an existing SQLite index in-place after Undo restored items from Trash:
    /// rescans affected parent directories (including any restored subtrees) and re-aggregates ancestors.
    public func applyRestoredPaths(
        _ rawPaths: [String],
        databaseURL: URL,
        compactionPolicy: DiskIndexCompactionPolicy = .standard
    ) throws -> DiskIndexMetadata? {
        guard !rawPaths.isEmpty else { return nil }
        let db = try DiskIndexDatabase.openExisting(at: databaseURL)
        defer { db.close() }
        guard let oldMeta = try db.loadMetadata() else { return nil }

        let normRoot = oldMeta.rootPath
        var parentPathsToRescan: Set<String> = []
        for raw in rawPaths {
            let norm = NativeDiskScanTree.normalizePath(raw)
            guard Self.path(norm, isInsideOrEqual: normRoot) else { continue }
            if norm == normRoot {
                parentPathsToRescan.insert(normRoot)
            } else {
                let parent = NativeDiskScanTree.normalizePath((norm as NSString).deletingLastPathComponent)
                if Self.path(parent, isInsideOrEqual: normRoot) {
                    parentPathsToRescan.insert(parent)
                }
            }
        }
        guard !parentPathsToRescan.isEmpty else { return oldMeta }

        var dirtyDirIDs: Set<Int64> = []
        var seenHardLinks: Set<FileIdentity> = []

        try db.withTransaction {
            let buffer = BulkDirBuffer()
            for parentPath in parentPathsToRescan.sorted() {
                guard let parentID = try db.nodeID(forPath: parentPath, rootPath: normRoot) else { continue }
                if case .success(let parentStat) = dirReader.lstatEntry(at: parentPath),
                   parentStat.kind == .directory {
                    try Self.rescanDirectoryDirectInTransaction(
                        db: db,
                        dirID: parentID,
                        dirPath: parentPath,
                        dirStat: parentStat,
                        rootPath: normRoot,
                        rootDevice: oldMeta.rootDevice,
                        policy: compactionPolicy,
                        reader: dirReader,
                        buffer: buffer,
                        seenHardLinks: &seenHardLinks,
                        recursiveNewSubdirs: true,
                        dirtyDirIDs: &dirtyDirIDs
                    )
                    dirtyDirIDs.insert(parentID)
                }
            }
            try db.rollupAncestors(of: dirtyDirIDs)
        }

        let updated = try Self.refreshAndSaveMetadata(
            db: db,
            previous: oldMeta,
            fsEventsReader: fsEventsReader,
            scanDuration: oldMeta.scanDuration,
            usedBulkAPI: oldMeta.usedBulkAPI,
            skippedCloudDelta: 0,
            hardLinkDupesDelta: 0
        )
        try db.checkpointAndCompactIfNeeded()
        return updated
    }

    // MARK: - Core Synchronous Orchestrator

    private struct FileIdentity: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    private struct PreparedFileRow: Sendable {
        let id: Int64?
        let name: String
        let flags: Int64
        let device: UInt64
        let inode: UInt64
        let allocated: Int64
        let apparent: Int64
    }

    private struct PreparedSubdirStub: Sendable {
        let id: Int64
        let name: String
        let path: String
        let entry: RawDirEntry
        let isDataless: Bool
    }

    private struct PreparedDirectoryWrite: Sendable {
        let dirID: Int64
        let dirPath: String
        let dirFlags: Int64
        let dirDevice: UInt64
        let dirInode: UInt64
        let dirMtimeSec: Int64
        let dirMtimeNsec: Int64
        let storedFiles: [PreparedFileRow]
        let aggregates: [DiskIndexAggregateBucket]
        let subdirs: [PreparedSubdirStub]
        let unreadableEntries: [UnreadableScanPath]
    }

    private static func runSynchronously(
        rootPath rawRootPath: String,
        databaseURL: URL,
        options: IndexedDiskScanOptions,
        reader: NativeDirectoryReading,
        fsEventsReader: FSEventsHistoryReading,
        cancelFlag: OSAllocatedUnfairLock<Bool>,
        progressContinuation: AsyncStream<NativeDiskScanProgress>.Continuation
    ) throws -> DiskIndexScanSummary {
        let startTime = CFAbsoluteTimeGetCurrent()
        let normRoot = NativeDiskScanTree.normalizePath(rawRootPath)
        let isCancelled: @Sendable () -> Bool = { cancelFlag.withLock { $0 } }

        // Validate root via lstat (do NOT follow symlink as scan root)
        let rootEntry: RawDirEntry
        switch reader.lstatEntry(at: normRoot) {
        case .success(let entry):
            rootEntry = entry
        case .failure(let err):
            if err.code == ENOENT {
                throw NativeDiskScanError.pathDoesNotExist(normRoot)
            }
            throw NativeDiskScanError.accessDenied(normRoot, errnoCode: err.code)
        }

        if rootEntry.kind == .symlink {
            throw NativeDiskScanError.symlinkRootNotAllowed(normRoot)
        }
        guard rootEntry.kind == .directory else {
            throw NativeDiskScanError.notADirectory(normRoot)
        }

        let db = try DiskIndexDatabase.openOrCreate(at: databaseURL, resetIfVersionMismatch: true)
        defer { db.close() }

        // Decide incremental vs full scan
        if !options.forceFullScan,
           let existingMeta = try db.loadMetadata(),
           existingMeta.rootPath == normRoot,
           let existingRoot = try db.rootNode(),
           existingRoot.device == rootEntry.device,
           existingRoot.inode == rootEntry.inode {
            return try runIncrementalScan(
                db: db,
                databaseURL: databaseURL,
                normRoot: normRoot,
                rootEntry: rootEntry,
                existingMeta: existingMeta,
                existingRoot: existingRoot,
                options: options,
                reader: reader,
                fsEventsReader: fsEventsReader,
                startTime: startTime,
                isCancelled: isCancelled,
                progressContinuation: progressContinuation
            )
        }

        return try runFullScan(
            db: db,
            databaseURL: databaseURL,
            normRoot: normRoot,
            rootEntry: rootEntry,
            options: options,
            reader: reader,
            fsEventsReader: fsEventsReader,
            startTime: startTime,
            isCancelled: isCancelled,
            progressContinuation: progressContinuation
        )
    }

    // MARK: - Full Scan (4 Workers + Bounded Channel + Single SQLite Writer)

    private final class FullWorkQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private let isCancelledFn: @Sendable () -> Bool
        private var stack: [(Int64, String, RawDirEntry)] = []
        private var activeWorkers = 0

        init(isCancelled: @escaping @Sendable () -> Bool) {
            self.isCancelledFn = isCancelled
        }

        func seed(id: Int64, path: String, entry: RawDirEntry) {
            condition.lock()
            stack.append((id, path, entry))
            condition.unlock()
        }

        func wakeAll() {
            condition.lock()
            condition.broadcast()
            condition.unlock()
        }

        func popNext() -> (Int64, String, RawDirEntry)? {
            condition.lock()
            defer { condition.unlock() }
            while true {
                if isCancelledFn() { return nil }
                if let next = stack.popLast() {
                    activeWorkers += 1
                    return next
                }
                if activeWorkers == 0 {
                    condition.broadcast()
                    return nil
                }
                condition.wait(until: Date().addingTimeInterval(0.05))
            }
        }

        func finishDirectory(pushing children: [(Int64, String, RawDirEntry)]) {
            condition.lock()
            if !children.isEmpty {
                for c in children.reversed() {
                    stack.append(c)
                }
            }
            activeWorkers -= 1
            if !children.isEmpty || (stack.isEmpty && activeWorkers == 0) {
                condition.broadcast()
            }
            condition.unlock()
        }
    }

    /// Bounded producer-consumer channel giving backpressure so workers never buffer
    /// more than `capacity` directories in RAM ahead of the single SQLite writer.
    private final class BoundedWriteChannel: @unchecked Sendable {
        private let condition = NSCondition()
        private let capacity: Int
        private let isCancelledFn: @Sendable () -> Bool
        private var queue: [PreparedDirectoryWrite] = []
        private var closed = false
        private var writerError: Error?

        init(capacity: Int = 384, isCancelled: @escaping @Sendable () -> Bool) {
            self.capacity = capacity
            self.isCancelledFn = isCancelled
        }

        func push(_ item: PreparedDirectoryWrite) {
            condition.lock()
            while queue.count >= capacity && !closed && writerError == nil && !isCancelledFn() {
                condition.wait(until: Date().addingTimeInterval(0.05))
            }
            if !closed && writerError == nil && !isCancelledFn() {
                queue.append(item)
                condition.signal()
            }
            condition.unlock()
        }

        func drainBatch(maxCount: Int = 256) -> [PreparedDirectoryWrite]? {
            condition.lock()
            defer { condition.unlock() }
            while queue.isEmpty && !closed && !isCancelledFn() {
                condition.wait(until: Date().addingTimeInterval(0.05))
            }
            if queue.isEmpty {
                return nil
            }
            let take = min(maxCount, queue.count)
            let batch = Array(queue.prefix(take))
            queue.removeFirst(take)
            condition.broadcast()
            return batch
        }

        func close() {
            condition.lock()
            closed = true
            condition.broadcast()
            condition.unlock()
        }

        func recordWriterError(_ error: Error) {
            condition.lock()
            if writerError == nil { writerError = error }
            closed = true
            condition.broadcast()
            condition.unlock()
        }

        func errorIfAny() -> Error? {
            condition.lock()
            defer { condition.unlock() }
            return writerError
        }
    }

    private struct ScanCounters {
        var nextNodeID: Int64 = 1
        var scannedFiles: Int64 = 0
        var scannedDirectories: Int64 = 1
        var scannedAllocatedBytes: Int64 = 0
        var scannedApparentBytes: Int64 = 0
        var totalUnreadableCount: Int = 0
        var reportedUnreadableCount: Int = 0
        var skippedCloudCount: Int = 0
        var hardLinkDuplicatesSkipped: Int = 0
        var currentDirectory: String = ""
        var lastProgressEmitTime: CFAbsoluteTime = 0
        var usedBulkAPI: Bool = false
    }

    private static func runFullScan(
        db: DiskIndexDatabase,
        databaseURL: URL,
        normRoot: String,
        rootEntry: RawDirEntry,
        options: IndexedDiskScanOptions,
        reader: NativeDirectoryReading,
        fsEventsReader: FSEventsHistoryReading,
        startTime: CFAbsoluteTime,
        isCancelled: @escaping @Sendable () -> Bool,
        progressContinuation: AsyncStream<NativeDiskScanProgress>.Continuation
    ) throws -> DiskIndexScanSummary {
        let rootDevice = rootEntry.device
        let volumeUUID = DiskIndexVolumeIdentity.volumeIdentifier(for: normRoot)
        let isWholeVolume = WholeVolumeScanPolicy.isWholeVolumeRoot(normRoot)
        // Capture FSEvents cursor BEFORE scanning so any change during the scan is caught next time!
        let fseCursor = fsEventsReader.currentCursor(forPath: normRoot, device: rootDevice)

        let rootName = normRoot == "/" ? "/" : (normRoot as NSString).lastPathComponent
        let rootCategory = DiskItemClassifier.classify(path: normRoot, name: rootName, isDir: true)

        try db.withTransaction {
            try db.resetAllDataTables()
            let rootFlags = DiskIndexNodeFlags.encode(
                isDir: true,
                scanStatus: rootEntry.isDataless ? .unavailable : .complete,
                category: rootCategory
            )
            _ = try db.insertNode(
                explicitID: 0,
                parent: -1,
                name: rootName,
                flags: rootFlags,
                device: rootEntry.device,
                inode: rootEntry.inode,
                mtimeSec: rootEntry.mtimeSec,
                mtimeNsec: rootEntry.mtimeNsec,
                allocatedBytes: 0,
                apparentBytes: 0,
                fileCount: 0
            )
            if rootEntry.isDataless {
                try db.insertUnreadablePaths([
                    UnreadableScanPath(
                        path: normRoot,
                        reason: "iCloud 云端占位目录（已跳过，不触发下载）",
                        errnoCode: 0,
                        isCloudPlaceholder: true
                    )
                ])
            }
        }

        if rootEntry.isDataless {
            let duration = CFAbsoluteTimeGetCurrent() - startTime
            let now = Date()
            let meta = DiskIndexMetadata(
                rootPath: normRoot,
                volumeUUID: volumeUUID,
                rootDevice: rootDevice,
                fsEventsUUID: fseCursor.uuid,
                fsEventsLastEventID: fseCursor.eventID,
                lastScanAt: now,
                lastAccessedAt: now,
                scanDuration: duration,
                totalFiles: 0,
                totalDirectories: 1,
                totalAllocatedBytes: 0,
                totalApparentBytes: 0,
                totalUnreadableCount: 1,
                skippedCloudCount: 1,
                hardLinkDuplicatesSkipped: 0,
                usedBulkAPI: options.useBulkAPI,
                isWholeVolume: isWholeVolume,
                storedNodeCount: 1,
                aggregatedFileCount: 0
            )
            try db.withTransaction { try db.saveMetadata(meta) }
            try db.checkpointAndCompactIfNeeded()
            return DiskIndexScanSummary(
                databaseURL: databaseURL,
                metadata: meta,
                strategy: .fullScan,
                reusedDirectoryCount: 0,
                rescannedDirectoryCount: 1,
                databaseSizeBytes: DiskIndexDatabase.totalDiskBytes(at: databaseURL)
            )
        }

        let countersLock = OSAllocatedUnfairLock(initialState: ScanCounters(
            currentDirectory: normRoot,
            lastProgressEmitTime: startTime
        ))
        let hardLinkLock = OSAllocatedUnfairLock(initialState: Set<FileIdentity>())
        let workQueue = FullWorkQueue(isCancelled: isCancelled)
        let writeChannel = BoundedWriteChannel(capacity: 128, isCancelled: isCancelled)

        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normRoot,
                scannedFiles: 0,
                scannedDirectories: 1,
                scannedAllocatedBytes: 0,
                scannedApparentBytes: 0,
                unreadableCount: 0,
                skippedCloudCount: 0,
                currentDirectory: normRoot,
                elapsed: 0,
                isHeartbeat: false,
                reusedDirectories: 0,
                isIncremental: false,
                phaseLabel: isWholeVolume ? "正在索引整个启动卷…" : "正在建立磁盘索引…"
            )
        )

        // Heartbeat timer
        let timerQueue = DispatchQueue(label: "com.wszf.MoleGUI.indexedScanner.heartbeat", qos: .userInitiated)
        let heartbeat = DispatchSource.makeTimerSource(queue: timerQueue)
        let hbInterval = DispatchTimeInterval.milliseconds(options.heartbeatIntervalMilliseconds)
        heartbeat.schedule(deadline: .now() + hbInterval, repeating: hbInterval)
        heartbeat.setEventHandler {
            guard !isCancelled() else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let prog = countersLock.withLock { c in
                NativeDiskScanProgress(
                    rootPath: normRoot,
                    scannedFiles: c.scannedFiles,
                    scannedDirectories: c.scannedDirectories,
                    scannedAllocatedBytes: c.scannedAllocatedBytes,
                    scannedApparentBytes: c.scannedApparentBytes,
                    unreadableCount: c.totalUnreadableCount,
                    skippedCloudCount: c.skippedCloudCount,
                    currentDirectory: c.currentDirectory,
                    elapsed: now - startTime,
                    isHeartbeat: true,
                    reusedDirectories: 0,
                    isIncremental: false,
                    phaseLabel: isWholeVolume ? "正在索引整个启动卷…" : "正在建立磁盘索引…"
                )
            }
            progressContinuation.yield(prog)
        }
        heartbeat.resume()
        defer { heartbeat.cancel() }

        // Start single dedicated SQLite writer thread
        let writerGroup = DispatchGroup()
        let writerQueue = DispatchQueue(label: "com.wszf.MoleGUI.indexedScanner.sqliteWriter", qos: .userInitiated)
        writerGroup.enter()
        writerQueue.async {
            defer { writerGroup.leave() }
            while let batch = writeChannel.drainBatch(maxCount: 256) {
                if isCancelled() { break }
                autoreleasepool {
                    do {
                        try db.withTransaction {
                            for item in batch {
                                try db.updateDirectoryMetadata(
                                    id: item.dirID,
                                    flags: item.dirFlags,
                                    device: item.dirDevice,
                                    inode: item.dirInode,
                                    mtimeSec: item.dirMtimeSec,
                                    mtimeNsec: item.dirMtimeNsec
                                )
                                if !item.storedFiles.isEmpty || !item.aggregates.isEmpty {
                                    try db.insertDirectFilesAndAggregatesFresh(
                                        forDirID: item.dirID,
                                        files: item.storedFiles.map { ($0.id, $0.name, $0.flags, $0.device, $0.inode, $0.allocated, $0.apparent) },
                                        aggregates: item.aggregates
                                    )
                                }
                                for sub in item.subdirs {
                                    let subCategory = DiskItemClassifier.classify(path: sub.path, name: sub.name, isDir: true)
                                    let subFlags = DiskIndexNodeFlags.encode(
                                        isDir: true,
                                        scanStatus: sub.isDataless ? .unavailable : .complete,
                                        category: subCategory
                                    )
                                    _ = try db.insertNode(
                                        explicitID: sub.id,
                                        parent: item.dirID,
                                        name: sub.name,
                                        flags: subFlags,
                                        device: sub.entry.device,
                                        inode: sub.entry.inode,
                                        mtimeSec: sub.entry.mtimeSec,
                                        mtimeNsec: sub.entry.mtimeNsec,
                                        allocatedBytes: 0,
                                        apparentBytes: 0,
                                        fileCount: 0
                                    )
                                }
                                if !item.unreadableEntries.isEmpty {
                                    try db.insertUnreadablePaths(item.unreadableEntries)
                                }
                            }
                        }
                    } catch {
                        writeChannel.recordWriterError(error)
                    }
                }
                if writeChannel.errorIfAny() != nil { break }
            }
        }

        // Seed root and launch bounded worker pool
        workQueue.seed(id: 0, path: normRoot, entry: rootEntry)
        let workerQueue = DispatchQueue(
            label: "com.wszf.MoleGUI.indexedScanner.workers",
            qos: .userInitiated,
            attributes: .concurrent
        )
        let workerGroup = DispatchGroup()
        let progressIntervalSec = Double(options.progressIntervalMilliseconds) / 1000.0

        for _ in 0 ..< options.workerCount {
            workerGroup.enter()
            workerQueue.async {
                defer { workerGroup.leave() }
                let buffer = BulkDirBuffer()

                while let (dirID, dirPath, dirStat) = workQueue.popNext() {
                    if isCancelled() || writeChannel.errorIfAny() != nil {
                        workQueue.finishDirectory(pushing: [])
                        break
                    }

                    let subdirsToPush: [(Int64, String, RawDirEntry)] = autoreleasepool {
                        let readResult = reader.readDirectory(
                            at: dirPath,
                            useBulkAPI: options.useBulkAPI,
                            buffer: buffer,
                            shouldCancel: isCancelled
                        )

                        if isCancelled() {
                            return []
                        }

                        let prepared = Self.prepareDirectoryWrite(
                            dirID: dirID,
                            dirPath: dirPath,
                            dirStat: dirStat,
                            readResult: readResult,
                            rootPath: normRoot,
                            rootDevice: rootDevice,
                            policy: options.compactionPolicy,
                            maxReportedUnreadable: options.maxReportedUnreadablePaths,
                            countersLock: countersLock,
                            hardLinkLock: hardLinkLock,
                            startTime: startTime,
                            progressIntervalSec: progressIntervalSec,
                            isWholeVolume: isWholeVolume
                        )

                        writeChannel.push(prepared.write)

                        if let prog = prepared.progressToEmit {
                            progressContinuation.yield(prog)
                        }

                        return prepared.subdirsToEnqueue
                    }

                    if isCancelled() {
                        workQueue.finishDirectory(pushing: [])
                        break
                    }

                    workQueue.finishDirectory(pushing: subdirsToPush)
                }
            }
        }

        workerGroup.wait()
        writeChannel.close()
        writerGroup.wait()

        if let writerErr = writeChannel.errorIfAny() {
            throw writerErr
        }
        if isCancelled() {
            // Wipe incomplete index so a cancelled first scan never pretends to be complete
            try? db.withTransaction { try db.resetAllDataTables() }
            throw CancellationError()
        }

        // Persist seen hardlink identities (compact: only linkCount > 1) and release set immediately
        let hardLinksSnapshot: [FileIdentity] = hardLinkLock.withLock { set in
            let arr = Array(set)
            set.removeAll(keepingCapacity: false)
            return arr
        }

        // Bottom-up rollup in SQLite (zero full-tree RAM)
        let rollupProg = countersLock.withLock { c in
            NativeDiskScanProgress(
                rootPath: normRoot,
                scannedFiles: c.scannedFiles,
                scannedDirectories: c.scannedDirectories,
                scannedAllocatedBytes: c.scannedAllocatedBytes,
                scannedApparentBytes: c.scannedApparentBytes,
                unreadableCount: c.totalUnreadableCount,
                skippedCloudCount: c.skippedCloudCount,
                currentDirectory: normRoot,
                elapsed: CFAbsoluteTimeGetCurrent() - startTime,
                isHeartbeat: false,
                reusedDirectories: 0,
                isIncremental: false,
                phaseLabel: "正在汇总目录统计并压缩索引…"
            )
        }
        progressContinuation.yield(rollupProg)

        try db.withTransaction {
            if !hardLinksSnapshot.isEmpty {
                for id in hardLinksSnapshot {
                    try db.insertHardLink(device: id.device, inode: id.inode)
                }
            }
            try db.rollupAllDirectories()
        }

        let finalRoot = try db.rootNode()
        let stats = try db.countStats()
        let finalCounters = countersLock.withLock { $0 }
        let duration = CFAbsoluteTimeGetCurrent() - startTime
        let now = Date()

        let meta = DiskIndexMetadata(
            rootPath: normRoot,
            volumeUUID: volumeUUID,
            rootDevice: rootDevice,
            fsEventsUUID: fseCursor.uuid,
            fsEventsLastEventID: fseCursor.eventID,
            lastScanAt: now,
            lastAccessedAt: now,
            scanDuration: duration,
            totalFiles: finalRoot?.fileCount ?? finalCounters.scannedFiles,
            totalDirectories: stats.storedDirs,
            totalAllocatedBytes: finalRoot?.allocatedBytes ?? finalCounters.scannedAllocatedBytes,
            totalApparentBytes: finalRoot?.apparentBytes ?? finalCounters.scannedApparentBytes,
            totalUnreadableCount: finalCounters.totalUnreadableCount,
            skippedCloudCount: finalCounters.skippedCloudCount,
            hardLinkDuplicatesSkipped: finalCounters.hardLinkDuplicatesSkipped,
            usedBulkAPI: finalCounters.usedBulkAPI,
            isWholeVolume: isWholeVolume,
            storedNodeCount: stats.storedNodes,
            aggregatedFileCount: stats.aggregatedFiles
        )

        try db.withTransaction {
            try db.saveMetadata(meta)
        }
        try db.checkpointAndCompactIfNeeded()

        let dbBytes = DiskIndexDatabase.totalDiskBytes(at: databaseURL)
        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normRoot,
                scannedFiles: meta.totalFiles,
                scannedDirectories: meta.totalDirectories,
                scannedAllocatedBytes: meta.totalAllocatedBytes,
                scannedApparentBytes: meta.totalApparentBytes,
                unreadableCount: meta.totalUnreadableCount,
                skippedCloudCount: meta.skippedCloudCount,
                currentDirectory: normRoot,
                elapsed: duration,
                isHeartbeat: false,
                reusedDirectories: 0,
                isIncremental: false,
                phaseLabel: nil
            )
        )

        return DiskIndexScanSummary(
            databaseURL: databaseURL,
            metadata: meta,
            strategy: .fullScan,
            reusedDirectoryCount: 0,
            rescannedDirectoryCount: meta.totalDirectories,
            databaseSizeBytes: dbBytes
        )
    }

    // MARK: - Incremental Scan (FSEvents Replay with Automatic Mtime-Walk Fallback)

    private static func runIncrementalScan(
        db: DiskIndexDatabase,
        databaseURL: URL,
        normRoot: String,
        rootEntry: RawDirEntry,
        existingMeta: DiskIndexMetadata,
        existingRoot: DiskIndexNodeRow,
        options: IndexedDiskScanOptions,
        reader: NativeDirectoryReading,
        fsEventsReader: FSEventsHistoryReading,
        startTime: CFAbsoluteTime,
        isCancelled: @escaping @Sendable () -> Bool,
        progressContinuation: AsyncStream<NativeDiskScanProgress>.Continuation
    ) throws -> DiskIndexScanSummary {
        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normRoot,
                scannedFiles: existingMeta.totalFiles,
                scannedDirectories: existingMeta.totalDirectories,
                scannedAllocatedBytes: existingMeta.totalAllocatedBytes,
                scannedApparentBytes: existingMeta.totalApparentBytes,
                unreadableCount: existingMeta.totalUnreadableCount,
                skippedCloudCount: existingMeta.skippedCloudCount,
                currentDirectory: normRoot,
                elapsed: 0,
                isHeartbeat: false,
                reusedDirectories: 0,
                isIncremental: true,
                phaseLabel: options.useFSEvents ? "正在检查 FSEvents 变更记录…" : "正在增量比对目录时间戳…"
            )
        )

        // Attempt FSEvents history replay when enabled and cursor matches
        if options.useFSEvents && options.hintedChangedDirectories.isEmpty {
            let replay = fsEventsReader.replayChanges(
                rootPath: normRoot,
                device: rootEntry.device,
                storedUUID: existingMeta.fsEventsUUID,
                sinceEventID: existingMeta.fsEventsLastEventID,
                timeoutSeconds: 5.0,
                shouldCancel: isCancelled
            )

            if isCancelled() {
                throw CancellationError()
            }

            if !replay.requiresFallbackWalk {
                return try applyFSEventsIncrementalUpdate(
                    db: db,
                    databaseURL: databaseURL,
                    normRoot: normRoot,
                    existingMeta: existingMeta,
                    replay: replay,
                    options: options,
                    reader: reader,
                    startTime: startTime,
                    isCancelled: isCancelled,
                    progressContinuation: progressContinuation
                )
            }
        }

        // Fallback: mtime + inode incremental directory walk
        return try runMtimeWalkIncrementalUpdate(
            db: db,
            databaseURL: databaseURL,
            normRoot: normRoot,
            rootEntry: rootEntry,
            existingMeta: existingMeta,
            existingRoot: existingRoot,
            options: options,
            reader: reader,
            fsEventsReader: fsEventsReader,
            startTime: startTime,
            isCancelled: isCancelled,
            progressContinuation: progressContinuation
        )
    }

    private static func applyFSEventsIncrementalUpdate(
        db: DiskIndexDatabase,
        databaseURL: URL,
        normRoot: String,
        existingMeta: DiskIndexMetadata,
        replay: FSEventsReplayResult,
        options: IndexedDiskScanOptions,
        reader: NativeDirectoryReading,
        startTime: CFAbsoluteTime,
        isCancelled: @escaping @Sendable () -> Bool,
        progressContinuation: AsyncStream<NativeDiskScanProgress>.Continuation
    ) throws -> DiskIndexScanSummary {
        // Filter changed paths to those strictly inside `normRoot` and not excluded by WholeVolumeScanPolicy
        let validChanged = replay.changedDirectories.filter { p in
            path(p, isInsideOrEqual: normRoot) && !WholeVolumeScanPolicy.shouldSkipPathOrAncestor(p, scanRoot: normRoot)
        }
        let validSubtrees = replay.mustScanSubtrees.filter { p in
            path(p, isInsideOrEqual: normRoot) && !WholeVolumeScanPolicy.shouldSkipPathOrAncestor(p, scanRoot: normRoot)
        }

        // Zero changes since last scan -> instant O(1) reuse!
        if validChanged.isEmpty && validSubtrees.isEmpty {
            let duration = CFAbsoluteTimeGetCurrent() - startTime
            let now = Date()
            let updatedMeta = DiskIndexMetadata(
                rootPath: existingMeta.rootPath,
                volumeUUID: existingMeta.volumeUUID,
                rootDevice: existingMeta.rootDevice,
                fsEventsUUID: replay.volumeUUID ?? existingMeta.fsEventsUUID,
                fsEventsLastEventID: max(existingMeta.fsEventsLastEventID, replay.latestEventID),
                lastScanAt: now,
                lastAccessedAt: now,
                scanDuration: duration,
                totalFiles: existingMeta.totalFiles,
                totalDirectories: existingMeta.totalDirectories,
                totalAllocatedBytes: existingMeta.totalAllocatedBytes,
                totalApparentBytes: existingMeta.totalApparentBytes,
                totalUnreadableCount: existingMeta.totalUnreadableCount,
                skippedCloudCount: existingMeta.skippedCloudCount,
                hardLinkDuplicatesSkipped: existingMeta.hardLinkDuplicatesSkipped,
                usedBulkAPI: existingMeta.usedBulkAPI,
                isWholeVolume: existingMeta.isWholeVolume,
                storedNodeCount: existingMeta.storedNodeCount,
                aggregatedFileCount: existingMeta.aggregatedFileCount
            )
            try db.withTransaction { try db.saveMetadata(updatedMeta) }
            let dbBytes = DiskIndexDatabase.totalDiskBytes(at: databaseURL)
            return DiskIndexScanSummary(
                databaseURL: databaseURL,
                metadata: updatedMeta,
                strategy: .fsEvents,
                reusedDirectoryCount: updatedMeta.totalDirectories,
                rescannedDirectoryCount: 0,
                databaseSizeBytes: dbBytes
            )
        }

        var dirtyDirIDs: Set<Int64> = []
        var rescannedDirs: Int64 = 0
        var seenHardLinks: Set<FileIdentity> = []
        let buffer = BulkDirBuffer()

        try db.withTransaction {
            // 1. Subtree rescans (`MustScanSubDirs` / `RootChanged`)
            for subtreePath in validSubtrees.sorted() {
                if isCancelled() { throw CancellationError() }
                if let exactID = try db.nodeID(forPath: subtreePath, rootPath: normRoot) {
                    let count = try rescanSubtreeRecursivelyInTransaction(
                        db: db,
                        dirID: exactID,
                        dirPath: subtreePath,
                        rootPath: normRoot,
                        rootDevice: existingMeta.rootDevice,
                        policy: options.compactionPolicy,
                        reader: reader,
                        buffer: buffer,
                        seenHardLinks: &seenHardLinks,
                        dirtyDirIDs: &dirtyDirIDs,
                        isCancelled: isCancelled
                    )
                    rescannedDirs += count
                } else {
                    let (anchorID, anchorPath) = try nearestExistingDirectory(for: subtreePath, rootPath: normRoot, db: db)
                    if let anchorRow = try db.node(byID: anchorID),
                       anchorRow.scanStatus != .unavailable,
                       case .success(let aStat) = reader.lstatEntry(at: anchorPath),
                       aStat.kind == .directory,
                       aStat.device == existingMeta.rootDevice {
                        try rescanDirectoryDirectInTransaction(
                            db: db,
                            dirID: anchorID,
                            dirPath: anchorPath,
                            dirStat: aStat,
                            rootPath: normRoot,
                            rootDevice: existingMeta.rootDevice,
                            policy: options.compactionPolicy,
                            reader: reader,
                            buffer: buffer,
                            seenHardLinks: &seenHardLinks,
                            recursiveNewSubdirs: true,
                            dirtyDirIDs: &dirtyDirIDs
                        )
                        dirtyDirIDs.insert(anchorID)
                        rescannedDirs += 1
                    }
                }
            }

            // 2. Targeted single-directory updates (plus recursive scan of any newly added subdirs)
            let sortedChanged = validChanged.sorted()
            for changedPath in sortedChanged {
                if isCancelled() { throw CancellationError() }
                // Skip if already covered by a full subtree rescan above
                if validSubtrees.contains(where: { path(changedPath, isInsideOrEqual: $0) }) {
                    continue
                }

                switch reader.lstatEntry(at: changedPath) {
                case .failure(let err) where err.code == ENOENT:
                    if let existingID = try db.nodeID(forPath: changedPath, rootPath: normRoot),
                       let row = try db.node(byID: existingID) {
                        if row.parent >= 0 { dirtyDirIDs.insert(row.parent) }
                        try db.deleteSubtree(rootNodeID: existingID)
                        try db.deleteUnreadablePaths(underPrefix: changedPath)
                    }
                    // Also refresh immediate parent if it still exists
                    let parentPath = NativeDiskScanTree.normalizePath((changedPath as NSString).deletingLastPathComponent)
                    if path(parentPath, isInsideOrEqual: normRoot),
                       let parentID = try db.nodeID(forPath: parentPath, rootPath: normRoot),
                       case .success(let pStat) = reader.lstatEntry(at: parentPath),
                       pStat.kind == .directory {
                        try rescanDirectoryDirectInTransaction(
                            db: db,
                            dirID: parentID,
                            dirPath: parentPath,
                            dirStat: pStat,
                            rootPath: normRoot,
                            rootDevice: existingMeta.rootDevice,
                            policy: options.compactionPolicy,
                            reader: reader,
                            buffer: buffer,
                            seenHardLinks: &seenHardLinks,
                            recursiveNewSubdirs: true,
                            dirtyDirIDs: &dirtyDirIDs
                        )
                        dirtyDirIDs.insert(parentID)
                        rescannedDirs += 1
                    }

                case .success(let stat) where stat.kind == .directory && stat.device == existingMeta.rootDevice:
                    if let dirID = try db.nodeID(forPath: changedPath, rootPath: normRoot) {
                        try rescanDirectoryDirectInTransaction(
                            db: db,
                            dirID: dirID,
                            dirPath: changedPath,
                            dirStat: stat,
                            rootPath: normRoot,
                            rootDevice: existingMeta.rootDevice,
                            policy: options.compactionPolicy,
                            reader: reader,
                            buffer: buffer,
                            seenHardLinks: &seenHardLinks,
                            recursiveNewSubdirs: true,
                            dirtyDirIDs: &dirtyDirIDs
                        )
                        dirtyDirIDs.insert(dirID)
                        rescannedDirs += 1
                    } else {
                        // Newly created directory whose ancestors aren't yet in DB:
                        // Refresh ONLY the nearest existing readable ancestor's direct entries (recursively scanning
                        // ONLY newly created subdirs, never re-walking existing unchanged siblings!).
                        let (anchorID, anchorPath) = try nearestExistingDirectory(for: changedPath, rootPath: normRoot, db: db)
                        if let anchorRow = try db.node(byID: anchorID),
                           anchorRow.scanStatus != .unavailable,
                           case .success(let aStat) = reader.lstatEntry(at: anchorPath),
                           aStat.kind == .directory,
                           aStat.device == existingMeta.rootDevice {
                            try rescanDirectoryDirectInTransaction(
                                db: db,
                                dirID: anchorID,
                                dirPath: anchorPath,
                                dirStat: aStat,
                                rootPath: normRoot,
                                rootDevice: existingMeta.rootDevice,
                                policy: options.compactionPolicy,
                                reader: reader,
                                buffer: buffer,
                                seenHardLinks: &seenHardLinks,
                                recursiveNewSubdirs: true,
                                dirtyDirIDs: &dirtyDirIDs
                            )
                            dirtyDirIDs.insert(anchorID)
                            rescannedDirs += 1
                        }
                    }

                default:
                    // File-level event or non-directory -> refresh its parent directory
                    let parentPath = NativeDiskScanTree.normalizePath((changedPath as NSString).deletingLastPathComponent)
                    if path(parentPath, isInsideOrEqual: normRoot),
                       let parentID = try db.nodeID(forPath: parentPath, rootPath: normRoot),
                       case .success(let pStat) = reader.lstatEntry(at: parentPath),
                       pStat.kind == .directory {
                        try rescanDirectoryDirectInTransaction(
                            db: db,
                            dirID: parentID,
                            dirPath: parentPath,
                            dirStat: pStat,
                            rootPath: normRoot,
                            rootDevice: existingMeta.rootDevice,
                            policy: options.compactionPolicy,
                            reader: reader,
                            buffer: buffer,
                            seenHardLinks: &seenHardLinks,
                            recursiveNewSubdirs: true,
                            dirtyDirIDs: &dirtyDirIDs
                        )
                        dirtyDirIDs.insert(parentID)
                        rescannedDirs += 1
                    }
                }
            }

            try db.rollupAncestors(of: dirtyDirIDs)
        }

        let duration = CFAbsoluteTimeGetCurrent() - startTime
        let finalRoot = try db.rootNode()
        let stats = try db.countStats()
        let now = Date()
        let updatedMeta = DiskIndexMetadata(
            rootPath: existingMeta.rootPath,
            volumeUUID: existingMeta.volumeUUID,
            rootDevice: existingMeta.rootDevice,
            fsEventsUUID: replay.volumeUUID ?? existingMeta.fsEventsUUID,
            fsEventsLastEventID: max(existingMeta.fsEventsLastEventID, replay.latestEventID),
            lastScanAt: now,
            lastAccessedAt: now,
            scanDuration: duration,
            totalFiles: finalRoot?.fileCount ?? existingMeta.totalFiles,
            totalDirectories: stats.storedDirs,
            totalAllocatedBytes: finalRoot?.allocatedBytes ?? existingMeta.totalAllocatedBytes,
            totalApparentBytes: finalRoot?.apparentBytes ?? existingMeta.totalApparentBytes,
            totalUnreadableCount: stats.unreadableRows,
            skippedCloudCount: existingMeta.skippedCloudCount,
            hardLinkDuplicatesSkipped: existingMeta.hardLinkDuplicatesSkipped,
            usedBulkAPI: existingMeta.usedBulkAPI,
            isWholeVolume: existingMeta.isWholeVolume,
            storedNodeCount: stats.storedNodes,
            aggregatedFileCount: stats.aggregatedFiles
        )
        try db.withTransaction { try db.saveMetadata(updatedMeta) }
        try db.checkpointAndCompactIfNeeded()

        let reused = max(0, updatedMeta.totalDirectories - rescannedDirs)
        let dbBytes = DiskIndexDatabase.totalDiskBytes(at: databaseURL)
        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normRoot,
                scannedFiles: updatedMeta.totalFiles,
                scannedDirectories: updatedMeta.totalDirectories,
                scannedAllocatedBytes: updatedMeta.totalAllocatedBytes,
                scannedApparentBytes: updatedMeta.totalApparentBytes,
                unreadableCount: updatedMeta.totalUnreadableCount,
                skippedCloudCount: updatedMeta.skippedCloudCount,
                currentDirectory: normRoot,
                elapsed: duration,
                isHeartbeat: false,
                reusedDirectories: reused,
                isIncremental: true,
                phaseLabel: nil
            )
        )

        return DiskIndexScanSummary(
            databaseURL: databaseURL,
            metadata: updatedMeta,
            strategy: .fsEvents,
            reusedDirectoryCount: reused,
            rescannedDirectoryCount: rescannedDirs,
            databaseSizeBytes: dbBytes
        )
    }

    private static func runMtimeWalkIncrementalUpdate(
        db: DiskIndexDatabase,
        databaseURL: URL,
        normRoot: String,
        rootEntry: RawDirEntry,
        existingMeta: DiskIndexMetadata,
        existingRoot: DiskIndexNodeRow,
        options: IndexedDiskScanOptions,
        reader: NativeDirectoryReading,
        fsEventsReader: FSEventsHistoryReading,
        startTime: CFAbsoluteTime,
        isCancelled: @escaping @Sendable () -> Bool,
        progressContinuation: AsyncStream<NativeDiskScanProgress>.Continuation
    ) throws -> DiskIndexScanSummary {
        let fseCursor = fsEventsReader.currentCursor(forPath: normRoot, device: rootEntry.device)
        let hintedSet = Set(options.hintedChangedDirectories.map { NativeDiskScanTree.normalizePath($0) })

        var dirtyDirIDs: Set<Int64> = []
        var reusedDirs: Int64 = 0
        var rescannedDirs: Int64 = 0
        var seenHardLinks: Set<FileIdentity> = []
        var lastEmit = startTime
        let progressIntervalSec = Double(options.progressIntervalMilliseconds) / 1000.0
        let buffer = BulkDirBuffer()

        // Iterative DFS stack: (dirID, dirPath, existingRow?, currentStat)
        var stack: [(Int64, String, DiskIndexNodeRow?, RawDirEntry)] = [
            (0, normRoot, existingRoot, rootEntry)
        ]

        // Process in batched SQLite transactions for high throughput & low overhead
        while !stack.isEmpty {
            if isCancelled() { throw CancellationError() }

            try db.withTransaction {
                var processedInTx = 0
                while processedInTx < 256, let (dirID, dirPath, existingRow, currentStat) = stack.popLast() {
                    if isCancelled() { throw CancellationError() }
                    processedInTx += 1

                    let isUnchanged: Bool = {
                        guard let existing = existingRow else { return false }
                        guard !hintedSet.contains(dirPath) else { return false }
                        return existing.device == currentStat.device
                            && existing.inode == currentStat.inode
                            && existing.mtimeSec == currentStat.mtimeSec
                            && existing.mtimeNsec == currentStat.mtimeNsec
                            && existing.scanStatus == .complete
                    }()

                    if isUnchanged {
                        // Reuse this directory's direct files & aggregates untouched!
                        // Still lstat direct child directories because a grandchild change doesn't update parent mtime.
                        reusedDirs += 1
                        let existingChildDirs = try db.directChildDirectories(of: dirID)
                        for childDir in existingChildDirs {
                            let childPath = dirPath == "/" ? "/\(childDir.name)" : "\(dirPath)/\(childDir.name)"
                            if WholeVolumeScanPolicy.shouldSkipDirectory(path: childPath, scanRoot: normRoot) {
                                continue
                            }
                            switch reader.lstatEntry(at: childPath) {
                            case .success(let childStat) where childStat.kind == .directory && childStat.device == existingMeta.rootDevice && !childStat.isDataless:
                                stack.append((childDir.id, childPath, childDir, childStat))
                            default:
                                // Child directory vanished, became symlink/non-dir, or changed device -> prune & mark parent dirty
                                try db.deleteSubtree(rootNodeID: childDir.id)
                                try db.deleteUnreadablePaths(underPrefix: childPath)
                                dirtyDirIDs.insert(dirID)
                            }
                        }
                    } else {
                        // Directory is new, modified, or previously incomplete -> read & reconcile
                        rescannedDirs += 1
                        dirtyDirIDs.insert(dirID)
                        let childDirsToVisit = try rescanDirectoryAndReturnChildrenInTransaction(
                            db: db,
                            dirID: dirID,
                            dirPath: dirPath,
                            dirStat: currentStat,
                            rootPath: normRoot,
                            rootDevice: existingMeta.rootDevice,
                            policy: options.compactionPolicy,
                            reader: reader,
                            buffer: buffer,
                            seenHardLinks: &seenHardLinks,
                            dirtyDirIDs: &dirtyDirIDs
                        )
                        for child in childDirsToVisit.reversed() {
                            stack.append(child)
                        }
                    }

                    let now = CFAbsoluteTimeGetCurrent()
                    if now - lastEmit >= progressIntervalSec {
                        lastEmit = now
                        progressContinuation.yield(
                            NativeDiskScanProgress(
                                rootPath: normRoot,
                                scannedFiles: existingMeta.totalFiles,
                                scannedDirectories: reusedDirs + rescannedDirs,
                                scannedAllocatedBytes: existingMeta.totalAllocatedBytes,
                                scannedApparentBytes: existingMeta.totalApparentBytes,
                                unreadableCount: existingMeta.totalUnreadableCount,
                                skippedCloudCount: existingMeta.skippedCloudCount,
                                currentDirectory: dirPath,
                                elapsed: now - startTime,
                                isHeartbeat: false,
                                reusedDirectories: reusedDirs,
                                isIncremental: true,
                                phaseLabel: "正在增量比对目录（已复用 \(reusedDirs) 个未变更目录）…"
                            )
                        )
                    }
                }
            }
        }

        if !dirtyDirIDs.isEmpty {
            try db.withTransaction {
                try db.rollupAncestors(of: dirtyDirIDs)
            }
        }

        let duration = CFAbsoluteTimeGetCurrent() - startTime
        let finalRoot = try db.rootNode()
        let stats = try db.countStats()
        let now = Date()

        let updatedMeta = DiskIndexMetadata(
            rootPath: existingMeta.rootPath,
            volumeUUID: existingMeta.volumeUUID,
            rootDevice: existingMeta.rootDevice,
            fsEventsUUID: fseCursor.uuid ?? existingMeta.fsEventsUUID,
            fsEventsLastEventID: max(existingMeta.fsEventsLastEventID, fseCursor.eventID),
            lastScanAt: now,
            lastAccessedAt: now,
            scanDuration: duration,
            totalFiles: finalRoot?.fileCount ?? existingMeta.totalFiles,
            totalDirectories: stats.storedDirs,
            totalAllocatedBytes: finalRoot?.allocatedBytes ?? existingMeta.totalAllocatedBytes,
            totalApparentBytes: finalRoot?.apparentBytes ?? existingMeta.totalApparentBytes,
            totalUnreadableCount: stats.unreadableRows,
            skippedCloudCount: existingMeta.skippedCloudCount,
            hardLinkDuplicatesSkipped: existingMeta.hardLinkDuplicatesSkipped,
            usedBulkAPI: existingMeta.usedBulkAPI,
            isWholeVolume: existingMeta.isWholeVolume,
            storedNodeCount: stats.storedNodes,
            aggregatedFileCount: stats.aggregatedFiles
        )
        try db.withTransaction { try db.saveMetadata(updatedMeta) }
        try db.checkpointAndCompactIfNeeded()

        let dbBytes = DiskIndexDatabase.totalDiskBytes(at: databaseURL)
        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normRoot,
                scannedFiles: updatedMeta.totalFiles,
                scannedDirectories: updatedMeta.totalDirectories,
                scannedAllocatedBytes: updatedMeta.totalAllocatedBytes,
                scannedApparentBytes: updatedMeta.totalApparentBytes,
                unreadableCount: updatedMeta.totalUnreadableCount,
                skippedCloudCount: updatedMeta.skippedCloudCount,
                currentDirectory: normRoot,
                elapsed: duration,
                isHeartbeat: false,
                reusedDirectories: reusedDirs,
                isIncremental: true,
                phaseLabel: nil
            )
        )

        return DiskIndexScanSummary(
            databaseURL: databaseURL,
            metadata: updatedMeta,
            strategy: .mtimeWalk,
            reusedDirectoryCount: reusedDirs,
            rescannedDirectoryCount: rescannedDirs,
            databaseSizeBytes: dbBytes
        )
    }

    // MARK: - Shared Directory Preparation, Compaction & Reconciliation Helpers

    private static func prepareDirectoryWrite(
        dirID: Int64,
        dirPath: String,
        dirStat: RawDirEntry,
        readResult: Result<RawDirListing, PosixErrnoError>,
        rootPath: String,
        rootDevice: UInt64,
        policy: DiskIndexCompactionPolicy,
        maxReportedUnreadable: Int,
        countersLock: OSAllocatedUnfairLock<ScanCounters>,
        hardLinkLock: OSAllocatedUnfairLock<Set<FileIdentity>>,
        startTime: CFAbsoluteTime,
        progressIntervalSec: Double,
        isWholeVolume: Bool
    ) -> (
        write: PreparedDirectoryWrite,
        subdirsToEnqueue: [(Int64, String, RawDirEntry)],
        progressToEmit: NativeDiskScanProgress?
    ) {
        let dirName = dirPath == "/" ? "/" : (dirPath as NSString).lastPathComponent

        switch readResult {
        case .failure(let err):
            let dirCat = DiskItemClassifier.classify(path: dirPath, name: dirName, isDir: true)
            let isMissing = (err.code == ENOENT)
            let flags = DiskIndexNodeFlags.encode(
                isDir: true,
                scanStatus: isMissing ? .complete : .unavailable,
                category: dirCat
            )
            let (unreadable, prog): ([UnreadableScanPath], NativeDiskScanProgress?) = countersLock.withLock { c in
                c.currentDirectory = dirPath
                var localErrs: [UnreadableScanPath] = []
                if !isMissing {
                    c.totalUnreadableCount += 1
                    if c.reportedUnreadableCount < maxReportedUnreadable {
                        c.reportedUnreadableCount += 1
                        localErrs.append(
                            UnreadableScanPath(
                                path: dirPath,
                                reason: MacOSBulkDirReader.localizedReason(for: err.code),
                                errnoCode: err.code,
                                isCloudPlaceholder: false
                            )
                        )
                    }
                }
                let p = maybeBuildProgress(&c, rootPath: rootPath, startTime: startTime, interval: progressIntervalSec, isWholeVolume: isWholeVolume)
                return (localErrs, p)
            }
            let write = PreparedDirectoryWrite(
                dirID: dirID,
                dirPath: dirPath,
                dirFlags: flags,
                dirDevice: dirStat.device,
                dirInode: dirStat.inode,
                dirMtimeSec: dirStat.mtimeSec,
                dirMtimeNsec: dirStat.mtimeNsec,
                storedFiles: [],
                aggregates: [],
                subdirs: [],
                unreadableEntries: unreadable
            )
            return (write, [], prog)

        case .success(let listing):
            var hintNames: Set<String> = []
            var rawFiles: [(entry: RawDirEntry, alloc: Int64, apparent: Int64, isHardLink: Bool, category: DiskItemCategory)] = []
            var childDirs: [(entry: RawDirEntry, path: String, isDataless: Bool)] = []
            var localUnreadable: [UnreadableScanPath] = []
            var localSkippedCloud = 0
            var localHardLinkDupes = 0
            var localUnreadableDelta = 0
            var ownPartial = false

            if !listing.entryErrors.isEmpty {
                ownPartial = true
                for itemErr in listing.entryErrors {
                    localUnreadableDelta += 1
                    let errPath: String
                    if let n = itemErr.name, !n.isEmpty {
                        errPath = dirPath == "/" ? "/\(n)" : "\(dirPath)/\(n)"
                    } else {
                        errPath = dirPath
                    }
                    localUnreadable.append(
                        UnreadableScanPath(
                            path: errPath,
                            reason: MacOSBulkDirReader.localizedReason(for: itemErr.errnoCode),
                            errnoCode: itemErr.errnoCode,
                            isCloudPlaceholder: false
                        )
                    )
                }
            }

            for entry in listing.entries {
                if entry.kind == .symlink { continue }
                if entry.device != rootDevice { continue }

                let lower = entry.name.lowercased()
                if DiskItemClassifier.significantDirectoryHintNames.contains(lower) {
                    hintNames.insert(lower)
                }

                let childPath = dirPath == "/" ? "/\(entry.name)" : "\(dirPath)/\(entry.name)"

                if entry.kind == .directory && WholeVolumeScanPolicy.shouldSkipDirectory(path: childPath, scanRoot: rootPath) {
                    continue
                }

                if entry.isDataless {
                    localSkippedCloud += 1
                    if entry.kind == .directory {
                        childDirs.append((entry, childPath, true))
                        localUnreadableDelta += 1
                        localUnreadable.append(
                            UnreadableScanPath(
                                path: childPath,
                                reason: "iCloud 云端占位目录（已跳过，不触发下载）",
                                errnoCode: 0,
                                isCloudPlaceholder: true
                            )
                        )
                    }
                    continue
                }

                switch entry.kind {
                case .file:
                    var alloc = entry.allocatedBytes
                    var appar = entry.apparentBytes
                    let isLink = entry.linkCount > 1
                    if isLink {
                        let identity = FileIdentity(device: entry.device, inode: entry.inode)
                        let inserted = hardLinkLock.withLock { $0.insert(identity).inserted }
                        if !inserted {
                            alloc = 0
                            appar = 0
                            localHardLinkDupes += 1
                        }
                    }
                    let cat = DiskItemClassifier.classify(path: childPath, name: entry.name, isDir: false)
                    rawFiles.append((entry, alloc, appar, isLink, cat))

                case .directory:
                    childDirs.append((entry, childPath, false))

                case .symlink, .other:
                    continue
                }
            }

            let (storedFiles, aggregates, directAlloc, directApparent) = compactDirectFiles(
                rawFiles,
                policy: policy
            )

            let dirCategory = DiskItemClassifier.classify(
                path: dirPath,
                name: dirName,
                isDir: true,
                directChildNames: hintNames
            )
            var dirFlags = DiskIndexNodeFlags.encode(
                isDir: true,
                scanStatus: ownPartial ? .partial : .complete,
                category: dirCategory
            )
            if ownPartial {
                dirFlags |= DiskIndexDatabase.ownPartialFlagBit
            }

            // Atomically reserve sequential IDs for BOTH child dirs AND stored files (guarantees zero ID collisions!)
            let fileCountDelta = Int64(rawFiles.count)
            let skippedCloudDelta = localSkippedCloud
            let hardLinkDupesDelta = localHardLinkDupes
            let unreadableDelta = localUnreadableDelta
            let immutableUnreadable = localUnreadable
            let immutableChildDirs = childDirs
            let unnumberedStoredFiles = storedFiles

            let (numberedStoredFiles, stubs, enqueueList, cappedUnreadable, prog): (
                [PreparedFileRow],
                [PreparedSubdirStub],
                [(Int64, String, RawDirEntry)],
                [UnreadableScanPath],
                NativeDiskScanProgress?
            ) = countersLock.withLock { c in
                var localFiles: [PreparedFileRow] = []
                localFiles.reserveCapacity(unnumberedStoredFiles.count)
                var localStubs: [PreparedSubdirStub] = []
                localStubs.reserveCapacity(immutableChildDirs.count)
                var localEnqueue: [(Int64, String, RawDirEntry)] = []
                localEnqueue.reserveCapacity(immutableChildDirs.count)
                var localCapped: [UnreadableScanPath] = []

                c.currentDirectory = dirPath
                if listing.usedBulkAPI { c.usedBulkAPI = true }
                c.scannedFiles += fileCountDelta
                c.scannedAllocatedBytes += directAlloc
                c.scannedApparentBytes += directApparent
                c.skippedCloudCount += skippedCloudDelta
                c.hardLinkDuplicatesSkipped += hardLinkDupesDelta
                c.totalUnreadableCount += unreadableDelta

                for u in immutableUnreadable {
                    if c.reportedUnreadableCount < maxReportedUnreadable {
                        c.reportedUnreadableCount += 1
                        localCapped.append(u)
                    }
                }

                for f in unnumberedStoredFiles {
                    let fileID = c.nextNodeID
                    c.nextNodeID += 1
                    localFiles.append(
                        PreparedFileRow(
                            id: fileID,
                            name: f.name,
                            flags: f.flags,
                            device: f.device,
                            inode: f.inode,
                            allocated: f.allocated,
                            apparent: f.apparent
                        )
                    )
                }

                for (entry, cPath, isDataless) in immutableChildDirs {
                    let childID = c.nextNodeID
                    c.nextNodeID += 1
                    localStubs.append(PreparedSubdirStub(
                        id: childID,
                        name: entry.name,
                        path: cPath,
                        entry: entry,
                        isDataless: isDataless
                    ))
                    if !isDataless {
                        c.scannedDirectories += 1
                        localEnqueue.append((childID, cPath, entry))
                    }
                }

                let p = maybeBuildProgress(&c, rootPath: rootPath, startTime: startTime, interval: progressIntervalSec, isWholeVolume: isWholeVolume)
                return (localFiles, localStubs, localEnqueue, localCapped, p)
            }

            let write = PreparedDirectoryWrite(
                dirID: dirID,
                dirPath: dirPath,
                dirFlags: dirFlags,
                dirDevice: dirStat.device,
                dirInode: dirStat.inode,
                dirMtimeSec: dirStat.mtimeSec,
                dirMtimeNsec: dirStat.mtimeNsec,
                storedFiles: numberedStoredFiles,
                aggregates: aggregates,
                subdirs: stubs,
                unreadableEntries: cappedUnreadable
            )
            return (write, enqueueList, prog)
        }
    }

    private static func maybeBuildProgress(
        _ c: inout ScanCounters,
        rootPath: String,
        startTime: CFAbsoluteTime,
        interval: Double,
        isWholeVolume: Bool
    ) -> NativeDiskScanProgress? {
        let now = CFAbsoluteTimeGetCurrent()
        guard now - c.lastProgressEmitTime >= interval else { return nil }
        c.lastProgressEmitTime = now
        return NativeDiskScanProgress(
            rootPath: rootPath,
            scannedFiles: c.scannedFiles,
            scannedDirectories: c.scannedDirectories,
            scannedAllocatedBytes: c.scannedAllocatedBytes,
            scannedApparentBytes: c.scannedApparentBytes,
            unreadableCount: c.totalUnreadableCount,
            skippedCloudCount: c.skippedCloudCount,
            currentDirectory: c.currentDirectory,
            elapsed: now - startTime,
            isHeartbeat: false,
            reusedDirectories: 0,
            isIncremental: false,
            phaseLabel: isWholeVolume ? "正在索引整个启动卷…" : "正在建立磁盘索引…"
        )
    }

    /// Compacts direct regular files of a directory according to `DiskIndexCompactionPolicy`:
    /// keeps all files >= `minFileBytes` plus top-N smaller files; aggregates the rest per category.
    private static func compactDirectFiles(
        _ files: [(entry: RawDirEntry, alloc: Int64, apparent: Int64, isHardLink: Bool, category: DiskItemCategory)],
        policy: DiskIndexCompactionPolicy
    ) -> (stored: [PreparedFileRow], aggregates: [DiskIndexAggregateBucket], totalAlloc: Int64, totalApparent: Int64) {
        var totalAlloc: Int64 = 0
        var totalApparent: Int64 = 0

        var keepIndices: Set<Int> = []
        var smallIndices: [Int] = []
        smallIndices.reserveCapacity(files.count)

        for (idx, item) in files.enumerated() {
            totalAlloc += item.alloc
            totalApparent += item.apparent
            if item.alloc >= policy.minFileBytes || item.apparent >= policy.minFileBytes {
                keepIndices.insert(idx)
            } else {
                smallIndices.append(idx)
            }
        }

        if smallIndices.count <= policy.topFilesPerDirectory {
            for idx in smallIndices {
                keepIndices.insert(idx)
            }
        } else {
            if policy.topFilesPerDirectory > 0 {
                let byAlloc = smallIndices.sorted { lhs, rhs in
                    let l = files[lhs]
                    let r = files[rhs]
                    if l.alloc != r.alloc { return l.alloc > r.alloc }
                    if l.apparent != r.apparent { return l.apparent > r.apparent }
                    return l.entry.name < r.entry.name
                }
                for idx in byAlloc.prefix(policy.topFilesPerDirectory) {
                    keepIndices.insert(idx)
                }
            }
            if policy.topApparentFilesPerDirectory > 0 {
                let remainingSparse = smallIndices.filter { !keepIndices.contains($0) && files[$0].apparent > files[$0].alloc }
                if !remainingSparse.isEmpty {
                    let byApparent = remainingSparse.sorted { lhs, rhs in
                        let l = files[lhs]
                        let r = files[rhs]
                        if l.apparent != r.apparent { return l.apparent > r.apparent }
                        return l.entry.name < r.entry.name
                    }
                    for idx in byApparent.prefix(policy.topApparentFilesPerDirectory) {
                        keepIndices.insert(idx)
                    }
                }
            }
        }

        var stored: [PreparedFileRow] = []
        stored.reserveCapacity(keepIndices.count)
        var aggByCategory: [DiskItemCategory: (count: Int64, alloc: Int64, apparent: Int64)] = [:]

        for (idx, item) in files.enumerated() {
            if keepIndices.contains(idx) {
                let flags = DiskIndexNodeFlags.encode(
                    isDir: false,
                    scanStatus: .complete,
                    category: item.category,
                    isHardLink: item.isHardLink
                )
                stored.append(
                    PreparedFileRow(
                        id: nil,
                        name: item.entry.name,
                        flags: flags,
                        device: item.isHardLink ? item.entry.device : 0,
                        inode: item.isHardLink ? item.entry.inode : 0,
                        allocated: item.alloc,
                        apparent: item.apparent
                    )
                )
            } else {
                var bucket = aggByCategory[item.category] ?? (0, 0, 0)
                bucket.count += 1
                bucket.alloc += item.alloc
                bucket.apparent += item.apparent
                aggByCategory[item.category] = bucket
            }
        }

        let aggregates = aggByCategory.map { cat, val in
            DiskIndexAggregateBucket(
                category: cat,
                fileCount: val.count,
                allocatedBytes: val.alloc,
                apparentBytes: val.apparent
            )
        }
        return (stored, aggregates, totalAlloc, totalApparent)
    }

    // MARK: - Single-Transaction Targeted Rescan Helpers (Incremental + Post-Removal/Undo)

    private static func nearestExistingDirectory(
        for rawPath: String,
        rootPath: String,
        db: DiskIndexDatabase
    ) throws -> (Int64, String) {
        var cursor = NativeDiskScanTree.normalizePath(rawPath)
        while path(cursor, isInsideOrEqual: rootPath) {
            if let id = try db.nodeID(forPath: cursor, rootPath: rootPath),
               let row = try db.node(byID: id),
               row.isDir {
                return (id, cursor)
            }
            if cursor == rootPath || cursor == "/" { break }
            cursor = NativeDiskScanTree.normalizePath((cursor as NSString).deletingLastPathComponent)
        }
        return (0, rootPath)
    }

    private static func rescanSubtreeRecursivelyInTransaction(
        db: DiskIndexDatabase,
        dirID: Int64,
        dirPath: String,
        rootPath: String,
        rootDevice: UInt64,
        policy: DiskIndexCompactionPolicy,
        reader: NativeDirectoryReading,
        buffer: BulkDirBuffer,
        seenHardLinks: inout Set<FileIdentity>,
        dirtyDirIDs: inout Set<Int64>,
        isCancelled: () -> Bool
    ) throws -> Int64 {
        guard case .success(let rootStat) = reader.lstatEntry(at: dirPath),
              rootStat.kind == .directory,
              rootStat.device == rootDevice
        else {
            if dirID != 0 {
                if let row = try db.node(byID: dirID), row.parent >= 0 {
                    dirtyDirIDs.insert(row.parent)
                }
                try db.deleteSubtree(rootNodeID: dirID)
            }
            return 0
        }

        var stack: [(Int64, String, RawDirEntry)] = [(dirID, dirPath, rootStat)]
        var visited: Int64 = 0

        while let (curID, curPath, curStat) = stack.popLast() {
            if isCancelled() { throw CancellationError() }
            visited += 1
            dirtyDirIDs.insert(curID)
            let children = try rescanDirectoryAndReturnChildrenInTransaction(
                db: db,
                dirID: curID,
                dirPath: curPath,
                dirStat: curStat,
                rootPath: rootPath,
                rootDevice: rootDevice,
                policy: policy,
                reader: reader,
                buffer: buffer,
                seenHardLinks: &seenHardLinks,
                dirtyDirIDs: &dirtyDirIDs
            )
            for (cID, cPath, _, cStat) in children.reversed() {
                stack.append((cID, cPath, cStat))
            }
        }
        return visited
    }

    private static func rescanDirectoryDirectInTransaction(
        db: DiskIndexDatabase,
        dirID: Int64,
        dirPath: String,
        dirStat: RawDirEntry,
        rootPath: String,
        rootDevice: UInt64,
        policy: DiskIndexCompactionPolicy,
        reader: NativeDirectoryReading,
        buffer: BulkDirBuffer,
        seenHardLinks: inout Set<FileIdentity>,
        recursiveNewSubdirs: Bool,
        dirtyDirIDs: inout Set<Int64>
    ) throws {
        let children = try rescanDirectoryAndReturnChildrenInTransaction(
            db: db,
            dirID: dirID,
            dirPath: dirPath,
            dirStat: dirStat,
            rootPath: rootPath,
            rootDevice: rootDevice,
            policy: policy,
            reader: reader,
            buffer: buffer,
            seenHardLinks: &seenHardLinks,
            dirtyDirIDs: &dirtyDirIDs
        )
        if recursiveNewSubdirs {
            for (cID, cPath, existingRow, cStat) in children where existingRow == nil {
                _ = try rescanSubtreeRecursivelyInTransaction(
                    db: db,
                    dirID: cID,
                    dirPath: cPath,
                    rootPath: rootPath,
                    rootDevice: rootDevice,
                    policy: policy,
                    reader: reader,
                    buffer: buffer,
                    seenHardLinks: &seenHardLinks,
                    dirtyDirIDs: &dirtyDirIDs,
                    isCancelled: { false }
                )
                // Suppress unused warning on cStat
                _ = cStat
            }
        }
    }

    private static func rescanDirectoryAndReturnChildrenInTransaction(
        db: DiskIndexDatabase,
        dirID: Int64,
        dirPath: String,
        dirStat: RawDirEntry,
        rootPath: String,
        rootDevice: UInt64,
        policy: DiskIndexCompactionPolicy,
        reader: NativeDirectoryReading,
        buffer: BulkDirBuffer,
        seenHardLinks: inout Set<FileIdentity>,
        dirtyDirIDs: inout Set<Int64>
    ) throws -> [(Int64, String, DiskIndexNodeRow?, RawDirEntry)] {
        let dirName = dirPath == "/" ? "/" : (dirPath as NSString).lastPathComponent
        let existingChildDirs = try db.directChildDirectories(of: dirID)
        var existingByName: [String: DiskIndexNodeRow] = [:]
        existingByName.reserveCapacity(existingChildDirs.count)
        for row in existingChildDirs {
            existingByName[row.name] = row
        }

        let readResult = reader.readDirectory(at: dirPath, useBulkAPI: true, buffer: buffer, shouldCancel: { false })
        switch readResult {
        case .failure(let err):
            let dirCat = DiskItemClassifier.classify(path: dirPath, name: dirName, isDir: true)
            let isMissing = (err.code == ENOENT)
            let flags = DiskIndexNodeFlags.encode(
                isDir: true,
                scanStatus: isMissing ? .complete : .unavailable,
                category: dirCat
            )
            try db.updateDirectoryMetadata(
                id: dirID,
                flags: flags,
                device: dirStat.device,
                inode: dirStat.inode,
                mtimeSec: dirStat.mtimeSec,
                mtimeNsec: dirStat.mtimeNsec
            )
            try db.replaceDirectFilesAndAggregates(forDirID: dirID, files: [], aggregates: [])
            for oldChild in existingChildDirs {
                try db.deleteSubtree(rootNodeID: oldChild.id)
            }
            try db.deleteUnreadablePaths(underPrefix: dirPath)
            if !isMissing {
                try db.insertUnreadablePaths([
                    UnreadableScanPath(
                        path: dirPath,
                        reason: MacOSBulkDirReader.localizedReason(for: err.code),
                        errnoCode: err.code,
                        isCloudPlaceholder: false
                    )
                ])
            }
            return []

        case .success(let listing):
            var hintNames: Set<String> = []
            var rawFiles: [(entry: RawDirEntry, alloc: Int64, apparent: Int64, isHardLink: Bool, category: DiskItemCategory)] = []
            var seenDirNames: Set<String> = []
            var childDirsToReturn: [(Int64, String, DiskIndexNodeRow?, RawDirEntry)] = []
            var newUnreadable: [UnreadableScanPath] = []
            let ownPartial = !listing.entryErrors.isEmpty

            for itemErr in listing.entryErrors {
                let errPath: String
                if let n = itemErr.name, !n.isEmpty {
                    errPath = dirPath == "/" ? "/\(n)" : "\(dirPath)/\(n)"
                } else {
                    errPath = dirPath
                }
                newUnreadable.append(
                    UnreadableScanPath(
                        path: errPath,
                        reason: MacOSBulkDirReader.localizedReason(for: itemErr.errnoCode),
                        errnoCode: itemErr.errnoCode,
                        isCloudPlaceholder: false
                    )
                )
            }

            for entry in listing.entries {
                if entry.kind == .symlink { continue }
                if entry.device != rootDevice { continue }

                let lower = entry.name.lowercased()
                if DiskItemClassifier.significantDirectoryHintNames.contains(lower) {
                    hintNames.insert(lower)
                }

                let childPath = dirPath == "/" ? "/\(entry.name)" : "\(dirPath)/\(entry.name)"
                if entry.kind == .directory && WholeVolumeScanPolicy.shouldSkipDirectory(path: childPath, scanRoot: rootPath) {
                    continue
                }

                if entry.isDataless {
                    if entry.kind == .directory {
                        seenDirNames.insert(entry.name)
                        let subCat = DiskItemClassifier.classify(path: childPath, name: entry.name, isDir: true)
                        let subFlags = DiskIndexNodeFlags.encode(isDir: true, scanStatus: .unavailable, category: subCat)
                        if let existing = existingByName[entry.name] {
                            try db.updateDirectoryMetadata(
                                id: existing.id,
                                flags: subFlags,
                                device: entry.device,
                                inode: entry.inode,
                                mtimeSec: entry.mtimeSec,
                                mtimeNsec: entry.mtimeNsec
                            )
                        } else {
                            _ = try db.insertNode(
                                explicitID: nil,
                                parent: dirID,
                                name: entry.name,
                                flags: subFlags,
                                device: entry.device,
                                inode: entry.inode,
                                mtimeSec: entry.mtimeSec,
                                mtimeNsec: entry.mtimeNsec,
                                allocatedBytes: 0,
                                apparentBytes: 0,
                                fileCount: 0
                            )
                        }
                        newUnreadable.append(
                            UnreadableScanPath(
                                path: childPath,
                                reason: "iCloud 云端占位目录（已跳过，不触发下载）",
                                errnoCode: 0,
                                isCloudPlaceholder: true
                            )
                        )
                    }
                    continue
                }

                switch entry.kind {
                case .file:
                    var alloc = entry.allocatedBytes
                    var appar = entry.apparentBytes
                    let isLink = entry.linkCount > 1
                    if isLink {
                        let identity = FileIdentity(device: entry.device, inode: entry.inode)
                        if !seenHardLinks.insert(identity).inserted {
                            alloc = 0
                            appar = 0
                        }
                    }
                    let cat = DiskItemClassifier.classify(path: childPath, name: entry.name, isDir: false)
                    rawFiles.append((entry, alloc, appar, isLink, cat))

                case .directory:
                    seenDirNames.insert(entry.name)
                    if let existing = existingByName[entry.name] {
                        childDirsToReturn.append((existing.id, childPath, existing, entry))
                    } else {
                        let subCat = DiskItemClassifier.classify(path: childPath, name: entry.name, isDir: true)
                        let subFlags = DiskIndexNodeFlags.encode(isDir: true, scanStatus: .complete, category: subCat)
                        let newID = try db.insertNode(
                            explicitID: nil,
                            parent: dirID,
                            name: entry.name,
                            flags: subFlags,
                            device: entry.device,
                            inode: entry.inode,
                            mtimeSec: entry.mtimeSec,
                            mtimeNsec: entry.mtimeNsec,
                            allocatedBytes: 0,
                            apparentBytes: 0,
                            fileCount: 0
                        )
                        dirtyDirIDs.insert(newID)
                        childDirsToReturn.append((newID, childPath, nil, entry))
                    }

                case .symlink, .other:
                    continue
                }
            }

            // Delete child directories that no longer exist on disk
            for (oldName, oldRow) in existingByName where !seenDirNames.contains(oldName) {
                let removedPath = dirPath == "/" ? "/\(oldName)" : "\(dirPath)/\(oldName)"
                try db.deleteSubtree(rootNodeID: oldRow.id)
                try db.deleteUnreadablePaths(underPrefix: removedPath)
            }

            let (storedFiles, aggregates, _, _) = compactDirectFiles(rawFiles, policy: policy)
            try db.replaceDirectFilesAndAggregates(
                forDirID: dirID,
                files: storedFiles.map { (nil, $0.name, $0.flags, $0.device, $0.inode, $0.allocated, $0.apparent) },
                aggregates: aggregates
            )

            let dirCategory = DiskItemClassifier.classify(
                path: dirPath,
                name: dirName,
                isDir: true,
                directChildNames: hintNames
            )
            var dirFlags = DiskIndexNodeFlags.encode(
                isDir: true,
                scanStatus: ownPartial ? .partial : .complete,
                category: dirCategory
            )
            if ownPartial {
                dirFlags |= DiskIndexDatabase.ownPartialFlagBit
            }
            try db.updateDirectoryMetadata(
                id: dirID,
                flags: dirFlags,
                device: dirStat.device,
                inode: dirStat.inode,
                mtimeSec: dirStat.mtimeSec,
                mtimeNsec: dirStat.mtimeNsec
            )

            if !newUnreadable.isEmpty {
                try db.insertUnreadablePaths(newUnreadable)
            }

            return childDirsToReturn
        }
    }

    private static func refreshAndSaveMetadata(
        db: DiskIndexDatabase,
        previous: DiskIndexMetadata,
        fsEventsReader: FSEventsHistoryReading,
        scanDuration: TimeInterval,
        usedBulkAPI: Bool,
        skippedCloudDelta: Int,
        hardLinkDupesDelta: Int
    ) throws -> DiskIndexMetadata {
        let finalRoot = try db.rootNode()
        let stats = try db.countStats()
        let cursor = fsEventsReader.currentCursor(forPath: previous.rootPath, device: previous.rootDevice)
        let now = Date()
        let updated = DiskIndexMetadata(
            rootPath: previous.rootPath,
            volumeUUID: previous.volumeUUID,
            rootDevice: previous.rootDevice,
            fsEventsUUID: cursor.uuid ?? previous.fsEventsUUID,
            fsEventsLastEventID: max(previous.fsEventsLastEventID, cursor.eventID),
            lastScanAt: now,
            lastAccessedAt: now,
            scanDuration: scanDuration,
            totalFiles: finalRoot?.fileCount ?? previous.totalFiles,
            totalDirectories: stats.storedDirs,
            totalAllocatedBytes: finalRoot?.allocatedBytes ?? previous.totalAllocatedBytes,
            totalApparentBytes: finalRoot?.apparentBytes ?? previous.totalApparentBytes,
            totalUnreadableCount: stats.unreadableRows,
            skippedCloudCount: previous.skippedCloudCount + skippedCloudDelta,
            hardLinkDuplicatesSkipped: previous.hardLinkDuplicatesSkipped + hardLinkDupesDelta,
            usedBulkAPI: usedBulkAPI,
            isWholeVolume: previous.isWholeVolume,
            storedNodeCount: stats.storedNodes,
            aggregatedFileCount: stats.aggregatedFiles
        )
        try db.withTransaction {
            try db.saveMetadata(updated)
        }
        return updated
    }

    private static func path(_ candidate: String, isInsideOrEqual root: String) -> Bool {
        if candidate == root { return true }
        if root == "/" { return candidate.hasPrefix("/") }
        return candidate.hasPrefix(root + "/")
    }
}
