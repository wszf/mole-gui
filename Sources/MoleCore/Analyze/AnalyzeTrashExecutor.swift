import Darwin
import Foundation

// MARK: - Result & Handle Models

public struct AnalyzeRemovalResult: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let movedCount: Int
    public let movedBytes: Int64
    public let skipped: [CleanSkippedEntry]
    public let failed: [CleanFailedEntry]
    public let trashRecords: [TrashedItemRecord]
    public let processedPaths: Set<String>
    public let wasCancelled: Bool
    public let completedAt: Date

    public init(
        id: UUID = UUID(),
        movedCount: Int,
        movedBytes: Int64,
        skipped: [CleanSkippedEntry] = [],
        failed: [CleanFailedEntry] = [],
        trashRecords: [TrashedItemRecord] = [],
        processedPaths: Set<String> = [],
        wasCancelled: Bool = false,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.movedCount = max(0, movedCount)
        self.movedBytes = max(0, movedBytes)
        self.skipped = skipped
        self.failed = failed
        self.trashRecords = trashRecords
        self.processedPaths = processedPaths
        self.wasCancelled = wasCancelled
        self.completedAt = completedAt
    }

    public var movedBytesText: String {
        ByteSizeParser.formatDecimal(movedBytes)
    }

    public var trashURLs: [URL] {
        trashRecords.compactMap(\.trashURL)
    }

    public var canRevealInTrash: Bool {
        !trashURLs.isEmpty
    }

    public var canUndo: Bool {
        !trashURLs.isEmpty
    }

    public var hasWarningsOrFailures: Bool {
        !skipped.isEmpty || !failed.isEmpty || wasCancelled
    }
}

public final class AnalyzeRemovalHandle: @unchecked Sendable {
    public let progressStream: AsyncStream<CleanExecutionProgress>
    public let resultTask: Task<AnalyzeRemovalResult, Never>
    private let cancelHandler: @Sendable () -> Void

    public init(
        progressStream: AsyncStream<CleanExecutionProgress>,
        resultTask: Task<AnalyzeRemovalResult, Never>,
        onCancel: @escaping @Sendable () -> Void
    ) {
        self.progressStream = progressStream
        self.resultTask = resultTask
        self.cancelHandler = onCancel
    }

    public func cancel() {
        cancelHandler()
        resultTask.cancel()
    }
}

// MARK: - Protocols (Dependency Injection for Tests)

public protocol AnalyzeTrashExecuting: Sendable {
    func startMoveToTrash(
        items: [MarkedDiskItem],
        validator: AnalyzePathValidator,
        itemDelayMilliseconds: Int,
        heartbeatIntervalMilliseconds: Int
    ) -> AnalyzeRemovalHandle
}

public extension AnalyzeTrashExecuting {
    func startMoveToTrash(
        items: [MarkedDiskItem],
        validator: AnalyzePathValidator
    ) -> AnalyzeRemovalHandle {
        startMoveToTrash(
            items: items,
            validator: validator,
            itemDelayMilliseconds: 0,
            heartbeatIntervalMilliseconds: 200
        )
    }
}

public protocol AnalyzeTrashRestoring: Sendable {
    func restore(
        records: [TrashedItemRecord],
        validator: AnalyzePathValidator
    ) async -> TrashRestoreResult
}

// MARK: - Thread-safe Progress State

private final class LockedAnalyzeRemovalProgress: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt: Date
    private let phaseLabel: String

    private var _isCancelled = false
    private var _isFinished = false
    private var _completed = 0
    private var _total = 0
    private var _processedBytes: Int64 = 0
    private var _totalBytes: Int64 = 0
    private var _currentPath = ""
    private var _currentDisplayName = ""
    private var _currentItemBytes: Int64?
    private var _currentItemStartedAt: Date?
    private var _recentCompletedPaths: [String] = []

    init(startedAt: Date, phaseLabel: String) {
        self.startedAt = startedAt
        self.phaseLabel = phaseLabel
    }

    var isCancelled: Bool { lock.withLock { _isCancelled } }
    func markCancelled() { lock.withLock { _isCancelled = true } }
    func markFinished() { lock.withLock { _isFinished = true } }

    func configureTotals(total: Int, totalBytes: Int64) {
        lock.withLock {
            _total = max(0, total)
            _totalBytes = max(0, totalBytes)
        }
    }

    func beginItem(path: String, displayName: String, itemBytes: Int64?, now: Date) -> CleanExecutionProgress {
        lock.withLock {
            _currentPath = path
            _currentDisplayName = displayName
            _currentItemBytes = itemBytes
            _currentItemStartedAt = now
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func finishItem(completedCount: Int, addedBytes: Int64, completedDisplayPath: String, now: Date) -> CleanExecutionProgress {
        lock.withLock {
            _completed = completedCount
            _processedBytes += max(0, addedBytes)
            if !completedDisplayPath.isEmpty {
                _recentCompletedPaths.append(completedDisplayPath)
                if _recentCompletedPaths.count > 6 {
                    _recentCompletedPaths.removeFirst()
                }
            }
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func heartbeatSnapshot(now: Date) -> CleanExecutionProgress? {
        lock.withLock {
            guard !_isFinished, _total > 0, _currentItemStartedAt != nil else { return nil }
            return makeSnapshotLocked(now: now, isHeartbeat: true)
        }
    }

    private func makeSnapshotLocked(now: Date, isHeartbeat: Bool) -> CleanExecutionProgress {
        CleanExecutionProgress(
            completed: _completed,
            total: _total,
            processedBytes: _processedBytes,
            totalBytes: _totalBytes,
            currentPath: _currentPath,
            currentDisplayName: _currentDisplayName,
            currentItemBytes: _currentItemBytes,
            currentSection: "磁盘分析",
            phaseLabel: phaseLabel,
            elapsed: now.timeIntervalSince(startedAt),
            currentItemStartedAt: _currentItemStartedAt,
            isHeartbeat: isHeartbeat,
            isIndeterminate: false,
            recentCompletedPaths: _recentCompletedPaths
        )
    }
}

// MARK: - Live Off-Main-Actor Trash Executor

/// Production Trash executor for Disk Analysis marked items (Stage p12).
/// - Runs strictly off `@MainActor` on a dedicated serial `DispatchQueue`.
/// - Re-validates every item against `AnalyzePathValidator` right before `FileManager.trashItem`.
/// - Records exact `resultingItemURL` for each trashed item to enable safe Undo and Reveal in Trash.
/// - Streams start/finish events plus a 5 Hz elapsed heartbeat for `OperationProgressStage`.
public struct LiveAnalyzeTrashExecutor: AnalyzeTrashExecuting {
    public init() {}

    public func startMoveToTrash(
        items: [MarkedDiskItem],
        validator: AnalyzePathValidator,
        itemDelayMilliseconds: Int = 0,
        heartbeatIntervalMilliseconds: Int = 200
    ) -> AnalyzeRemovalHandle {
        let (stream, continuation) = AsyncStream<CleanExecutionProgress>.makeStream(bufferingPolicy: .unbounded)
        let state = LockedAnalyzeRemovalProgress(startedAt: Date(), phaseLabel: "正在移至废纸篓（可恢复）")
        let clampedDelayMS = max(0, itemDelayMilliseconds)
        let clampedHeartbeatMS = max(0, heartbeatIntervalMilliseconds)

        let task = Task.detached(priority: .userInitiated) {
            await withCheckedContinuation { (resultContinuation: CheckedContinuation<AnalyzeRemovalResult, Never>) in
                let workerQueue = DispatchQueue(
                    label: "com.wszf.MoleGUI.AnalyzeTrashWorker.\(UUID().uuidString)",
                    qos: .userInitiated
                )
                workerQueue.async {
                    let result = Self.runBatchOnWorkerQueue(
                        items: items,
                        validator: validator,
                        state: state,
                        itemDelayMilliseconds: clampedDelayMS,
                        heartbeatIntervalMilliseconds: clampedHeartbeatMS,
                        yieldProgress: { progress in
                            continuation.yield(progress)
                        }
                    )
                    state.markFinished()
                    continuation.finish()
                    resultContinuation.resume(returning: result)
                }
            }
        }

        return AnalyzeRemovalHandle(
            progressStream: stream,
            resultTask: task,
            onCancel: {
                state.markCancelled()
            }
        )
    }

    private static func sleepInterruptibly(milliseconds: Int, state: LockedAnalyzeRemovalProgress) {
        guard milliseconds > 0 else { return }
        var remaining = milliseconds
        while remaining > 0 {
            if state.isCancelled { return }
            let slice = min(remaining, 15)
            usleep(useconds_t(slice * 1000))
            remaining -= slice
        }
    }

    private static func runBatchOnWorkerQueue(
        items: [MarkedDiskItem],
        validator: AnalyzePathValidator,
        state: LockedAnalyzeRemovalProgress,
        itemDelayMilliseconds: Int,
        heartbeatIntervalMilliseconds: Int,
        yieldProgress: @escaping @Sendable (CleanExecutionProgress) -> Void
    ) -> AnalyzeRemovalResult {
        let fm = FileManager()
        let deduplicated = pruneAncestorCovered(items: items)
        let total = deduplicated.count
        let totalBytes = deduplicated.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        state.configureTotals(total: total, totalBytes: totalBytes)

        var heartbeatTimer: DispatchSourceTimer?
        if heartbeatIntervalMilliseconds > 0 && total > 0 {
            let timerQueue = DispatchQueue(
                label: "com.wszf.MoleGUI.AnalyzeTrashHeartbeat.\(UUID().uuidString)",
                qos: .utility
            )
            let timer = DispatchSource.makeTimerSource(queue: timerQueue)
            let interval = DispatchTimeInterval.milliseconds(heartbeatIntervalMilliseconds)
            timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(25))
            timer.setEventHandler {
                if let snap = state.heartbeatSnapshot(now: Date()) {
                    yieldProgress(snap)
                }
            }
            timer.resume()
            heartbeatTimer = timer
        }
        defer {
            state.markFinished()
            heartbeatTimer?.cancel()
            heartbeatTimer = nil
        }

        var movedCount = 0
        var movedBytes: Int64 = 0
        var skipped: [CleanSkippedEntry] = []
        var failed: [CleanFailedEntry] = []
        var trashRecords: [TrashedItemRecord] = []
        var processedPaths = Set<String>()
        var wasCancelled = false

        let preDelayMS = itemDelayMilliseconds > 0 ? (itemDelayMilliseconds / 2) : 0
        let postDelayMS = itemDelayMilliseconds > 0 ? (itemDelayMilliseconds - preDelayMS) : 0

        for (index, item) in deduplicated.enumerated() {
            if state.isCancelled {
                wasCancelled = true
                break
            }

            let displayPath = item.displayPath(homeDirectory: validator.homeDirectory)
            let startEvent = state.beginItem(
                path: displayPath,
                displayName: item.name,
                itemBytes: item.sizeBytes,
                now: Date()
            )
            yieldProgress(startEvent)

            if preDelayMS > 0 {
                sleepInterruptibly(milliseconds: preDelayMS, state: state)
                if state.isCancelled {
                    wasCancelled = true
                    break
                }
            }

            // 1. Re-validate against AnalyzePathValidator right before touching disk.
            if let denial = validator.validationFailureReason(for: item.path) {
                skipped.append(CleanSkippedEntry(path: item.path, displayPath: displayPath, reason: denial))
                yieldProgress(state.finishItem(
                    completedCount: index + 1,
                    addedBytes: item.sizeBytes,
                    completedDisplayPath: displayPath,
                    now: Date()
                ))
                continue
            }

            // 2. Check existence via lstat (does not follow leaf symlinks).
            var st = stat()
            if lstat(item.path, &st) != 0 {
                if errno == ENOENT {
                    skipped.append(CleanSkippedEntry(path: item.path, displayPath: displayPath, reason: "文件已不存在，无需移除"))
                    processedPaths.insert(item.path)
                } else {
                    let msg = String(cString: strerror(errno))
                    failed.append(CleanFailedEntry(path: item.path, displayPath: displayPath, error: "读取状态失败：\(msg)"))
                }
                yieldProgress(state.finishItem(
                    completedCount: index + 1,
                    addedBytes: item.sizeBytes,
                    completedDisplayPath: displayPath,
                    now: Date()
                ))
                continue
            }

            // 3. Move to system Trash only (`FileManager.trashItem`) and record exact resulting URL.
            let targetURL = URL(fileURLWithPath: item.path)
            do {
                var resultingURL: NSURL?
                try fm.trashItem(at: targetURL, resultingItemURL: &resultingURL)
                movedCount += 1
                movedBytes += item.sizeBytes
                processedPaths.insert(item.path)
                trashRecords.append(
                    TrashedItemRecord(
                        originalPath: item.path,
                        trashPath: resultingURL?.path,
                        name: item.name,
                        sizeBytes: item.sizeBytes,
                        category: .applicationSupport,
                        needsAdmin: false
                    )
                )
            } catch {
                failed.append(
                    CleanFailedEntry(
                        path: item.path,
                        displayPath: displayPath,
                        error: "移至废纸篓失败：\(error.localizedDescription)"
                    )
                )
            }

            if postDelayMS > 0 && !state.isCancelled {
                sleepInterruptibly(milliseconds: postDelayMS, state: state)
            }

            yieldProgress(state.finishItem(
                completedCount: index + 1,
                addedBytes: item.sizeBytes,
                completedDisplayPath: displayPath,
                now: Date()
            ))
        }

        return AnalyzeRemovalResult(
            movedCount: movedCount,
            movedBytes: movedBytes,
            skipped: skipped,
            failed: failed,
            trashRecords: trashRecords,
            processedPaths: processedPaths,
            wasCancelled: wasCancelled,
            completedAt: Date()
        )
    }

    /// Belt-and-suspenders ancestor deduplication before executing Trash removal.
    public static func pruneAncestorCovered(items: [MarkedDiskItem]) -> [MarkedDiskItem] {
        var seen = Set<String>()
        var unique: [MarkedDiskItem] = []
        for item in items where !seen.contains(item.path) {
            seen.insert(item.path)
            unique.append(item)
        }
        let sortedByDepth = unique.sorted { a, b in
            let da = a.path.split(separator: "/").count
            let db = b.path.split(separator: "/").count
            if da != db { return da < db }
            return a.path < b.path
        }
        var keptPaths = Set<String>()
        var result: [MarkedDiskItem] = []
        for item in sortedByDepth {
            var covered = false
            var parent = (item.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if keptPaths.contains(parent) {
                    covered = true
                    break
                }
                let next = (parent as NSString).deletingLastPathComponent
                if next == parent { break }
                parent = next
            }
            if !covered {
                keptPaths.insert(item.path)
                result.append(item)
            }
        }
        return result
    }
}

// MARK: - Live Trash Restorer (Strictly uses recorded trash URLs; never scans ~/.Trash)

/// Restores items trashed from Disk Analysis back to their original paths using ONLY the exact
/// recorded `trashPath` URLs, re-validating destinations against `AnalyzePathValidator`,
/// and never scanning `~/.Trash` or overwriting existing files.
public struct LiveAnalyzeTrashRestorer: AnalyzeTrashRestoring {
    public init() {}

    public func restore(
        records: [TrashedItemRecord],
        validator: AnalyzePathValidator
    ) async -> TrashRestoreResult {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(
                label: "com.wszf.MoleGUI.AnalyzeTrashRestore.\(UUID().uuidString)",
                qos: .userInitiated
            )
            queue.async {
                let result = Self.restoreSynchronously(records: records, validator: validator)
                continuation.resume(returning: result)
            }
        }
    }

    private static func restoreSynchronously(
        records: [TrashedItemRecord],
        validator: AnalyzePathValidator
    ) -> TrashRestoreResult {
        let fm = FileManager()
        var restoredPaths: [String] = []
        var itemResults: [TrashRestoreItemResult] = []

        for record in records {
            guard let trashPath = record.trashPath, !trashPath.isEmpty else {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: nil,
                        name: record.name,
                        outcome: .skipped("未记录废纸篓目标路径，无法自动撤销")
                    )
                )
                continue
            }

            if let denial = validator.validationFailureReason(for: record.originalPath) {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .skipped("目标路径未通过安全校验：\(denial)")
                    )
                )
                continue
            }

            var trashStat = stat()
            guard lstat(trashPath, &trashStat) == 0 else {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .failed("废纸篓中已找不到该项目（可能已被清空或手动移出）")
                    )
                )
                continue
            }

            var destStat = stat()
            if lstat(record.originalPath, &destStat) == 0 {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .failed("原路径已存在同名文件，未覆盖")
                    )
                )
                continue
            }

            let parentDir = (record.originalPath as NSString).deletingLastPathComponent
            do {
                if !fm.fileExists(atPath: parentDir) {
                    try fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                }
                try fm.moveItem(atPath: trashPath, toPath: record.originalPath)
                restoredPaths.append(record.originalPath)
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .restored
                    )
                )
            } catch {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .failed("撤销还原失败：\(error.localizedDescription)")
                    )
                )
            }
        }

        return TrashRestoreResult(restoredPaths: restoredPaths, itemResults: itemResults)
    }
}
