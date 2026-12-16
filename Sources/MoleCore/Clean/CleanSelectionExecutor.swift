import AppKit
import Darwin
import Foundation

// MARK: - Running Apps Provider (Protocol-Injected for Tests)

public protocol RunningAppsProviding: Sendable {
    func runningBundleIdentifiers() -> Set<String>
}

public struct StaticRunningAppsProvider: RunningAppsProviding {
    private let bundleIDs: Set<String>

    public init(_ bundleIDs: Set<String> = []) {
        self.bundleIDs = Set(bundleIDs.map { $0.lowercased() })
    }

    public func runningBundleIdentifiers() -> Set<String> {
        bundleIDs
    }
}

public struct LiveRunningAppsProvider: RunningAppsProviding {
    public init() {}

    public func runningBundleIdentifiers() -> Set<String> {
        let ids = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        return Set(ids)
    }
}

// MARK: - Execution Progress & Result Models

public struct CleanExecutionProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let processedBytes: Int64
    public let totalBytes: Int64
    public let currentPath: String
    public let currentDisplayName: String
    public let currentItemBytes: Int64?
    public let currentSection: String?
    public let phaseLabel: String?
    public let elapsed: TimeInterval
    public let currentItemStartedAt: Date?
    public let isHeartbeat: Bool
    public let isIndeterminate: Bool
    public let recentCompletedPaths: [String]

    public init(
        completed: Int,
        total: Int,
        processedBytes: Int64 = 0,
        totalBytes: Int64 = 0,
        currentPath: String,
        currentDisplayName: String,
        currentItemBytes: Int64? = nil,
        currentSection: String? = nil,
        phaseLabel: String? = nil,
        elapsed: TimeInterval = 0,
        currentItemStartedAt: Date? = nil,
        isHeartbeat: Bool = false,
        isIndeterminate: Bool = false,
        recentCompletedPaths: [String] = []
    ) {
        self.completed = max(0, completed)
        self.total = max(0, total)
        self.processedBytes = max(0, processedBytes)
        self.totalBytes = max(0, totalBytes)
        self.currentPath = currentPath
        self.currentDisplayName = currentDisplayName
        self.currentItemBytes = currentItemBytes
        self.currentSection = currentSection
        self.phaseLabel = phaseLabel
        self.elapsed = max(0, elapsed.isFinite ? elapsed : 0)
        self.currentItemStartedAt = currentItemStartedAt
        self.isHeartbeat = isHeartbeat
        self.isIndeterminate = isIndeterminate
        self.recentCompletedPaths = recentCompletedPaths
    }

    public var countFraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completed) / Double(total)))
    }

    public var byteFraction: Double {
        guard totalBytes > 0 else { return countFraction }
        return min(1.0, max(0.0, Double(processedBytes) / Double(totalBytes)))
    }

    /// Primary visual fill fraction: follows `processedBytes / totalBytes` when measured bytes are known,
    /// falling back to item count ratio when totalBytes == 0.
    public var fraction: Double {
        if totalBytes > 0 {
            return byteFraction
        }
        return countFraction
    }

    /// Smooth estimated time remaining once enough work has finished to form a stable rate.
    public var estimatedRemaining: TimeInterval? {
        guard !isIndeterminate, completed >= 2, total > completed, elapsed >= 0.4 else {
            return nil
        }
        // Blend byte progress and item progress slightly so small-then-large batches stay reasonable.
        let effectiveFraction = totalBytes > 0
            ? (byteFraction * 0.75 + countFraction * 0.25)
            : countFraction
        guard effectiveFraction >= 0.02, effectiveFraction < 0.999 else {
            return nil
        }
        let remaining = (elapsed / effectiveFraction) * (1.0 - effectiveFraction)
        guard remaining.isFinite, remaining >= 0.5 else { return nil }
        return min(remaining, 3600 * 12)
    }

    public var formattedElapsed: String {
        Self.formatDurationMMSS(elapsed)
    }

    public var formattedETA: String? {
        guard let eta = estimatedRemaining else { return nil }
        let secs = Int(eta.rounded())
        if secs < 60 {
            return "预计剩余约 \(max(1, secs)) 秒"
        }
        let mins = secs / 60
        let rem = secs % 60
        if rem == 0 {
            return "预计剩余约 \(mins) 分钟"
        }
        return "预计剩余约 \(mins) 分 \(rem) 秒"
    }

    public var processedBytesText: String {
        ByteSizeParser.formatDecimal(processedBytes)
    }

    public var totalBytesText: String {
        ByteSizeParser.formatDecimal(totalBytes)
    }

    public static func formatDurationMMSS(_ seconds: TimeInterval) -> String {
        let clamped = max(0, Int((seconds.isFinite ? seconds : 0).rounded(.down)))
        let mins = clamped / 60
        let secs = clamped % 60
        return String(format: "%02d:%02d", mins, secs)
    }
}

public struct CleanSkippedEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let displayPath: String
    public let reason: String

    public init(path: String, displayPath: String? = nil, reason: String) {
        self.path = path
        self.displayPath = displayPath ?? path
        self.reason = reason
    }
}

public struct CleanFailedEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let displayPath: String
    public let error: String

    public init(path: String, displayPath: String? = nil, error: String) {
        self.path = path
        self.displayPath = displayPath ?? path
        self.error = error
    }
}

public struct CleanSelectionResult: Sendable, Equatable {
    public let movedCount: Int
    public let movedBytes: Int64
    public let skipped: [CleanSkippedEntry]
    public let failed: [CleanFailedEntry]
    public let mode: CleanExecutionMode
    public let trashRecords: [TrashedItemRecord]
    public let processedPaths: Set<String>
    public let wasCancelled: Bool
    public let usedFullMoleCleanShortcut: Bool
    public let completedAt: Date

    public init(
        movedCount: Int,
        movedBytes: Int64,
        skipped: [CleanSkippedEntry] = [],
        failed: [CleanFailedEntry] = [],
        mode: CleanExecutionMode,
        trashRecords: [TrashedItemRecord] = [],
        processedPaths: Set<String> = [],
        wasCancelled: Bool = false,
        usedFullMoleCleanShortcut: Bool = false,
        completedAt: Date = Date()
    ) {
        self.movedCount = max(0, movedCount)
        self.movedBytes = max(0, movedBytes)
        self.skipped = skipped
        self.failed = failed
        self.mode = mode
        self.trashRecords = trashRecords
        self.processedPaths = processedPaths
        self.wasCancelled = wasCancelled
        self.usedFullMoleCleanShortcut = usedFullMoleCleanShortcut
        self.completedAt = completedAt
    }

    public var movedBytesText: String {
        ByteSizeParser.formatDecimal(movedBytes)
    }

    public var trashURLs: [URL] {
        trashRecords.compactMap(\.trashURL)
    }

    public var canRevealInTrash: Bool {
        mode == .moveToTrash && !trashURLs.isEmpty
    }

    public var canUndo: Bool {
        mode == .moveToTrash && !trashURLs.isEmpty
    }

    public var hasWarningsOrFailures: Bool {
        !skipped.isEmpty || !failed.isEmpty || wasCancelled
    }
}

// MARK: - Executor Handle, Protocol & Off-Main-Actor Live Implementation

public final class CleanExecutionHandle: @unchecked Sendable {
    public let progressStream: AsyncStream<CleanExecutionProgress>
    public let resultTask: Task<CleanSelectionResult, Never>
    private let cancelHandler: @Sendable () -> Void

    public init(
        progressStream: AsyncStream<CleanExecutionProgress>,
        resultTask: Task<CleanSelectionResult, Never>,
        onCancel: @escaping @Sendable () -> Void
    ) {
        self.progressStream = progressStream
        self.resultTask = resultTask
        self.cancelHandler = onCancel
    }

    /// Cooperatively cancels execution: finishes any in-flight `trashItem`/`removeItem` call,
    /// stops before starting the next item, and resolves `resultTask` with `wasCancelled == true`.
    public func cancel() {
        cancelHandler()
        resultTask.cancel()
    }
}

public protocol CleanSelectionExecuting: Sendable {
    func execute(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        onProgress: (@Sendable (CleanExecutionProgress) -> Void)?
    ) async -> CleanSelectionResult

    func startExecution(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        itemDelayMilliseconds: Int,
        heartbeatIntervalMilliseconds: Int
    ) -> CleanExecutionHandle
}

public extension CleanSelectionExecuting {
    func startExecution(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        itemDelayMilliseconds: Int = 0,
        heartbeatIntervalMilliseconds: Int = 200
    ) -> CleanExecutionHandle {
        let (stream, continuation) = AsyncStream<CleanExecutionProgress>.makeStream(bufferingPolicy: .unbounded)
        let task = Task.detached(priority: .userInitiated) {
            let res = await self.execute(
                items: items,
                mode: mode,
                snapshotPaths: snapshotPaths,
                validator: validator,
                runningApps: runningApps
            ) { progress in
                continuation.yield(progress)
            }
            continuation.finish()
            return res
        }
        return CleanExecutionHandle(
            progressStream: stream,
            resultTask: task,
            onCancel: { task.cancel() }
        )
    }
}

/// Thread-safe progress & cooperative cancellation state shared between the dedicated IO worker
/// queue and the 5 Hz heartbeat timer. Never touches MainActor.
private final class LockedExecutionProgressState: @unchecked Sendable {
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
    private var _currentSection: String?
    private var _currentItemStartedAt: Date?
    private var _recentCompletedPaths: [String] = []

    init(startedAt: Date, phaseLabel: String) {
        self.startedAt = startedAt
        self.phaseLabel = phaseLabel
    }

    var isCancelled: Bool {
        lock.withLock { _isCancelled }
    }

    func markCancelled() {
        lock.withLock { _isCancelled = true }
    }

    func markFinished() {
        lock.withLock { _isFinished = true }
    }

    func configureTotals(total: Int, totalBytes: Int64) {
        lock.withLock {
            _total = max(0, total)
            _totalBytes = max(0, totalBytes)
        }
    }

    func beginItem(
        path: String,
        displayName: String,
        itemBytes: Int64?,
        section: String?,
        now: Date
    ) -> CleanExecutionProgress {
        lock.withLock {
            _currentPath = path
            _currentDisplayName = displayName
            _currentItemBytes = itemBytes
            _currentSection = section
            _currentItemStartedAt = now
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func finishItem(
        completedCount: Int,
        addedBytes: Int64,
        completedDisplayPath: String,
        now: Date
    ) -> CleanExecutionProgress {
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
            currentSection: _currentSection,
            phaseLabel: phaseLabel,
            elapsed: now.timeIntervalSince(startedAt),
            currentItemStartedAt: _currentItemStartedAt,
            isHeartbeat: isHeartbeat,
            isIndeterminate: false,
            recentCompletedPaths: _recentCompletedPaths
        )
    }
}

/// Production selective cleaner.
/// - Re-validates EVERY path at execution time (path rules + parent symlink escape + snapshot membership).
/// - Skips paths belonging to currently running apps (`~/Library/Caches/<bundle>`, `~/Library/Containers/<bundle>`).
/// - Never invokes shell `rm -rf` and never manually recurses outside the single selected path.
/// - Handles leaf symlinks safely (`trashItem` / `removeItem` operates on the symlink entry itself, never following it).
/// - Runs ALL file IO on a dedicated off-MainActor serial DispatchQueue (never blocks MainActor or Swift cooperative pool),
///   streaming start/finish events + 5 Hz heartbeat over `AsyncStream<CleanExecutionProgress>`.
public struct LiveCleanSelectionExecutor: CleanSelectionExecuting {
    public init() {}

    public func execute(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        onProgress: (@Sendable (CleanExecutionProgress) -> Void)?
    ) async -> CleanSelectionResult {
        let handle = startExecution(
            items: items,
            mode: mode,
            snapshotPaths: snapshotPaths,
            validator: validator,
            runningApps: runningApps,
            itemDelayMilliseconds: 0,
            heartbeatIntervalMilliseconds: 200
        )

        let forwardTask = Task.detached(priority: .userInitiated) {
            if let onProgress {
                for await progress in handle.progressStream {
                    onProgress(progress)
                }
            } else {
                for await _ in handle.progressStream {}
            }
        }

        return await withTaskCancellationHandler {
            let result = await handle.resultTask.value
            await forwardTask.value
            return result
        } onCancel: {
            handle.cancel()
        }
    }

    public func startExecution(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        itemDelayMilliseconds: Int = 0,
        heartbeatIntervalMilliseconds: Int = 200
    ) -> CleanExecutionHandle {
        let (stream, continuation) = AsyncStream<CleanExecutionProgress>.makeStream(bufferingPolicy: .unbounded)
        let phaseLabel = mode == .moveToTrash ? "正在移至废纸篓（可恢复）" : "正在永久删除（不可撤销）"
        let state = LockedExecutionProgressState(startedAt: Date(), phaseLabel: phaseLabel)
        let clampedDelayMS = max(0, itemDelayMilliseconds)
        let clampedHeartbeatMS = max(0, heartbeatIntervalMilliseconds)

        let task = Task.detached(priority: .userInitiated) {
            await withCheckedContinuation { (resultContinuation: CheckedContinuation<CleanSelectionResult, Never>) in
                let workerQueue = DispatchQueue(
                    label: "com.wszf.MoleGUI.CleanSelectionWorker.\(UUID().uuidString)",
                    qos: .userInitiated
                )
                workerQueue.async {
                    let result = Self.runBatchOnWorkerQueue(
                        items: items,
                        mode: mode,
                        snapshotPaths: snapshotPaths,
                        validator: validator,
                        runningApps: runningApps,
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

        return CleanExecutionHandle(
            progressStream: stream,
            resultTask: task,
            onCancel: {
                state.markCancelled()
            }
        )
    }

    private static func sleepInterruptibly(milliseconds: Int, state: LockedExecutionProgressState) {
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
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        state: LockedExecutionProgressState,
        itemDelayMilliseconds: Int,
        heartbeatIntervalMilliseconds: Int,
        yieldProgress: @escaping @Sendable (CleanExecutionProgress) -> Void
    ) -> CleanSelectionResult {
        // Dedicated thread-local FileManager avoids any contention with FileManager.default / MainActor.
        let fm = FileManager()

        // Deduplicate by path and filter out any selected children already covered by a selected ancestor in this batch.
        let deduplicated = pruneAncestorCovered(items: items)
        let total = deduplicated.count
        let totalBytes = deduplicated.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes ?? 0) }
        state.configureTotals(total: total, totalBytes: totalBytes)

        var heartbeatTimer: DispatchSourceTimer?
        if heartbeatIntervalMilliseconds > 0 && total > 0 {
            let timerQueue = DispatchQueue(
                label: "com.wszf.MoleGUI.CleanHeartbeat.\(UUID().uuidString)",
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

            let localizedSection = MoleMessageLocalizer.localizeSectionTitle(item.section)
            let startEvent = state.beginItem(
                path: item.displayPath,
                displayName: item.name,
                itemBytes: item.sizeBytes,
                section: localizedSection,
                now: Date()
            )
            yieldProgress(startEvent)

            // Optional DEBUG/test delay before IO: lets heartbeat tick while item is in flight
            // and allows cooperative cancellation to take effect cleanly before touching this item.
            if preDelayMS > 0 {
                sleepInterruptibly(milliseconds: preDelayMS, state: state)
                if state.isCancelled {
                    wasCancelled = true
                    break
                }
            }

            let itemSize = max(0, item.sizeBytes ?? 0)

            // 1. Re-validate path structure, parent symlink escape, whitelist, and snapshot membership.
            if let denial = validator.validateForExecution(path: item.path, snapshotPaths: snapshotPaths) {
                skipped.append(CleanSkippedEntry(path: item.path, displayPath: item.displayPath, reason: denial))
                let finishEvent = state.finishItem(
                    completedCount: index + 1,
                    addedBytes: itemSize,
                    completedDisplayPath: item.displayPath,
                    now: Date()
                )
                yieldProgress(finishEvent)
                continue
            }

            // 2. Re-check running apps RIGHT BEFORE EACH DELETE (catches apps launched after scan or mid-batch).
            let liveRunningBundleIDs = Set(runningApps.runningBundleIdentifiers().map { $0.lowercased() })
            if let runningBundle = matchingRunningBundleID(
                for: item.path,
                homeDirectory: validator.homeDirectory,
                runningBundleIDs: liveRunningBundleIDs
            ) {
                skipped.append(
                    CleanSkippedEntry(
                        path: item.path,
                        displayPath: item.displayPath,
                        reason: "应用正在运行（\(runningBundle)），已安全跳过"
                    )
                )
                let finishEvent = state.finishItem(
                    completedCount: index + 1,
                    addedBytes: itemSize,
                    completedDisplayPath: item.displayPath,
                    now: Date()
                )
                yieldProgress(finishEvent)
                continue
            }
            if isHeldByLiveApplicationSupportSingletonLock(
                path: item.path,
                homeDirectory: validator.homeDirectory
            ) {
                skipped.append(
                    CleanSkippedEntry(
                        path: item.path,
                        displayPath: item.displayPath,
                        reason: "应用当前持有活跃 SingletonLock，已安全跳过"
                    )
                )
                let finishEvent = state.finishItem(
                    completedCount: index + 1,
                    addedBytes: itemSize,
                    completedDisplayPath: item.displayPath,
                    now: Date()
                )
                yieldProgress(finishEvent)
                continue
            }

            // 3. Check existence via lstat (does NOT follow leaf symlinks).
            var st = stat()
            if lstat(item.path, &st) != 0 {
                if errno == ENOENT {
                    // Vanished files count as already cleaned (success).
                    movedCount += 1
                    movedBytes += itemSize
                    processedPaths.insert(item.path)
                } else {
                    let msg = String(cString: strerror(errno))
                    failed.append(CleanFailedEntry(path: item.path, displayPath: item.displayPath, error: "读取状态失败：\(msg)"))
                }
                let finishEvent = state.finishItem(
                    completedCount: index + 1,
                    addedBytes: itemSize,
                    completedDisplayPath: item.displayPath,
                    now: Date()
                )
                yieldProgress(finishEvent)
                continue
            }

            // 4. Perform single-path moveToTrash or permanent removeItem (never follows leaf symlinks).
            let targetURL = URL(fileURLWithPath: item.path)
            do {
                switch mode {
                case .moveToTrash:
                    var resultingURL: NSURL?
                    try fm.trashItem(at: targetURL, resultingItemURL: &resultingURL)
                    movedCount += 1
                    movedBytes += itemSize
                    processedPaths.insert(item.path)
                    trashRecords.append(
                        TrashedItemRecord(
                            originalPath: item.path,
                            trashPath: resultingURL?.path,
                            name: item.name,
                            sizeBytes: itemSize,
                            category: .caches,
                            needsAdmin: false
                        )
                    )
                case .permanentDelete:
                    try fm.removeItem(at: targetURL)
                    movedCount += 1
                    movedBytes += itemSize
                    processedPaths.insert(item.path)
                }
            } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError {
                // File vanished concurrently → treat as success.
                movedCount += 1
                movedBytes += itemSize
                processedPaths.insert(item.path)
            } catch {
                failed.append(
                    CleanFailedEntry(
                        path: item.path,
                        displayPath: item.displayPath,
                        error: error.localizedDescription
                    )
                )
            }

            if postDelayMS > 0 && !state.isCancelled {
                sleepInterruptibly(milliseconds: postDelayMS, state: state)
            }

            let finishEvent = state.finishItem(
                completedCount: index + 1,
                addedBytes: itemSize,
                completedDisplayPath: item.displayPath,
                now: Date()
            )
            yieldProgress(finishEvent)
        }

        return CleanSelectionResult(
            movedCount: movedCount,
            movedBytes: movedBytes,
            skipped: skipped,
            failed: failed,
            mode: mode,
            trashRecords: trashRecords,
            processedPaths: processedPaths,
            wasCancelled: wasCancelled,
            usedFullMoleCleanShortcut: false,
            completedAt: Date()
        )
    }

    /// Extracts bundle identifier if path is under `~/Library/{Caches,Containers,HTTPStorages,WebKit,Logs}/<bundle>`
    /// or `~/Library/Saved Application State/<bundle>.savedState` and matches an entry in `runningBundleIDs`.
    public static func matchingRunningBundleID(
        for path: String,
        homeDirectory: String,
        runningBundleIDs: Set<String>
    ) -> String? {
        guard !runningBundleIDs.isEmpty else { return nil }
        guard path.hasPrefix(homeDirectory + "/") else { return nil }
        let rel = String(path.dropFirst(homeDirectory.count + 1))
        let comps = rel.split(separator: "/").map(String.init)
        guard comps.count >= 3, comps[0] == "Library" else { return nil }
        if comps[1] == "Caches"
            || comps[1] == "Containers"
            || comps[1] == "HTTPStorages"
            || comps[1] == "WebKit"
            || comps[1] == "Logs"
        {
            let candidate = comps[2].lowercased()
            if runningBundleIDs.contains(candidate) {
                return comps[2]
            }
        } else if comps[1] == "Saved Application State" {
            let raw = comps[2]
            let stripped = raw.hasSuffix(".savedState")
                ? String(raw.dropLast(".savedState".count))
                : raw
            if runningBundleIDs.contains(stripped.lowercased()) {
                return stripped
            }
        }
        return nil
    }

    /// Checks whether a path under `~/Library/Application Support/<App>/...` has a live Chromium/Electron
    /// `SingletonLock` symlink pointing to an active PID right before deletion.
    private static func isHeldByLiveApplicationSupportSingletonLock(
        path: String,
        homeDirectory: String
    ) -> Bool {
        let prefix = homeDirectory + "/Library/Application Support/"
        guard path.hasPrefix(prefix) else { return false }
        let rem = String(path.dropFirst(prefix.count))
        let comps = rem.split(separator: "/").map(String.init)
        guard let appFolder = comps.first, !appFolder.isEmpty else { return false }

        // Check both `<App>/SingletonLock` and `<App>/<Profile>/SingletonLock` (e.g. `Filo/production`).
        var lockDirs = [prefix + appFolder]
        if comps.count >= 2 {
            lockDirs.append(prefix + appFolder + "/" + comps[1])
        }
        for dir in lockDirs {
            let lockPath = dir + "/SingletonLock"
            var st = stat()
            guard lstat(lockPath, &st) == 0 else { continue }
            var buf = [CChar](repeating: 0, count: Int(PATH_MAX) + 1)
            let len = readlink(lockPath, &buf, Int(PATH_MAX))
            guard len > 0 else { return true } // unreadable lock fails closed
            let target = String(decoding: buf.prefix(len).map { UInt8(bitPattern: $0) }, as: UTF8.self)
            guard let dashIdx = target.lastIndex(of: "-") else { return true }
            let pidStr = String(target[target.index(after: dashIdx)...])
            guard let pid = Int32(pidStr), pid > 0 else { return true }
            if kill(pid, 0) == 0 || errno == EPERM {
                return true
            }
        }
        return false
    }

    private static func pruneAncestorCovered(items: [CleanPathItem]) -> [CleanPathItem] {
        var seen = Set<String>()
        var unique: [CleanPathItem] = []
        for item in items where !seen.contains(item.path) {
            seen.insert(item.path)
            unique.append(item)
        }
        // Sort shallower paths first so ancestors are registered before descendants.
        let sortedByDepth = unique.sorted { a, b in
            let da = a.path.split(separator: "/").count
            let db = b.path.split(separator: "/").count
            if da != db { return da < db }
            return a.path < b.path
        }
        var keptPaths = Set<String>()
        var result: [CleanPathItem] = []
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

// MARK: - Trash Restorer for Selective Cleanup

/// Restores items moved to Trash by `LiveCleanSelectionExecutor`, strictly validating destinations
/// against `CleanPathValidator` and never scanning `~/.Trash` or overwriting existing files.
public struct CleanTrashRestorer: Sendable {
    public init() {}

    public func restore(
        records: [TrashedItemRecord],
        validator: CleanPathValidator
    ) async -> TrashRestoreResult {
        await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            var restoredPaths: [String] = []
            var itemResults: [TrashRestoreItemResult] = []

            for record in records {
                guard let trashPath = record.trashPath, !trashPath.isEmpty else {
                    itemResults.append(
                        TrashRestoreItemResult(
                            originalPath: record.originalPath,
                            trashPath: nil,
                            name: record.name,
                            outcome: .skipped("未记录废纸篓路径，无法自动放回")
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

                var st = stat()
                guard lstat(trashPath, &st) == 0 else {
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

                var origStat = stat()
                if lstat(record.originalPath, &origStat) == 0 {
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
                            outcome: .failed("放回失败：\(error.localizedDescription)")
                        )
                    )
                }
            }

            return TrashRestoreResult(restoredPaths: restoredPaths, itemResults: itemResults)
        }.value
    }
}
