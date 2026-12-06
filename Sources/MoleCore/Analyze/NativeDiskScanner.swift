import Darwin
import Foundation
import os

// MARK: - Errors & Protocols

public enum NativeDiskScanError: Error, LocalizedError, Sendable, Equatable {
    case pathDoesNotExist(String)
    case notADirectory(String)
    case symlinkRootNotAllowed(String)
    case accessDenied(String, errnoCode: Int32)
    case cancelled

    public var errorDescription: String? {
        switch self {
        case .pathDoesNotExist(let path):
            return "扫描路径不存在：\(path)"
        case .notADirectory(let path):
            return "目标路径不是目录：\(path)"
        case .symlinkRootNotAllowed(let path):
            return "不支持直接扫描符号链接根目录：\(path)"
        case .accessDenied(let path, let code):
            return "无法访问目录 \(path)：\(MacOSBulkDirReader.localizedReason(for: code))"
        case .cancelled:
            return "扫描已取消"
        }
    }
}

/// Injectable low-level directory reader protocol (allows deterministic unit tests
/// for `SF_DATALESS` cloud placeholders and cross-device boundaries).
public protocol NativeDirectoryReading: Sendable {
    func lstatEntry(at path: String) -> Result<RawDirEntry, PosixErrnoError>
    func readDirectory(
        at path: String,
        useBulkAPI: Bool,
        buffer: BulkDirBuffer?,
        shouldCancel: () -> Bool
    ) -> Result<RawDirListing, PosixErrnoError>
}

public struct LiveMacOSDirectoryReader: NativeDirectoryReading {
    public init() {}

    public func lstatEntry(at path: String) -> Result<RawDirEntry, PosixErrnoError> {
        MacOSBulkDirReader.lstatEntry(at: path)
    }

    public func readDirectory(
        at path: String,
        useBulkAPI: Bool,
        buffer: BulkDirBuffer?,
        shouldCancel: () -> Bool
    ) -> Result<RawDirListing, PosixErrnoError> {
        MacOSBulkDirReader.readDirectory(
            at: path,
            useBulkAPI: useBulkAPI,
            buffer: buffer,
            shouldCancel: shouldCancel
        )
    }
}

public final class NativeDiskScanHandle: @unchecked Sendable {
    public let progressStream: AsyncStream<NativeDiskScanProgress>
    public let resultTask: Task<NativeDiskScanTree, Error>
    private let onCancel: @Sendable () -> Void

    public init(
        progressStream: AsyncStream<NativeDiskScanProgress>,
        resultTask: Task<NativeDiskScanTree, Error>,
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

public protocol NativeDiskScanning: Sendable {
    func startScan(rootPath: String, options: NativeDiskScanOptions) -> NativeDiskScanHandle
}

public extension NativeDiskScanning {
    func startScan(rootPath: String) -> NativeDiskScanHandle {
        startScan(rootPath: rootPath, options: NativeDiskScanOptions())
    }
}

// MARK: - Compact In-Memory Scan Tree

/// Compact, arena-backed directory tree built by `LiveNativeDiskScanner`.
/// Stores allocated bytes, apparent bytes, and file count simultaneously so switching
/// `DiskMeasureMode` or drilling down into subdirectories is instantaneous (0 re-scans).
public struct NativeDiskScanTree: Sendable {
    public struct Node: Sendable, Equatable {
        public let parent: Int32
        public let name: String
        public let isDir: Bool
        public var allocatedBytes: Int64
        public var apparentBytes: Int64
        public var fileCount: Int64
        public var scanStatus: ScanStatus
        public var firstChild: Int32
        public var nextSibling: Int32

        public init(
            parent: Int32,
            name: String,
            isDir: Bool,
            allocatedBytes: Int64 = 0,
            apparentBytes: Int64 = 0,
            fileCount: Int64 = 0,
            scanStatus: ScanStatus = .complete,
            firstChild: Int32 = -1,
            nextSibling: Int32 = -1
        ) {
            self.parent = parent
            self.name = name
            self.isDir = isDir
            self.allocatedBytes = allocatedBytes
            self.apparentBytes = apparentBytes
            self.fileCount = fileCount
            self.scanStatus = scanStatus
            self.firstChild = firstChild
            self.nextSibling = nextSibling
        }

        public func metricValue(for mode: DiskMeasureMode) -> Int64 {
            switch mode {
            case .allocated: return allocatedBytes
            case .apparent: return apparentBytes
            case .fileCount: return fileCount
            }
        }
    }

    public let rootPath: String
    public let rootDevice: UInt64
    public let nodes: [Node]
    public let unreadablePaths: [UnreadableScanPath]
    public let totalUnreadableCount: Int
    public let skippedCloudCount: Int
    public let hardLinkDuplicatesSkipped: Int
    public let totalFiles: Int64
    public let totalDirectories: Int64
    public let totalAllocatedBytes: Int64
    public let totalApparentBytes: Int64
    public let scanDuration: TimeInterval
    public let usedBulkAPI: Bool

    public var rootNode: Node? {
        nodes.first
    }

    public var rootScanStatus: ScanStatus {
        nodes.first?.scanStatus ?? .unavailable
    }

    public var isIncomplete: Bool {
        rootScanStatus != .complete || totalUnreadableCount > 0 || !unreadablePaths.isEmpty
    }

    public init(
        rootPath: String,
        rootDevice: UInt64,
        nodes: [Node],
        unreadablePaths: [UnreadableScanPath],
        totalUnreadableCount: Int,
        skippedCloudCount: Int,
        hardLinkDuplicatesSkipped: Int,
        totalFiles: Int64,
        totalDirectories: Int64,
        totalAllocatedBytes: Int64,
        totalApparentBytes: Int64,
        scanDuration: TimeInterval,
        usedBulkAPI: Bool
    ) {
        self.rootPath = Self.normalizePath(rootPath)
        self.rootDevice = rootDevice
        self.nodes = nodes
        self.unreadablePaths = unreadablePaths
        self.totalUnreadableCount = max(totalUnreadableCount, unreadablePaths.count)
        self.skippedCloudCount = skippedCloudCount
        self.hardLinkDuplicatesSkipped = hardLinkDuplicatesSkipped
        self.totalFiles = totalFiles
        self.totalDirectories = totalDirectories
        self.totalAllocatedBytes = totalAllocatedBytes
        self.totalApparentBytes = totalApparentBytes
        self.scanDuration = scanDuration
        self.usedBulkAPI = usedBulkAPI
    }

    public func childIndices(of parentIndex: Int32) -> [Int32] {
        guard parentIndex >= 0, Int(parentIndex) < nodes.count else { return [] }
        var result: [Int32] = []
        var cursor = nodes[Int(parentIndex)].firstChild
        while cursor >= 0, Int(cursor) < nodes.count {
            result.append(cursor)
            cursor = nodes[Int(cursor)].nextSibling
        }
        return result
    }

    public static func normalizePath(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "/" }
        var p = (trimmed as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") {
            p.removeLast()
        }
        return p.isEmpty ? "/" : p
    }

    public func contains(path rawPath: String) -> Bool {
        let norm = Self.normalizePath(rawPath)
        if norm == rootPath { return true }
        if rootPath == "/" { return norm.hasPrefix("/") }
        return norm.hasPrefix(rootPath + "/")
    }

    public func nodeIndex(for rawPath: String) -> Int32? {
        guard !nodes.isEmpty else { return nil }
        let norm = Self.normalizePath(rawPath)
        if norm == rootPath { return 0 }

        let relative: Substring
        if rootPath == "/" {
            guard norm.hasPrefix("/") else { return nil }
            relative = norm.dropFirst()
        } else {
            guard norm.hasPrefix(rootPath + "/") else { return nil }
            relative = norm.dropFirst(rootPath.count + 1)
        }

        var current: Int32 = 0
        for part in relative.split(separator: "/") {
            let name = String(part)
            var found: Int32?
            var cursor = nodes[Int(current)].firstChild
            while cursor >= 0, Int(cursor) < nodes.count {
                if nodes[Int(cursor)].name == name {
                    found = cursor
                    break
                }
                cursor = nodes[Int(cursor)].nextSibling
            }
            guard let match = found else { return nil }
            current = match
        }
        return current
    }

    public func path(for nodeIndex: Int32) -> String {
        guard nodeIndex >= 0, Int(nodeIndex) < nodes.count else { return rootPath }
        if nodeIndex == 0 { return rootPath }
        var parts: [String] = []
        var cursor = nodeIndex
        while cursor > 0 {
            let node = nodes[Int(cursor)]
            parts.append(node.name)
            cursor = node.parent
        }
        parts.reverse()
        var result = rootPath
        for part in parts {
            if result == "/" {
                result += part
            } else {
                result += "/\(part)"
            }
        }
        return result
    }

    public func unreadablePaths(under rawPath: String) -> [UnreadableScanPath] {
        let norm = Self.normalizePath(rawPath)
        if norm == rootPath {
            return unreadablePaths
        }
        let prefix = norm == "/" ? "/" : norm + "/"
        return unreadablePaths.filter { $0.path == norm || $0.path.hasPrefix(prefix) }
    }

    /// Collects significant marker direct-child names (such as `.git`, `HEAD`, `objects`, `refs`,
    /// or project manifests) in O(children) directly from the in-memory scan tree (zero filesystem I/O).
    public func directoryHintNames(of parentIndex: Int32) -> Set<String> {
        guard parentIndex >= 0, Int(parentIndex) < nodes.count else { return [] }
        guard nodes[Int(parentIndex)].isDir else { return [] }
        var hints: Set<String> = []
        var cursor = nodes[Int(parentIndex)].firstChild
        while cursor >= 0, Int(cursor) < nodes.count {
            let lower = nodes[Int(cursor)].name.lowercased()
            if DiskItemClassifier.significantDirectoryHintNames.contains(lower) {
                hints.insert(lower)
            }
            cursor = nodes[Int(cursor)].nextSibling
        }
        return hints
    }

    private func makeEntry(for nodeIndex: Int32, path childPath: String) -> AnalyzeEntry {
        let node = nodes[Int(nodeIndex)]
        let hints = node.isDir ? directoryHintNames(of: nodeIndex) : []
        let category = DiskItemClassifier.classify(
            path: childPath,
            name: node.name,
            isDir: node.isDir,
            directChildNames: hints,
            isAggregate: false
        )
        return AnalyzeEntry(
            scanStatus: node.scanStatus,
            name: node.name,
            path: childPath,
            size: node.allocatedBytes,
            isDir: node.isDir,
            insight: false,
            cleanable: false,
            isAggregate: false,
            apparentSize: node.apparentBytes,
            fileCount: node.fileCount,
            category: category
        )
    }

    /// Returns all direct children of `rawPath` sorted by `mode`, without truncation,
    /// so directory-wide list filtering and 80-item pagination can reach every single item.
    public func allDirectEntries(
        at rawPath: String,
        mode: DiskMeasureMode
    ) -> [AnalyzeEntry]? {
        let norm = Self.normalizePath(rawPath)
        guard let dirIndex = nodeIndex(for: norm) else { return nil }
        let dirNode = nodes[Int(dirIndex)]
        guard dirNode.isDir else { return nil }

        let sortedIndices = sortedChildIndices(of: dirIndex, mode: mode)
        var entries: [AnalyzeEntry] = []
        entries.reserveCapacity(sortedIndices.count)

        for idx in sortedIndices {
            let node = nodes[Int(idx)]
            let childPath = norm == "/" ? "/\(node.name)" : "\(norm)/\(node.name)"
            entries.append(makeEntry(for: idx, path: childPath))
        }
        return entries
    }

    private func sortedChildIndices(of dirIndex: Int32, mode: DiskMeasureMode) -> [Int32] {
        childIndices(of: dirIndex).sorted { lhsIdx, rhsIdx in
            let l = nodes[Int(lhsIdx)]
            let r = nodes[Int(rhsIdx)]
            let lm = l.metricValue(for: mode)
            let rm = r.metricValue(for: mode)
            if lm != rm { return lm > rm }
            if l.allocatedBytes != r.allocatedBytes { return l.allocatedBytes > r.allocatedBytes }
            // Keep unavailable dirs visible ahead of 0-byte complete items
            let lu = l.scanStatus == .unavailable ? 0 : 1
            let ru = r.scanStatus == .unavailable ? 0 : 1
            if lu != ru { return lu < ru }
            return l.name.localizedStandardCompare(r.name) == .orderedAscending
        }
    }

    /// Projects a directory inside the scanned tree into an `AnalyzeSnapshot`
    /// sorted by `mode`, with top-N direct children + an aggregate bucket when needed.
    public func snapshot(
        at rawPath: String,
        mode: DiskMeasureMode,
        maxDirectEntries: Int = 200
    ) -> AnalyzeSnapshot? {
        let norm = Self.normalizePath(rawPath)
        guard let dirIndex = nodeIndex(for: norm) else { return nil }
        let dirNode = nodes[Int(dirIndex)]
        guard dirNode.isDir else { return nil }

        let sortedIndices = sortedChildIndices(of: dirIndex, mode: mode)

        let effectiveLimit = max(2, maxDirectEntries)
        var entries: [AnalyzeEntry] = []
        entries.reserveCapacity(min(sortedIndices.count, effectiveLimit))

        func makeChildPath(_ name: String) -> String {
            norm == "/" ? "/\(name)" : "\(norm)/\(name)"
        }

        if sortedIndices.count > effectiveLimit {
            let directCount = effectiveLimit - 1
            let direct = sortedIndices.prefix(directCount)
            let tail = sortedIndices.dropFirst(directCount)

            for idx in direct {
                let node = nodes[Int(idx)]
                entries.append(makeEntry(for: idx, path: makeChildPath(node.name)))
            }

            var tailAlloc: Int64 = 0
            var tailApparent: Int64 = 0
            var tailFiles: Int64 = 0
            var tailIncomplete = false
            for idx in tail {
                let node = nodes[Int(idx)]
                tailAlloc += node.allocatedBytes
                tailApparent += node.apparentBytes
                tailFiles += node.fileCount
                if node.scanStatus != .complete {
                    tailIncomplete = true
                }
            }
            entries.append(
                AnalyzeEntry(
                    scanStatus: tailIncomplete ? .partial : .complete,
                    name: "其他 \(tail.count) 项",
                    path: "",
                    size: tailAlloc,
                    isDir: false,
                    insight: false,
                    cleanable: false,
                    isAggregate: true,
                    apparentSize: tailApparent,
                    fileCount: tailFiles,
                    category: .other
                )
            )
        } else {
            for idx in sortedIndices {
                let node = nodes[Int(idx)]
                entries.append(makeEntry(for: idx, path: makeChildPath(node.name)))
            }
        }

        let scopedUnreadable = unreadablePaths(under: norm)
        let scopedTotalUnreadable = (norm == rootPath) ? totalUnreadableCount : scopedUnreadable.count
        let effectiveStatus: ScanStatus = {
            if dirNode.scanStatus != .complete {
                return dirNode.scanStatus
            }
            if scopedTotalUnreadable > 0 {
                return .partial
            }
            return .complete
        }()

        return AnalyzeSnapshot(
            scanStatus: effectiveStatus,
            path: norm,
            overview: false,
            entries: entries,
            totalSize: dirNode.allocatedBytes,
            totalApparentSize: dirNode.apparentBytes,
            totalFileCount: dirNode.fileCount,
            unreadablePaths: scopedUnreadable,
            totalUnreadableCount: scopedTotalUnreadable,
            skippedCloudCount: norm == rootPath ? skippedCloudCount : 0,
            isNativeScan: true
        )
    }
}

// MARK: - Live Bounded-Concurrency Native Swift Scanner

public struct LiveNativeDiskScanner: NativeDiskScanning {
    private let dirReader: NativeDirectoryReading

    public init(dirReader: NativeDirectoryReading = LiveMacOSDirectoryReader()) {
        self.dirReader = dirReader
    }

    public func startScan(
        rootPath: String,
        options: NativeDiskScanOptions = NativeDiskScanOptions()
    ) -> NativeDiskScanHandle {
        let (stream, continuation) = AsyncStream<NativeDiskScanProgress>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let workQueue = DirectoryWorkQueue()
        let reader = self.dirReader

        let resultTask = Task<NativeDiskScanTree, Error> {
            try await withCheckedThrowingContinuation { resultContinuation in
                let coordQueue = DispatchQueue(
                    label: "com.wszf.MoleGUI.nativeDiskScanner.coord",
                    qos: .userInitiated
                )
                coordQueue.async {
                    do {
                        let tree = try Self.runScanSynchronously(
                            rootPath: rootPath,
                            options: options,
                            reader: reader,
                            workQueue: workQueue,
                            progressContinuation: continuation
                        )
                        continuation.finish()
                        resultContinuation.resume(returning: tree)
                    } catch {
                        continuation.finish()
                        resultContinuation.resume(throwing: error)
                    }
                }
            }
        }

        return NativeDiskScanHandle(
            progressStream: stream,
            resultTask: resultTask,
            onCancel: {
                workQueue.cancel()
                resultTask.cancel()
            }
        )
    }

    // MARK: - Internal Synchronous Multi-Worker Execution (always off MainActor)

    private struct FileIdentity: Hashable {
        let device: UInt64
        let inode: UInt64
    }

    private struct MutableScanState {
        var nodes: [NativeDiskScanTree.Node] = []
        var seenHardLinks: Set<FileIdentity> = []
        var unreadablePaths: [UnreadableScanPath] = []
        var totalUnreadableCount: Int = 0
        var skippedCloudCount: Int = 0
        var hardLinkDuplicatesSkipped: Int = 0
        var scannedFiles: Int64 = 0
        var scannedDirectories: Int64 = 0
        var scannedAllocatedBytes: Int64 = 0
        var scannedApparentBytes: Int64 = 0
        var currentDirectory: String = ""
        var lastProgressEmitTime: CFAbsoluteTime = 0
        var usedBulkAPI: Bool = false
    }

    private final class DirectoryWorkQueue: @unchecked Sendable {
        private let condition = NSCondition()
        private let cancelFlag = OSAllocatedUnfairLock<Bool>(initialState: false)
        private var stack: [(Int32, String)] = []
        private var activeWorkers: Int = 0

        var isCancelled: Bool {
            cancelFlag.withLock { $0 }
        }

        func cancel() {
            cancelFlag.withLock { $0 = true }
            DispatchQueue.global(qos: .userInitiated).async { [self] in
                condition.lock()
                condition.broadcast()
                condition.unlock()
            }
        }

        func seed(rootID: Int32, rootPath: String) {
            condition.lock()
            stack.append((rootID, rootPath))
            condition.unlock()
        }

        func popNext() -> (Int32, String)? {
            condition.lock()
            defer { condition.unlock() }
            while true {
                if cancelFlag.withLock({ $0 }) {
                    return nil
                }
                if let item = stack.popLast() {
                    activeWorkers += 1
                    return item
                }
                if activeWorkers == 0 {
                    condition.broadcast()
                    return nil
                }
                condition.wait()
            }
        }

        func finishDirectory(pushing children: [(Int32, String)]) {
            condition.lock()
            // Push reversed so LIFO visits earlier entries first while keeping stack bounded.
            if !children.isEmpty {
                for item in children.reversed() {
                    stack.append(item)
                }
            }
            activeWorkers -= 1
            if !children.isEmpty || (stack.isEmpty && activeWorkers == 0) {
                condition.broadcast()
            }
            condition.unlock()
        }
    }

    private static func runScanSynchronously(
        rootPath rawRootPath: String,
        options: NativeDiskScanOptions,
        reader: NativeDirectoryReading,
        workQueue: DirectoryWorkQueue,
        progressContinuation: AsyncStream<NativeDiskScanProgress>.Continuation
    ) throws -> NativeDiskScanTree {
        let startTime = CFAbsoluteTimeGetCurrent()
        let normalizedRoot = NativeDiskScanTree.normalizePath(rawRootPath)

        // Validate root via lstat (do NOT follow symlink as scan root)
        let rootEntry: RawDirEntry
        switch reader.lstatEntry(at: normalizedRoot) {
        case .success(let entry):
            rootEntry = entry
        case .failure(let err):
            if err.code == ENOENT {
                throw NativeDiskScanError.pathDoesNotExist(normalizedRoot)
            }
            throw NativeDiskScanError.accessDenied(normalizedRoot, errnoCode: err.code)
        }

        if rootEntry.kind == .symlink {
            throw NativeDiskScanError.symlinkRootNotAllowed(normalizedRoot)
        }
        guard rootEntry.kind == .directory else {
            throw NativeDiskScanError.notADirectory(normalizedRoot)
        }

        let rootName = normalizedRoot == "/" ? "/" : (normalizedRoot as NSString).lastPathComponent
        let rootDevice = rootEntry.device

        // Handle dataless root directory (never trigger iCloud fetch)
        if rootEntry.isDataless {
            let reason = "iCloud 云端占位目录（已跳过，不触发下载）"
            let unreadable = UnreadableScanPath(
                path: normalizedRoot,
                reason: reason,
                errnoCode: 0,
                isCloudPlaceholder: true
            )
            let rootNode = NativeDiskScanTree.Node(
                parent: -1,
                name: rootName,
                isDir: true,
                allocatedBytes: 0,
                apparentBytes: 0,
                fileCount: 0,
                scanStatus: .unavailable
            )
            return NativeDiskScanTree(
                rootPath: normalizedRoot,
                rootDevice: rootDevice,
                nodes: [rootNode],
                unreadablePaths: [unreadable],
                totalUnreadableCount: 1,
                skippedCloudCount: 1,
                hardLinkDuplicatesSkipped: 0,
                totalFiles: 0,
                totalDirectories: 1,
                totalAllocatedBytes: 0,
                totalApparentBytes: 0,
                scanDuration: CFAbsoluteTimeGetCurrent() - startTime,
                usedBulkAPI: options.useBulkAPI
            )
        }

        let stateLock = OSAllocatedUnfairLock(initialState: MutableScanState())
        stateLock.withLock { state in
            state.nodes.reserveCapacity(4096)
            state.nodes.append(
                NativeDiskScanTree.Node(
                    parent: -1,
                    name: rootName,
                    isDir: true,
                    allocatedBytes: 0,
                    apparentBytes: 0,
                    fileCount: 0,
                    scanStatus: .complete
                )
            )
            state.scannedDirectories = 1
            state.currentDirectory = normalizedRoot
            state.lastProgressEmitTime = startTime
        }

        // Emit initial progress immediately
        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normalizedRoot,
                scannedFiles: 0,
                scannedDirectories: 1,
                scannedAllocatedBytes: 0,
                scannedApparentBytes: 0,
                unreadableCount: 0,
                skippedCloudCount: 0,
                currentDirectory: normalizedRoot,
                elapsed: 0,
                isHeartbeat: false
            )
        )

        workQueue.seed(rootID: 0, rootPath: normalizedRoot)

        // 5 Hz heartbeat timer keeps elapsed time smooth during huge directories
        let timerQueue = DispatchQueue(label: "com.wszf.MoleGUI.nativeDiskScanner.heartbeat", qos: .userInitiated)
        let heartbeat = DispatchSource.makeTimerSource(queue: timerQueue)
        let hbInterval = DispatchTimeInterval.milliseconds(options.heartbeatIntervalMilliseconds)
        heartbeat.schedule(deadline: .now() + hbInterval, repeating: hbInterval)
        heartbeat.setEventHandler {
            guard !workQueue.isCancelled else { return }
            let now = CFAbsoluteTimeGetCurrent()
            let snapshot = stateLock.withLock { state in
                NativeDiskScanProgress(
                    rootPath: normalizedRoot,
                    scannedFiles: state.scannedFiles,
                    scannedDirectories: state.scannedDirectories,
                    scannedAllocatedBytes: state.scannedAllocatedBytes,
                    scannedApparentBytes: state.scannedApparentBytes,
                    unreadableCount: state.totalUnreadableCount,
                    skippedCloudCount: state.skippedCloudCount,
                    currentDirectory: state.currentDirectory,
                    elapsed: now - startTime,
                    isHeartbeat: true
                )
            }
            progressContinuation.yield(snapshot)
        }
        heartbeat.resume()
        defer { heartbeat.cancel() }

        let workerQueue = DispatchQueue(
            label: "com.wszf.MoleGUI.nativeDiskScanner.workers",
            qos: .userInitiated,
            attributes: .concurrent
        )
        let group = DispatchGroup()
        let progressIntervalSeconds = Double(options.progressIntervalMilliseconds) / 1000.0
        let delayMS = options.perDirectoryDelayMilliseconds

        for _ in 0..<options.workerCount {
            group.enter()
            workerQueue.async {
                defer { group.leave() }
                // Each worker owns and reuses a single 64 KB aligned buffer across all directories.
                let buffer = BulkDirBuffer()

                while let (dirID, dirPath) = workQueue.popNext() {
                    if delayMS > 0 {
                        Self.cooperativeSleep(milliseconds: delayMS, shouldCancel: { workQueue.isCancelled })
                    }
                    if workQueue.isCancelled {
                        workQueue.finishDirectory(pushing: [])
                        break
                    }

                    // Kernel syscalls run completely lock-free!
                    let readResult = reader.readDirectory(
                        at: dirPath,
                        useBulkAPI: options.useBulkAPI,
                        buffer: buffer,
                        shouldCancel: { workQueue.isCancelled }
                    )

                    if workQueue.isCancelled {
                        workQueue.finishDirectory(pushing: [])
                        break
                    }

                    let now = CFAbsoluteTimeGetCurrent()

                    let (subdirsToPush, progressToEmit): ([(Int32, String)], NativeDiskScanProgress?) = stateLock.withLock { state in
                        var localSubdirs: [(Int32, String)] = []
                        var localProgress: NativeDiskScanProgress?
                        state.currentDirectory = dirPath

                        switch readResult {
                        case .failure(let err):
                            if err.code != ENOENT {
                                state.nodes[Int(dirID)].scanStatus = .unavailable
                                state.totalUnreadableCount += 1
                                if state.unreadablePaths.count < options.maxReportedUnreadablePaths {
                                    state.unreadablePaths.append(
                                        UnreadableScanPath(
                                            path: dirPath,
                                            reason: MacOSBulkDirReader.localizedReason(for: err.code),
                                            errnoCode: err.code,
                                            isCloudPlaceholder: false
                                        )
                                    )
                                }
                            }

                        case .success(let listing):
                            if listing.usedBulkAPI {
                                state.usedBulkAPI = true
                            }
                            if !listing.entryErrors.isEmpty {
                                if state.nodes[Int(dirID)].scanStatus == .complete {
                                    state.nodes[Int(dirID)].scanStatus = .partial
                                }
                                for itemErr in listing.entryErrors {
                                    state.totalUnreadableCount += 1
                                    if state.unreadablePaths.count < options.maxReportedUnreadablePaths {
                                        let errPath: String
                                        if let itemName = itemErr.name, !itemName.isEmpty {
                                            errPath = dirPath == "/" ? "/\(itemName)" : "\(dirPath)/\(itemName)"
                                        } else {
                                            errPath = dirPath
                                        }
                                        state.unreadablePaths.append(
                                            UnreadableScanPath(
                                                path: errPath,
                                                reason: MacOSBulkDirReader.localizedReason(for: itemErr.errnoCode),
                                                errnoCode: itemErr.errnoCode,
                                                isCloudPlaceholder: false
                                            )
                                        )
                                    }
                                }
                            }

                            for entry in listing.entries {
                                // Never follow symlinks and never cross filesystem/device boundaries.
                                if entry.kind == .symlink {
                                    continue
                                }
                                if entry.device != rootDevice {
                                    continue
                                }

                                let childPath = dirPath == "/" ? "/\(entry.name)" : "\(dirPath)/\(entry.name)"

                                // Skip cloud placeholders / dataless items (`SF_DATALESS`) without triggering download.
                                if entry.isDataless {
                                    state.skippedCloudCount += 1
                                    if entry.kind == .directory {
                                        state.nodes.append(
                                            NativeDiskScanTree.Node(
                                                parent: dirID,
                                                name: entry.name,
                                                isDir: true,
                                                allocatedBytes: 0,
                                                apparentBytes: 0,
                                                fileCount: 0,
                                                scanStatus: .unavailable
                                            )
                                        )
                                        state.totalUnreadableCount += 1
                                        if state.unreadablePaths.count < options.maxReportedUnreadablePaths {
                                            state.unreadablePaths.append(
                                                UnreadableScanPath(
                                                    path: childPath,
                                                    reason: "iCloud 云端占位目录（已跳过，不触发下载）",
                                                    errnoCode: 0,
                                                    isCloudPlaceholder: true
                                                )
                                            )
                                        }
                                    }
                                    continue
                                }

                                switch entry.kind {
                                case .file:
                                    var alloc = entry.allocatedBytes
                                    var appar = entry.apparentBytes
                                    if entry.linkCount > 1 {
                                        let identity = FileIdentity(device: entry.device, inode: entry.inode)
                                        if !state.seenHardLinks.insert(identity).inserted {
                                            alloc = 0
                                            appar = 0
                                            state.hardLinkDuplicatesSkipped += 1
                                        }
                                    }
                                    state.nodes.append(
                                        NativeDiskScanTree.Node(
                                            parent: dirID,
                                            name: entry.name,
                                            isDir: false,
                                            allocatedBytes: alloc,
                                            apparentBytes: appar,
                                            fileCount: 1,
                                            scanStatus: .complete
                                        )
                                    )
                                    state.scannedFiles += 1
                                    state.scannedAllocatedBytes += alloc
                                    state.scannedApparentBytes += appar

                                case .directory:
                                    let childID = Int32(state.nodes.count)
                                    state.nodes.append(
                                        NativeDiskScanTree.Node(
                                            parent: dirID,
                                            name: entry.name,
                                            isDir: true,
                                            allocatedBytes: 0,
                                            apparentBytes: 0,
                                            fileCount: 0,
                                            scanStatus: .complete
                                        )
                                    )
                                    state.scannedDirectories += 1
                                    localSubdirs.append((childID, childPath))

                                case .symlink, .other:
                                    continue
                                }
                            }
                        }

                        if now - state.lastProgressEmitTime >= progressIntervalSeconds {
                            state.lastProgressEmitTime = now
                            localProgress = NativeDiskScanProgress(
                                rootPath: normalizedRoot,
                                scannedFiles: state.scannedFiles,
                                scannedDirectories: state.scannedDirectories,
                                scannedAllocatedBytes: state.scannedAllocatedBytes,
                                scannedApparentBytes: state.scannedApparentBytes,
                                unreadableCount: state.totalUnreadableCount,
                                skippedCloudCount: state.skippedCloudCount,
                                currentDirectory: state.currentDirectory,
                                elapsed: now - startTime,
                                isHeartbeat: false
                            )
                        }

                        return (localSubdirs, localProgress)
                    }

                    if let progressToEmit {
                        progressContinuation.yield(progressToEmit)
                    }

                    workQueue.finishDirectory(pushing: subdirsToPush)
                }
            }
        }

        group.wait()

        if workQueue.isCancelled {
            throw CancellationError()
        }

        // Bottom-up O(N) rollup & intrusive sibling link build (zero array duplication, zero per-dir heap arrays).
        // Invariant: every child is appended strictly after its parent (`parent < child`),
        // so iterating in reverse rolls up all subtrees in a single pass with zero recursion.
        let extracted: (
            nodes: [NativeDiskScanTree.Node],
            unreadablePaths: [UnreadableScanPath],
            totalUnreadableCount: Int,
            skippedCloudCount: Int,
            hardLinkDuplicatesSkipped: Int,
            scannedFiles: Int64,
            scannedDirectories: Int64,
            scannedAllocatedBytes: Int64,
            scannedApparentBytes: Int64,
            usedBulkAPI: Bool
        ) = stateLock.withLock { state in
            var movedNodes: [NativeDiskScanTree.Node] = []
            swap(&movedNodes, &state.nodes)
            var movedUnreadable: [UnreadableScanPath] = []
            swap(&movedUnreadable, &state.unreadablePaths)
            // Immediately release hard-link dedup set before rollup
            state.seenHardLinks.removeAll(keepingCapacity: false)
            return (
                movedNodes,
                movedUnreadable,
                state.totalUnreadableCount,
                state.skippedCloudCount,
                state.hardLinkDuplicatesSkipped,
                state.scannedFiles,
                state.scannedDirectories,
                state.scannedAllocatedBytes,
                state.scannedApparentBytes,
                state.usedBulkAPI
            )
        }

        var nodes = extracted.nodes
        if nodes.count > 1 {
            for idx in stride(from: nodes.count - 1, through: 1, by: -1) {
                let child = nodes[idx]
                let parentIdx = Int(child.parent)
                if parentIdx >= 0 && parentIdx < idx {
                    nodes[parentIdx].allocatedBytes += child.allocatedBytes
                    nodes[parentIdx].apparentBytes += child.apparentBytes
                    nodes[parentIdx].fileCount += child.fileCount
                    if child.scanStatus != .complete && nodes[parentIdx].scanStatus == .complete {
                        nodes[parentIdx].scanStatus = .partial
                    }
                    // Prepend into intrusive linked list (since idx iterates descending, order is preserved ascending)
                    nodes[idx].nextSibling = nodes[parentIdx].firstChild
                    nodes[parentIdx].firstChild = Int32(idx)
                }
            }
        }

        let duration = CFAbsoluteTimeGetCurrent() - startTime
        progressContinuation.yield(
            NativeDiskScanProgress(
                rootPath: normalizedRoot,
                scannedFiles: extracted.scannedFiles,
                scannedDirectories: extracted.scannedDirectories,
                scannedAllocatedBytes: nodes.first?.allocatedBytes ?? extracted.scannedAllocatedBytes,
                scannedApparentBytes: nodes.first?.apparentBytes ?? extracted.scannedApparentBytes,
                unreadableCount: extracted.totalUnreadableCount,
                skippedCloudCount: extracted.skippedCloudCount,
                currentDirectory: normalizedRoot,
                elapsed: duration,
                isHeartbeat: false
            )
        )

        return NativeDiskScanTree(
            rootPath: normalizedRoot,
            rootDevice: rootDevice,
            nodes: nodes,
            unreadablePaths: extracted.unreadablePaths,
            totalUnreadableCount: extracted.totalUnreadableCount,
            skippedCloudCount: extracted.skippedCloudCount,
            hardLinkDuplicatesSkipped: extracted.hardLinkDuplicatesSkipped,
            totalFiles: nodes.first?.fileCount ?? extracted.scannedFiles,
            totalDirectories: extracted.scannedDirectories,
            totalAllocatedBytes: nodes.first?.allocatedBytes ?? extracted.scannedAllocatedBytes,
            totalApparentBytes: nodes.first?.apparentBytes ?? extracted.scannedApparentBytes,
            scanDuration: duration,
            usedBulkAPI: extracted.usedBulkAPI
        )
    }

    private static func cooperativeSleep(milliseconds: Int, shouldCancel: () -> Bool) {
        var remaining = milliseconds
        while remaining > 0 && !shouldCancel() {
            let slice = min(remaining, 15)
            Thread.sleep(forTimeInterval: Double(slice) / 1000.0)
            remaining -= slice
        }
    }
}
