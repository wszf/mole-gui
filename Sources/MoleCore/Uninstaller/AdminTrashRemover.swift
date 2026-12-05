import Foundation

#if canImport(AppKit)
import AppKit
#endif

/// Protocol abstracting macOS-standard admin-authorized Trash removal (`NSWorkspace.recycle` / Finder AppleScript).
/// Never uses `sudo`, never stores or handles passwords, never runs `rm` / `removeItem`.
public protocol AdminTrashRemoving: Sendable {
    func moveToTrashWithAdminAuthorization(
        items: [RelatedFile],
        allowlist: UninstallPathAllowlist
    ) async -> TrashRemovalResult
}

/// Production admin-authorized Trash remover using macOS standard Finder/Workspace recycle paths:
/// 1. Primary path: `NSWorkspace.shared.recycle([URL])` (Finder moves the files to Trash and
///    triggers macOS's own system authentication sheet when root/admin ownership requires it).
/// 2. Fallback path (only on permission failure, NEVER after user cancellation): Finder via
///    `NSAppleScript` `tell application "Finder" to delete (POSIX file "<escaped>")`.
public struct LiveAdminTrashRemover: AdminTrashRemoving {
    public init() {}

    public func moveToTrashWithAdminAuthorization(
        items: [RelatedFile],
        allowlist: UninstallPathAllowlist
    ) async -> TrashRemovalResult {
        let fm = FileManager.default
        var eligible: [RelatedFile] = []
        var skipped: [TrashSkippedItem] = []
        var itemResults: [TrashItemResult] = []

        for item in items {
            if let refusal = Self.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: refusal))
                itemResults.append(
                    TrashItemResult(
                        path: item.path,
                        name: item.name,
                        needsAdmin: true,
                        outcome: .skipped(refusal),
                        sizeBytes: item.sizeBytes
                    )
                )
                continue
            }
            guard fm.fileExists(atPath: item.path) else {
                let reason = "文件已不存在，无需移除"
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                itemResults.append(
                    TrashItemResult(
                        path: item.path,
                        name: item.name,
                        needsAdmin: true,
                        outcome: .skipped(reason),
                        sizeBytes: item.sizeBytes
                    )
                )
                continue
            }
            eligible.append(item)
        }

        guard !eligible.isEmpty else {
            return TrashRemovalResult(
                trashedPaths: [],
                skipped: skipped,
                itemResults: itemResults,
                freedBytes: 0,
                wasAdminCancelled: false
            )
        }

        var trashedPaths: [String] = []
        var trashedRecords: [TrashedItemRecord] = []
        var freedBytes: Int64 = 0
        var wasCancelled = false

        #if canImport(AppKit)
        let urls = eligible.map { URL(fileURLWithPath: $0.path) }
        let recycleOutcome = await recycleViaWorkspace(urls: urls)

        if recycleOutcome.wasCancelled {
            wasCancelled = true
            for item in eligible {
                if let destPath = recycleOutcome.recycledMap[item.path] {
                    trashedPaths.append(item.path)
                    trashedRecords.append(
                        TrashedItemRecord(
                            originalPath: item.path,
                            trashPath: destPath,
                            name: item.name,
                            sizeBytes: item.sizeBytes,
                            category: item.category,
                            needsAdmin: true
                        )
                    )
                    freedBytes += item.sizeBytes
                    itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .trashed, sizeBytes: item.sizeBytes))
                } else {
                    skipped.append(TrashSkippedItem(path: item.path, reason: "已取消管理员授权"))
                    itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .cancelled, sizeBytes: item.sizeBytes))
                }
            }
            return TrashRemovalResult(
                trashedPaths: trashedPaths,
                trashedRecords: trashedRecords,
                skipped: skipped,
                itemResults: itemResults,
                freedBytes: freedBytes,
                wasAdminCancelled: true
            )
        }

        var remainingForFallback: [RelatedFile] = []
        for item in eligible {
            if let destPath = recycleOutcome.recycledMap[item.path] {
                trashedPaths.append(item.path)
                trashedRecords.append(
                    TrashedItemRecord(
                        originalPath: item.path,
                        trashPath: destPath,
                        name: item.name,
                        sizeBytes: item.sizeBytes,
                        category: item.category,
                        needsAdmin: true
                    )
                )
                freedBytes += item.sizeBytes
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .trashed, sizeBytes: item.sizeBytes))
            } else if !fm.fileExists(atPath: item.path) {
                trashedPaths.append(item.path)
                trashedRecords.append(
                    TrashedItemRecord(
                        originalPath: item.path,
                        trashPath: nil,
                        name: item.name,
                        sizeBytes: item.sizeBytes,
                        category: item.category,
                        needsAdmin: true
                    )
                )
                freedBytes += item.sizeBytes
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .trashed, sizeBytes: item.sizeBytes))
            } else if recycleOutcome.isPermissionError {
                remainingForFallback.append(item)
            } else {
                let reason = recycleOutcome.errorMessage ?? "移至废纸篓失败"
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .failed(reason), sizeBytes: item.sizeBytes))
            }
        }

        // Fallback to Finder AppleScript ONLY if NSWorkspace.recycle failed with a permission error (never after cancel).
        if !remainingForFallback.isEmpty && !wasCancelled {
            for (idx, item) in remainingForFallback.enumerated() {
                if wasCancelled {
                    skipped.append(TrashSkippedItem(path: item.path, reason: "已取消管理员授权"))
                    itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .cancelled, sizeBytes: item.sizeBytes))
                    continue
                }
                let scriptOutcome = await deleteViaFinderAppleScript(path: item.path)
                switch scriptOutcome {
                case .trashed(let destPath):
                    trashedPaths.append(item.path)
                    trashedRecords.append(
                        TrashedItemRecord(
                            originalPath: item.path,
                            trashPath: destPath,
                            name: item.name,
                            sizeBytes: item.sizeBytes,
                            category: item.category,
                            needsAdmin: true
                        )
                    )
                    freedBytes += item.sizeBytes
                    itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .trashed, sizeBytes: item.sizeBytes))
                case .cancelled:
                    wasCancelled = true
                    skipped.append(TrashSkippedItem(path: item.path, reason: "已取消管理员授权"))
                    itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .cancelled, sizeBytes: item.sizeBytes))
                    // Mark any remaining items cancelled without re-prompting.
                    for rest in remainingForFallback.dropFirst(idx + 1) {
                        skipped.append(TrashSkippedItem(path: rest.path, reason: "已取消管理员授权"))
                        itemResults.append(TrashItemResult(path: rest.path, name: rest.name, needsAdmin: true, outcome: .cancelled, sizeBytes: rest.sizeBytes))
                    }
                    return TrashRemovalResult(
                        trashedPaths: trashedPaths,
                        trashedRecords: trashedRecords,
                        skipped: skipped,
                        itemResults: itemResults,
                        freedBytes: freedBytes,
                        wasAdminCancelled: true
                    )
                case .failed(let message):
                    skipped.append(TrashSkippedItem(path: item.path, reason: message))
                    itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .failed(message), sizeBytes: item.sizeBytes))
                }
            }
        }
        #else
        for item in eligible {
            let reason = "当前平台不支持管理员授权移至废纸篓"
            skipped.append(TrashSkippedItem(path: item.path, reason: reason))
            itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .failed(reason), sizeBytes: item.sizeBytes))
        }
        #endif

        return TrashRemovalResult(
            trashedPaths: trashedPaths,
            trashedRecords: trashedRecords,
            skipped: skipped,
            itemResults: itemResults,
            freedBytes: freedBytes,
            wasAdminCancelled: wasCancelled
        )
    }

    // MARK: - Strict Preflight Safety Guards

    /// Pure preflight validation for admin-capable Trash removal.
    /// Enforces allowlist, `/Volumes` refusal, Apple/system protection (even if forced!),
    /// and restricts admin removal strictly to `/Applications/*.app` and allowlisted system-domain paths.
    public static func preflightRefusalReason(
        for item: RelatedFile,
        allowlist: UninstallPathAllowlist
    ) -> String? {
        if item.isProtected {
            return item.protectionReason ?? "受保护项目，禁止移除"
        }
        if PathSafety.isExternalVolume(item.path) {
            return "外接磁盘 /Volumes 严格只读，禁止移除"
        }
        if let allowReason = allowlist.validationFailureReason(for: item.path) {
            return allowReason
        }

        // Re-check SystemAppProtection independently (both path & bundle ID / filename) so Apple/system items are ALWAYS refused.
        let inferredBundleID = readBundleIDIfBundle(at: item.path) ?? inferBundleIDFromName(item.name)
        let protection = SystemAppProtection.assess(
            path: item.path,
            bundleIdentifier: inferredBundleID,
            rootPrefix: allowlist.rootPrefix
        )
        if protection.isProtected {
            return protection.reason ?? "系统/Apple 项目受保护，禁止移除"
        }

        // Verify item sits inside an explicitly permitted admin-capable root:
        // `/Applications` (only `.app` bundles) or `/Library/...` or `/private/var/db/receipts`
        // (or user-domain allowlisted roots if user owns a read-only file).
        let normalized = UninstallPathAllowlist.normalize(item.path)
        let appsRoot = allowlist.applyRootPrefix("/Applications")
        if normalized.hasPrefix(appsRoot + "/") {
            guard normalized.lowercased().hasSuffix(".app") else {
                return "管理员移除仅允许作用于 /Applications 下的 .app 应用本体"
            }
        }

        return nil
    }

    /// Safely escapes a POSIX path for inclusion inside an AppleScript double-quoted string literal.
    public static func escapeForAppleScriptString(_ rawPath: String) -> String {
        rawPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
    }

    /// Detects standard macOS user-cancellation errors from NSWorkspace.recycle or AppleScript.
    public static func isUserCancelledError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError {
            return true
        }
        if error.domain == NSOSStatusErrorDomain && error.code == -128 {
            return true
        }
        let desc = error.localizedDescription.lowercased()
        if desc.contains("user canceled") || desc.contains("user cancelled") || desc.contains("用户已取消") {
            return true
        }
        return false
    }

    // MARK: - Private Execution Helpers

    #if canImport(AppKit)
    private struct WorkspaceRecycleOutcome: Sendable {
        let recycledMap: [String: String]
        let wasCancelled: Bool
        let isPermissionError: Bool
        let errorMessage: String?
    }

    private func recycleViaWorkspace(urls: [URL]) async -> WorkspaceRecycleOutcome {
        await withCheckedContinuation { continuation in
            NSWorkspace.shared.recycle(urls) { newURLs, error in
                var map: [String: String] = [:]
                for (orig, dest) in newURLs {
                    map[UninstallPathAllowlist.normalize(orig.path)] = UninstallPathAllowlist.normalize(dest.path)
                }
                if let nsError = error as NSError? {
                    let cancelled = Self.isUserCancelledError(nsError)
                    let isPerm = (nsError.domain == NSCocoaErrorDomain && (nsError.code == NSFileWriteNoPermissionError || nsError.code == NSFileReadNoPermissionError))
                        || (nsError.domain == NSPOSIXErrorDomain && (nsError.code == Int(EACCES) || nsError.code == Int(EPERM)))
                        || (nsError.domain == NSOSStatusErrorDomain && (nsError.code == -5000 || nsError.code == -54))
                    continuation.resume(
                        returning: WorkspaceRecycleOutcome(
                            recycledMap: map,
                            wasCancelled: cancelled,
                            isPermissionError: !cancelled && isPerm,
                            errorMessage: nsError.localizedDescription
                        )
                    )
                } else {
                    continuation.resume(
                        returning: WorkspaceRecycleOutcome(
                            recycledMap: map,
                            wasCancelled: false,
                            isPermissionError: false,
                            errorMessage: nil
                        )
                    )
                }
            }
        }
    }

    private enum AppleScriptOutcome: Sendable {
        case trashed(String?)
        case cancelled
        case failed(String)
    }

    private func deleteViaFinderAppleScript(path: String) async -> AppleScriptOutcome {
        let escaped = Self.escapeForAppleScriptString(path)
        let source = """
        tell application "Finder"
            set deletedItem to delete (POSIX file "\(escaped)" as alias)
            try
                return POSIX path of (deletedItem as alias)
            on error
                return ""
            end try
        end tell
        """
        return await MainActor.run {
            guard let script = NSAppleScript(source: source) else {
                return .failed("无法构建访达移至废纸篓脚本")
            }
            var errorInfo: NSDictionary?
            let descriptor = script.executeAndReturnError(&errorInfo)
            if let errorInfo {
                let code = (errorInfo[NSAppleScript.errorNumber] as? Int) ?? 0
                let msg = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "访达移至废纸篓失败"
                if code == -128 || msg.lowercased().contains("canceled") || msg.lowercased().contains("cancelled") {
                    return .cancelled
                }
                return .failed("访达授权移至废纸篓失败（错误码 \(code)）：\(msg)")
            }
            let dest = descriptor.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
            return .trashed((dest?.isEmpty == false) ? dest : nil)
        }
    }
    #endif

    private static func readBundleIDIfBundle(at path: String) -> String? {
        let url = URL(fileURLWithPath: path)
        let plistCandidates = [
            url.appendingPathComponent("Contents/Info.plist"),
            url.appendingPathComponent("Info.plist"),
        ]
        for plistURL in plistCandidates {
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let bid = dict["CFBundleIdentifier"] as? String,
                  !bid.isEmpty else {
                continue
            }
            return bid
        }
        return nil
    }

    private static func inferBundleIDFromName(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasPrefix("com.apple.") || lower.hasPrefix("com.wszf.molegui") || lower.hasPrefix("com.tw93.moleapp") {
            return lower
        }
        return ""
    }
}

// MARK: - Composite Trash Coordinator (User-writable first, then Admin-authorized)

public final class TrashExecutionHandle: @unchecked Sendable {
    public let progressStream: AsyncStream<CleanExecutionProgress>
    public let resultTask: Task<TrashRemovalResult, Never>
    private let cancelHandler: @Sendable () -> Void

    public init(
        progressStream: AsyncStream<CleanExecutionProgress>,
        resultTask: Task<TrashRemovalResult, Never>,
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

private final class LockedTrashProgressState: @unchecked Sendable {
    private let lock = NSLock()
    private let startedAt: Date
    private let total: Int
    private let totalBytes: Int64
    private let homeDirectory: String

    private var _isCancelled = false
    private var _isFinished = false
    private var _completed = 0
    private var _processedBytes: Int64 = 0
    private var _currentPath = ""
    private var _currentDisplayName = ""
    private var _currentItemBytes: Int64?
    private var _phaseLabel = "正在移至废纸篓（可恢复）"
    private var _currentItemStartedAt: Date?
    private var _recentPaths: [String] = []

    init(startedAt: Date, total: Int, totalBytes: Int64, homeDirectory: String) {
        self.startedAt = startedAt
        self.total = max(0, total)
        self.totalBytes = max(0, totalBytes)
        self.homeDirectory = homeDirectory
    }

    var isCancelled: Bool { lock.withLock { _isCancelled } }
    func markCancelled() { lock.withLock { _isCancelled = true } }
    func markFinished() { lock.withLock { _isFinished = true } }

    func abbreviate(_ path: String) -> String {
        if path == homeDirectory { return "~" }
        if path.hasPrefix(homeDirectory + "/") {
            return "~" + String(path.dropFirst(homeDirectory.count))
        }
        return path
    }

    func beginItem(_ item: RelatedFile, phase: String, now: Date) -> CleanExecutionProgress {
        let display = abbreviate(item.path)
        return lock.withLock {
            _phaseLabel = phase
            _currentPath = display
            _currentDisplayName = item.name
            _currentItemBytes = item.sizeBytes
            _currentItemStartedAt = now
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func finishItem(_ item: RelatedFile, now: Date) -> CleanExecutionProgress {
        let display = abbreviate(item.path)
        return lock.withLock {
            _completed += 1
            _processedBytes += max(0, item.sizeBytes)
            _recentPaths.append(display)
            if _recentPaths.count > 6 { _recentPaths.removeFirst() }
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func updatePhase(path: String, displayName: String, phase: String, now: Date) -> CleanExecutionProgress {
        return lock.withLock {
            _phaseLabel = phase
            _currentPath = abbreviate(path)
            _currentDisplayName = displayName
            _currentItemBytes = nil
            _currentItemStartedAt = now
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func finishBatch(completed: Int, addedBytes: Int64, paths: [String], now: Date) -> CleanExecutionProgress {
        return lock.withLock {
            _completed = max(_completed, completed)
            _processedBytes += max(0, addedBytes)
            for p in paths {
                _recentPaths.append(abbreviate(p))
                if _recentPaths.count > 6 { _recentPaths.removeFirst() }
            }
            return makeSnapshotLocked(now: now, isHeartbeat: false)
        }
    }

    func heartbeat(now: Date) -> CleanExecutionProgress? {
        lock.withLock {
            guard !_isFinished, total > 0, _currentItemStartedAt != nil else { return nil }
            return makeSnapshotLocked(now: now, isHeartbeat: true)
        }
    }

    private func makeSnapshotLocked(now: Date, isHeartbeat: Bool) -> CleanExecutionProgress {
        CleanExecutionProgress(
            completed: _completed,
            total: total,
            processedBytes: _processedBytes,
            totalBytes: totalBytes,
            currentPath: _currentPath,
            currentDisplayName: _currentDisplayName,
            currentItemBytes: _currentItemBytes,
            currentSection: nil,
            phaseLabel: _phaseLabel,
            elapsed: now.timeIntervalSince(startedAt),
            currentItemStartedAt: _currentItemStartedAt,
            isHeartbeat: isHeartbeat,
            isIndeterminate: false,
            recentCompletedPaths: _recentPaths
        )
    }
}

public struct CompositeTrashCoordinator: Sendable {
    private let userRemover: TrashRemoving
    private let adminRemover: AdminTrashRemoving

    public init(
        userRemover: TrashRemoving = LiveTrashRemover(),
        adminRemover: AdminTrashRemoving = LiveAdminTrashRemover()
    ) {
        self.userRemover = userRemover
        self.adminRemover = adminRemover
    }

    /// Executes user-writable items first via `userRemover`, then any explicitly selected
    /// admin-required items via `adminRemover`, merging per-item outcomes into a unified result.
    public func moveToTrash(
        items: [RelatedFile],
        allowlist: UninstallPathAllowlist
    ) async -> TrashRemovalResult {
        let handle = startMoveToTrash(items: items, allowlist: allowlist, heartbeatIntervalMilliseconds: 0)
        return await handle.resultTask.value
    }

    /// Streaming off-MainActor Trash removal with live per-item progress, 5 Hz heartbeat,
    /// and cooperative cancellation between items.
    public func startMoveToTrash(
        items: [RelatedFile],
        allowlist: UninstallPathAllowlist,
        heartbeatIntervalMilliseconds: Int = 200
    ) -> TrashExecutionHandle {
        let (stream, continuation) = AsyncStream<CleanExecutionProgress>.makeStream(bufferingPolicy: .unbounded)
        let totalBytes = items.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        let state = LockedTrashProgressState(
            startedAt: Date(),
            total: items.count,
            totalBytes: totalBytes,
            homeDirectory: allowlist.homeDirectory
        )
        let userRemover = self.userRemover
        let adminRemover = self.adminRemover

        let task = Task.detached(priority: .userInitiated) {
            var heartbeatTimer: DispatchSourceTimer?
            if heartbeatIntervalMilliseconds > 0 && !items.isEmpty {
                let timerQueue = DispatchQueue(
                    label: "com.wszf.MoleGUI.UninstallHeartbeat.\(UUID().uuidString)",
                    qos: .utility
                )
                let timer = DispatchSource.makeTimerSource(queue: timerQueue)
                let interval = DispatchTimeInterval.milliseconds(heartbeatIntervalMilliseconds)
                timer.schedule(deadline: .now() + interval, repeating: interval, leeway: .milliseconds(25))
                timer.setEventHandler {
                    if let snap = state.heartbeat(now: Date()) {
                        continuation.yield(snap)
                    }
                }
                timer.resume()
                heartbeatTimer = timer
            }
            defer {
                state.markFinished()
                heartbeatTimer?.cancel()
                heartbeatTimer = nil
                continuation.finish()
            }

            let userItems = items.filter { !$0.needsAdmin }
            let adminItems = items.filter { $0.needsAdmin }

            var trashedPaths: [String] = []
            var trashedRecords: [TrashedItemRecord] = []
            var skipped: [TrashSkippedItem] = []
            var itemResults: [TrashItemResult] = []
            var freedBytes: Int64 = 0
            var wasAdminCancelled = false

            if !userItems.isEmpty && !state.isCancelled {
                if userRemover is LiveTrashRemover {
                    let userResult = await withCheckedContinuation { (cont: CheckedContinuation<TrashRemovalResult, Never>) in
                        let queue = DispatchQueue(
                            label: "com.wszf.MoleGUI.UninstallUserTrash.\(UUID().uuidString)",
                            qos: .userInitiated
                        )
                        queue.async {
                            let res = LiveTrashRemover.moveToTrashSynchronously(
                                items: userItems,
                                allowlist: allowlist,
                                shouldCancel: { state.isCancelled },
                                onItemStarted: { _, item in
                                    continuation.yield(state.beginItem(item, phase: "正在移至废纸篓（可恢复）", now: Date()))
                                },
                                onItemFinished: { _, item in
                                    continuation.yield(state.finishItem(item, now: Date()))
                                }
                            )
                            cont.resume(returning: res)
                        }
                    }
                    trashedPaths.append(contentsOf: userResult.trashedPaths)
                    trashedRecords.append(contentsOf: userResult.trashedRecords)
                    skipped.append(contentsOf: userResult.skipped)
                    itemResults.append(contentsOf: Self.normalizedItemResults(from: userResult, sourceItems: userItems))
                    freedBytes += userResult.freedBytes
                } else {
                    // Injected mock/custom remover (e.g. unit tests)
                    if let first = userItems.first {
                        continuation.yield(state.beginItem(first, phase: "正在移至废纸篓（可恢复）", now: Date()))
                    }
                    let userResult = await userRemover.moveToTrash(items: userItems, allowlist: allowlist)
                    trashedPaths.append(contentsOf: userResult.trashedPaths)
                    trashedRecords.append(contentsOf: userResult.trashedRecords)
                    skipped.append(contentsOf: userResult.skipped)
                    itemResults.append(contentsOf: Self.normalizedItemResults(from: userResult, sourceItems: userItems))
                    freedBytes += userResult.freedBytes
                    let batchBytes = userItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
                    continuation.yield(
                        state.finishBatch(
                            completed: userItems.count,
                            addedBytes: batchBytes,
                            paths: userItems.map(\.path),
                            now: Date()
                        )
                    )
                }
            }

            if !adminItems.isEmpty && !state.isCancelled {
                let firstPath = adminItems.first?.path ?? ""
                let firstName = adminItems.first?.name ?? "管理员授权项目"
                continuation.yield(
                    state.updatePhase(
                        path: firstPath,
                        displayName: firstName,
                        phase: "等待系统管理员授权移至废纸篓…",
                        now: Date()
                    )
                )
                let adminResult = await adminRemover.moveToTrashWithAdminAuthorization(items: adminItems, allowlist: allowlist)
                trashedPaths.append(contentsOf: adminResult.trashedPaths)
                trashedRecords.append(contentsOf: adminResult.trashedRecords)
                skipped.append(contentsOf: adminResult.skipped)
                itemResults.append(contentsOf: Self.normalizedItemResults(from: adminResult, sourceItems: adminItems))
                freedBytes += adminResult.freedBytes
                wasAdminCancelled = adminResult.wasAdminCancelled
                let adminBytes = adminItems.reduce(Int64(0)) { $0 + $1.sizeBytes }
                continuation.yield(
                    state.finishBatch(
                        completed: items.count,
                        addedBytes: adminBytes,
                        paths: adminItems.map(\.path),
                        now: Date()
                    )
                )
            }

            return TrashRemovalResult(
                trashedPaths: trashedPaths,
                trashedRecords: trashedRecords,
                skipped: skipped,
                itemResults: itemResults,
                freedBytes: freedBytes,
                wasAdminCancelled: wasAdminCancelled,
                trashedAt: Date()
            )
        }

        return TrashExecutionHandle(
            progressStream: stream,
            resultTask: task,
            onCancel: {
                state.markCancelled()
            }
        )
    }

    private static func normalizedItemResults(from result: TrashRemovalResult, sourceItems: [RelatedFile]) -> [TrashItemResult] {
        if !result.itemResults.isEmpty {
            return result.itemResults
        }
        let trashedSet = Set(result.trashedPaths)
        let skippedMap = Dictionary(uniqueKeysWithValues: result.skipped.map { ($0.path, $0.reason) })
        return sourceItems.map { item in
            if trashedSet.contains(item.path) {
                return TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .trashed, sizeBytes: item.sizeBytes)
            }
            if let reason = skippedMap[item.path] {
                let outcome: TrashItemOutcome = result.wasAdminCancelled && reason.contains("取消") ? .cancelled : .skipped(reason)
                return TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: outcome, sizeBytes: item.sizeBytes)
            }
            return TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .skipped("未处理"), sizeBytes: item.sizeBytes)
        }
    }
}
