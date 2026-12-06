import Darwin
import Foundation

#if canImport(AppKit)
import AppKit
#endif

// MARK: - Trash Summary & Empty Result Models (Stage p13)

/// Read-only summary of the user's Trash contents shown in the Empty Trash confirmation sheet.
public struct TrashSummary: Sendable, Equatable {
    public let itemCount: Int?
    public let totalBytes: Int64?
    public let isApproximate: Bool
    public let accessDenied: Bool
    public let trashDirectoryPath: String

    public init(
        itemCount: Int?,
        totalBytes: Int64?,
        isApproximate: Bool = false,
        accessDenied: Bool = false,
        trashDirectoryPath: String = LiveTrashEmptier.defaultTrashDirectory().path
    ) {
        self.itemCount = itemCount.map { max(0, $0) }
        self.totalBytes = totalBytes.map { max(0, $0) }
        self.isApproximate = isApproximate
        self.accessDenied = accessDenied
        self.trashDirectoryPath = trashDirectoryPath
    }

    public var isEmptyKnown: Bool {
        !accessDenied && itemCount == 0
    }

    public var sizeDisplay: String {
        if let totalBytes {
            if totalBytes == 0 && isEmptyKnown {
                return "0 B"
            }
            let formatted = ByteSizeParser.formatDecimal(totalBytes)
            return isApproximate ? "约 \(formatted)" : formatted
        }
        return accessDenied ? "未知（无读取权限）" : "未知"
    }

    public var itemCountDisplay: String {
        if let itemCount {
            return "\(itemCount) 项"
        }
        return accessDenied ? "无法统计（未授完全磁盘访问权限）" : "未知"
    }
}

/// Per-item error recorded when emptying the Trash encounters a locked or protected entry.
public struct TrashEmptyFailure: Identifiable, Sendable, Equatable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let reason: String

    public init(path: String, name: String? = nil, reason: String) {
        self.path = path
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
        self.reason = reason
    }
}

/// Outcome of an explicit, user-confirmed Empty Trash operation.
public struct TrashEmptyResult: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let removedCount: Int?
    public let freedBytes: Int64?
    public let failures: [TrashEmptyFailure]
    public let accessDenied: Bool
    public let wasCancelled: Bool
    public let usedFinderAppleScript: Bool
    public let errorMessage: String?
    public let completedAt: Date

    public init(
        id: UUID = UUID(),
        removedCount: Int? = nil,
        freedBytes: Int64? = nil,
        failures: [TrashEmptyFailure] = [],
        accessDenied: Bool = false,
        wasCancelled: Bool = false,
        usedFinderAppleScript: Bool = false,
        errorMessage: String? = nil,
        completedAt: Date = Date()
    ) {
        self.id = id
        self.removedCount = removedCount.map { max(0, $0) }
        self.freedBytes = freedBytes.map { max(0, $0) }
        self.failures = failures
        self.accessDenied = accessDenied
        self.wasCancelled = wasCancelled
        self.usedFinderAppleScript = usedFinderAppleScript
        self.errorMessage = errorMessage
        self.completedAt = completedAt
    }

    public var isFullSuccess: Bool {
        failures.isEmpty && !accessDenied && !wasCancelled && errorMessage == nil
    }

    public var isPartialSuccess: Bool {
        !failures.isEmpty && ((removedCount ?? 0) > 0 || (freedBytes ?? 0) > 0)
    }

    public var freedBytesDisplay: String? {
        guard let freedBytes, freedBytes > 0 else { return nil }
        return ByteSizeParser.formatDecimal(freedBytes)
    }

    /// Concise Chinese status message for Toast / feedback banners.
    public var summaryToastMessage: String {
        if wasCancelled {
            return "已取消清空废纸篓"
        }
        if accessDenied {
            return errorMessage ?? "无法清空废纸篓：缺少「完全磁盘访问权限」或访达自动化权限，请前往系统设置授权或在访达中手动清空。"
        }
        if let errorMessage, failures.isEmpty, (removedCount ?? 0) == 0 {
            return errorMessage
        }
        if !failures.isEmpty {
            if let count = removedCount, count > 0 {
                if let size = freedBytesDisplay {
                    return "废纸篓已部分清空：移除 \(count) 项（释放 \(size)），另有 \(failures.count) 项未能删除"
                }
                return "废纸篓已部分清空：移除 \(count) 项，另有 \(failures.count) 项未能删除"
            }
            return "清空废纸篓遇到 \(failures.count) 项失败（可能被占用或已锁定）"
        }
        if let count = removedCount {
            if count == 0 {
                return "废纸篓已为空"
            }
            if let size = freedBytesDisplay {
                return "已清空废纸篓：永久移除 \(count) 项，释放 \(size)"
            }
            return "已清空废纸篓：永久移除 \(count) 项"
        }
        if let size = freedBytesDisplay {
            return "已清空废纸篓，预计释放 \(size)"
        }
        return "已清空废纸篓"
    }
}

// MARK: - TrashEmptying Protocol

/// Protocol abstracting Trash inspection and user-confirmed Empty Trash execution.
/// Production uses `LiveTrashEmptier`; tests inject `MockTrashEmptier` or a temp-directory `LiveTrashEmptier`.
public protocol TrashEmptying: Sendable {
    func inspectTrash(fallbackStatusBytes: Int64?, fallbackIsApprox: Bool) async -> TrashSummary
    func emptyTrash() async -> TrashEmptyResult
}

public extension TrashEmptying {
    func inspectTrash() async -> TrashSummary {
        await inspectTrash(fallbackStatusBytes: nil, fallbackIsApprox: false)
    }
}

// MARK: - Live Trash Emptier

/// Production implementation of `TrashEmptying`.
/// - Inspects `~/.Trash` read-only off `@MainActor`; degrades gracefully when macOS Full Disk Access (FDA) denies reading `~/.Trash`.
/// - When targeting the real `~/.Trash`, prefers Finder `empty trash` via `NSAppleScript` (works even without FDA and refreshes Finder state),
///   falling back to per-entry `FileManager.removeItem` inside `~/.Trash` if Finder Automation is denied/unavailable.
/// - When configured with an isolated temp directory (unit tests), NEVER invokes Finder AppleScript and operates strictly inside `trashDirectory`.
public struct LiveTrashEmptier: TrashEmptying {
    public let trashDirectory: URL
    public let useFinderAppleScript: Bool
    private let homeDirectory: String

    public static func defaultTrashDirectory(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory, isDirectory: true)
            .appendingPathComponent(".Trash", isDirectory: true)
    }

    public init(
        trashDirectory: URL = LiveTrashEmptier.defaultTrashDirectory(),
        useFinderAppleScript: Bool? = nil,
        homeDirectory: String = NSHomeDirectory()
    ) {
        let standardized = trashDirectory.standardizedFileURL
        self.trashDirectory = standardized
        self.homeDirectory = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        if let explicit = useFinderAppleScript {
            self.useFinderAppleScript = explicit
        } else {
            let defaultPath = Self.defaultTrashDirectory(homeDirectory: self.homeDirectory).standardizedFileURL.path
            self.useFinderAppleScript = (standardized.path == defaultPath)
        }
    }

    // MARK: - Read-only Inspection

    public func inspectTrash(fallbackStatusBytes: Int64? = nil, fallbackIsApprox: Bool = false) async -> TrashSummary {
        let dirURL = self.trashDirectory
        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(
                label: "com.wszf.MoleGUI.TrashInspect.\(UUID().uuidString)",
                qos: .userInitiated
            )
            queue.async {
                let summary = Self.inspectDirectorySynchronously(
                    dirURL,
                    fallbackStatusBytes: fallbackStatusBytes,
                    fallbackIsApprox: fallbackIsApprox
                )
                continuation.resume(returning: summary)
            }
        }
    }

    // MARK: - User-confirmed Empty Trash Execution

    public func emptyTrash() async -> TrashEmptyResult {
        if let safetyFailure = Self.validateTrashDirectoryTarget(trashDirectory, homeDirectory: homeDirectory) {
            return TrashEmptyResult(
                removedCount: 0,
                freedBytes: 0,
                failures: [],
                accessDenied: false,
                wasCancelled: false,
                usedFinderAppleScript: false,
                errorMessage: safetyFailure
            )
        }

        // Pre-inspect for accurate before/after accounting (non-fatal if FDA denies direct read).
        let preSummary = await inspectTrash(fallbackStatusBytes: nil, fallbackIsApprox: false)

        if useFinderAppleScript {
            #if canImport(AppKit)
            let finderOutcome = await emptyViaFinderAppleScript()
            switch finderOutcome {
            case .succeeded:
                // Re-inspect if readable to detect any locked items Finder skipped.
                let postSummary = await inspectTrash(fallbackStatusBytes: nil, fallbackIsApprox: false)
                if !preSummary.accessDenied && !postSummary.accessDenied {
                    let remainingEntries = await listRemainingTopLevelEntries(in: trashDirectory)
                    let failures = remainingEntries.map { url in
                        TrashEmptyFailure(
                            path: url.path,
                            name: url.lastPathComponent,
                            reason: "文件可能处于锁定或使用中，访达未能移除"
                        )
                    }
                    let removedCount = max(0, (preSummary.itemCount ?? 0) - (postSummary.itemCount ?? 0))
                    let freedBytes = max(Int64(0), (preSummary.totalBytes ?? 0) - (postSummary.totalBytes ?? 0))
                    return TrashEmptyResult(
                        removedCount: removedCount,
                        freedBytes: freedBytes,
                        failures: failures,
                        accessDenied: false,
                        wasCancelled: false,
                        usedFinderAppleScript: true,
                        errorMessage: nil
                    )
                }
                // FDA denied direct enumeration, but Finder succeeded.
                return TrashEmptyResult(
                    removedCount: preSummary.itemCount,
                    freedBytes: preSummary.totalBytes,
                    failures: [],
                    accessDenied: false,
                    wasCancelled: false,
                    usedFinderAppleScript: true,
                    errorMessage: nil
                )

            case .cancelled:
                return TrashEmptyResult(
                    removedCount: 0,
                    freedBytes: 0,
                    failures: [],
                    accessDenied: false,
                    wasCancelled: true,
                    usedFinderAppleScript: true,
                    errorMessage: nil
                )

            case .failed(let finderError, let isAutomationDenied):
                // Fallback to FileManager enumeration if ~/.Trash is directly readable.
                if !preSummary.accessDenied {
                    let fallback = await emptyViaFileManager(in: trashDirectory)
                    if !fallback.accessDenied {
                        return fallback
                    }
                }
                return TrashEmptyResult(
                    removedCount: 0,
                    freedBytes: 0,
                    failures: [],
                    accessDenied: isAutomationDenied || preSummary.accessDenied,
                    wasCancelled: false,
                    usedFinderAppleScript: true,
                    errorMessage: isAutomationDenied
                        ? "无法通过访达清空废纸篓（未授予自动化权限，且缺少「完全磁盘访问权限」），请在系统设置中授权或在访达中清空。"
                        : "清空废纸篓失败：\(finderError)"
                )
            }
            #else
            return await emptyViaFileManager(in: trashDirectory)
            #endif
        }

        return await emptyViaFileManager(in: trashDirectory)
    }

    // MARK: - Safety Guard

    /// Defense-in-depth validation ensuring `trashDirectory` is never a system root, home root, or `/Volumes/*`.
    public static func validateTrashDirectoryTarget(_ dirURL: URL, homeDirectory: String = NSHomeDirectory()) -> String? {
        let path = CleanPathValidator.standardizeAbsolute(dirURL.standardizedFileURL.path) ?? dirURL.path
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory

        if path.isEmpty || path == "/" || path == normHome {
            return "安全校验拒绝：废纸篓目录路径无效（\(path)）"
        }
        if PathSafety.isExternalVolume(path) {
            return "安全校验拒绝：禁止对外接磁盘 /Volumes 执行清空操作"
        }
        let forbiddenPrefixes = ["/System", "/usr", "/bin", "/sbin", "/etc", "/private/etc", "/Library", "/Applications"]
        for prefix in forbiddenPrefixes {
            if path == prefix || path.hasPrefix(prefix + "/") {
                return "安全校验拒绝：目标目录位于系统保护区域（\(prefix)）"
            }
        }
        if path == "/Users" {
            return "安全校验拒绝：废纸篓目录路径无效"
        }
        return nil
    }

    // MARK: - Internal FileManager Helpers

    private static func isPermissionError(_ error: Error) -> Bool {
        let nsError = error as NSError
        if nsError.domain == NSCocoaErrorDomain {
            if nsError.code == NSFileReadNoPermissionError || nsError.code == NSFileWriteNoPermissionError {
                return true
            }
        }
        if nsError.domain == NSPOSIXErrorDomain {
            if nsError.code == Int(EACCES) || nsError.code == Int(EPERM) {
                return true
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }

    private static func inspectDirectorySynchronously(
        _ dirURL: URL,
        fallbackStatusBytes: Int64?,
        fallbackIsApprox: Bool
    ) -> TrashSummary {
        let fm = FileManager()
        let path = dirURL.standardizedFileURL.path

        var isDir: ObjCBool = false
        if !fm.fileExists(atPath: path, isDirectory: &isDir) {
            // Check lstat/errno to distinguish EACCES/EPERM from genuinely nonexistent.
            var st = stat()
            if lstat(path, &st) != 0 && (errno == EACCES || errno == EPERM) {
                return TrashSummary(
                    itemCount: nil,
                    totalBytes: fallbackStatusBytes,
                    isApproximate: true,
                    accessDenied: true,
                    trashDirectoryPath: path
                )
            }
            return TrashSummary(
                itemCount: 0,
                totalBytes: 0,
                isApproximate: false,
                accessDenied: false,
                trashDirectoryPath: path
            )
        }

        do {
            let entries = try fm.contentsOfDirectory(
                at: dirURL,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileSizeKey],
                options: []
            )
            let visibleEntries = entries.filter { $0.lastPathComponent != ".DS_Store" }
            var totalBytes: Int64 = 0
            for entry in visibleEntries {
                totalBytes += measureEntrySize(entry, fileManager: fm)
            }
            return TrashSummary(
                itemCount: visibleEntries.count,
                totalBytes: totalBytes,
                isApproximate: false,
                accessDenied: false,
                trashDirectoryPath: path
            )
        } catch {
            if isPermissionError(error) {
                return TrashSummary(
                    itemCount: nil,
                    totalBytes: fallbackStatusBytes,
                    isApproximate: fallbackStatusBytes != nil ? true : fallbackIsApprox,
                    accessDenied: true,
                    trashDirectoryPath: path
                )
            }
            return TrashSummary(
                itemCount: nil,
                totalBytes: fallbackStatusBytes,
                isApproximate: true,
                accessDenied: false,
                trashDirectoryPath: path
            )
        }
    }

    /// Computes bytes for a single file, symlink (without following), or directory tree.
    private static func measureEntrySize(_ url: URL, fileManager fm: FileManager) -> Int64 {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { return 0 }
        let fileType = st.st_mode & S_IFMT
        if fileType == S_IFLNK {
            return Int64(max(0, st.st_size))
        }
        if fileType != S_IFDIR {
            let allocated = Int64(st.st_blocks) * 512
            return allocated > 0 ? allocated : Int64(max(0, st.st_size))
        }

        // Directory: sum non-symlink descendants without descending into symlinks.
        var total: Int64 = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey],
            options: [],
            errorHandler: { _, _ in true }
        ) else {
            return 0
        }
        for case let childURL as URL in enumerator {
            guard let values = try? childURL.resourceValues(
                forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .totalFileAllocatedSizeKey, .fileSizeKey]
            ) else {
                continue
            }
            if values.isSymbolicLink == true {
                continue
            }
            if values.isRegularFile == true {
                if let alloc = values.totalFileAllocatedSize, alloc > 0 {
                    total += Int64(alloc)
                } else if let logical = values.fileSize, logical > 0 {
                    total += Int64(logical)
                }
            }
        }
        return total
    }

    private func listRemainingTopLevelEntries(in dirURL: URL) async -> [URL] {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "com.wszf.MoleGUI.TrashList.\(UUID().uuidString)", qos: .utility)
            queue.async {
                let fm = FileManager()
                let entries = (try? fm.contentsOfDirectory(at: dirURL, includingPropertiesForKeys: nil, options: [])) ?? []
                continuation.resume(returning: entries.filter { $0.lastPathComponent != ".DS_Store" })
            }
        }
    }

    private func emptyViaFileManager(in dirURL: URL) async -> TrashEmptyResult {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(
                label: "com.wszf.MoleGUI.TrashEmptyWorker.\(UUID().uuidString)",
                qos: .userInitiated
            )
            queue.async {
                let fm = FileManager()
                let standardizedDir = dirURL.standardizedFileURL.path
                let entries: [URL]
                do {
                    entries = try fm.contentsOfDirectory(
                        at: dirURL,
                        includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                        options: []
                    )
                } catch {
                    if Self.isPermissionError(error) {
                        continuation.resume(
                            returning: TrashEmptyResult(
                                removedCount: 0,
                                freedBytes: 0,
                                failures: [],
                                accessDenied: true,
                                wasCancelled: false,
                                usedFinderAppleScript: false,
                                errorMessage: "无法读取废纸篓目录（需要授予「完全磁盘访问权限」或在访达中清空）。"
                            )
                        )
                    } else {
                        continuation.resume(
                            returning: TrashEmptyResult(
                                removedCount: 0,
                                freedBytes: 0,
                                failures: [],
                                accessDenied: false,
                                wasCancelled: false,
                                usedFinderAppleScript: false,
                                errorMessage: "读取废纸篓内容失败：\(error.localizedDescription)"
                            )
                        )
                    }
                    return
                }

                let targetEntries = entries.filter { $0.lastPathComponent != ".DS_Store" }
                var removedCount = 0
                var freedBytes: Int64 = 0
                var failures: [TrashEmptyFailure] = []

                for entryURL in targetEntries {
                    let standardizedEntry = entryURL.standardizedFileURL
                    let parentPath = standardizedEntry.deletingLastPathComponent().path
                    guard parentPath == standardizedDir else {
                        failures.append(
                            TrashEmptyFailure(
                                path: entryURL.path,
                                name: entryURL.lastPathComponent,
                                reason: "安全校验拒绝：路径不在废纸篓目录内"
                            )
                        )
                        continue
                    }

                    let itemBytes = Self.measureEntrySize(standardizedEntry, fileManager: fm)
                    do {
                        try fm.removeItem(at: standardizedEntry)
                        removedCount += 1
                        freedBytes += itemBytes
                    } catch {
                        failures.append(
                            TrashEmptyFailure(
                                path: standardizedEntry.path,
                                name: standardizedEntry.lastPathComponent,
                                reason: error.localizedDescription
                            )
                        )
                    }
                }

                continuation.resume(
                    returning: TrashEmptyResult(
                        removedCount: removedCount,
                        freedBytes: freedBytes,
                        failures: failures,
                        accessDenied: false,
                        wasCancelled: false,
                        usedFinderAppleScript: false,
                        errorMessage: nil
                    )
                )
            }
        }
    }

    #if canImport(AppKit)
    private enum FinderEmptyOutcome: Sendable {
        case succeeded
        case cancelled
        case failed(String, isAutomationDenied: Bool)
    }

    private func emptyViaFinderAppleScript() async -> FinderEmptyOutcome {
        let source = """
        tell application "Finder"
            empty trash
        end tell
        """
        return await MainActor.run {
            guard let script = NSAppleScript(source: source) else {
                return .failed("无法构建访达清空废纸篓脚本", isAutomationDenied: false)
            }
            var errorInfo: NSDictionary?
            _ = script.executeAndReturnError(&errorInfo)
            if let errorInfo {
                let code = (errorInfo[NSAppleScript.errorNumber] as? Int) ?? 0
                let msg = (errorInfo[NSAppleScript.errorMessage] as? String) ?? "访达清空废纸篓失败"
                if code == -128 || msg.lowercased().contains("canceled") || msg.lowercased().contains("cancelled") {
                    return .cancelled
                }
                let isAuthDenied = (code == -1743) || msg.lowercased().contains("not authorized")
                return .failed("\(msg)（错误码 \(code)）", isAutomationDenied: isAuthDenied)
            }
            return .succeeded
        }
    }
    #endif
}

// MARK: - Mock Trash Emptier (Dependency Injection for Unit Tests & DEBUG Previews)

/// Thread-safe mock implementation of `TrashEmptying` that NEVER touches `~/.Trash`.
public final class MockTrashEmptier: TrashEmptying, @unchecked Sendable {
    private let lock = NSLock()
    private var _summary: TrashSummary
    private var _emptyResult: TrashEmptyResult
    private var _inspectCallCount = 0
    private var _emptyCallCount = 0

    public init(
        summary: TrashSummary = TrashSummary(itemCount: 0, totalBytes: 0),
        emptyResult: TrashEmptyResult = TrashEmptyResult(removedCount: 0, freedBytes: 0)
    ) {
        self._summary = summary
        self._emptyResult = emptyResult
    }

    public var inspectCallCount: Int {
        lock.withLock { _inspectCallCount }
    }

    public var emptyCallCount: Int {
        lock.withLock { _emptyCallCount }
    }

    public func update(summary: TrashSummary? = nil, emptyResult: TrashEmptyResult? = nil) {
        lock.withLock {
            if let summary { _summary = summary }
            if let emptyResult { _emptyResult = emptyResult }
        }
    }

    public func inspectTrash(fallbackStatusBytes: Int64?, fallbackIsApprox: Bool) async -> TrashSummary {
        lock.withLock {
            _inspectCallCount += 1
            if _summary.accessDenied && _summary.totalBytes == nil, let fallbackStatusBytes {
                return TrashSummary(
                    itemCount: nil,
                    totalBytes: fallbackStatusBytes,
                    isApproximate: true,
                    accessDenied: true,
                    trashDirectoryPath: _summary.trashDirectoryPath
                )
            }
            return _summary
        }
    }

    public func emptyTrash() async -> TrashEmptyResult {
        lock.withLock {
            _emptyCallCount += 1
            return _emptyResult
        }
    }
}
