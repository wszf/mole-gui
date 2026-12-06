import Darwin
import Foundation

// MARK: - File System Abstraction (Testable without touching real ~/.Trash)

public protocol SmartDeleteFileSystem: Sendable {
    func contentsOfDirectory(atPath path: String) throws -> [String]
    func fileExists(atPath path: String) -> Bool
    func isReadableDirectory(atPath path: String) -> Bool
}

public struct LiveSmartDeleteFileSystem: SmartDeleteFileSystem {
    public init() {}

    public func contentsOfDirectory(atPath path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: path)
    }

    public func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    public func isReadableDirectory(atPath path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            return false
        }
        do {
            _ = try FileManager.default.contentsOfDirectory(atPath: path)
            return true
        } catch {
            return false
        }
    }
}

// MARK: - SmartDelete Status & Snapshot Models

public enum SmartDeleteWatchMode: String, Sendable, Equatable {
    case stopped
    case trashAndSnapshots
    case snapshotFallbackNoFDA

    public var displayTitle: String {
        switch self {
        case .stopped:
            return "已关闭"
        case .trashAndSnapshots:
            return "监听中（废纸篓 + 应用目录）"
        case .snapshotFallbackNoFDA:
            return "监听中（应用目录快照模式）"
        }
    }

    public var isActive: Bool {
        self != .stopped
    }
}

public enum SmartDeleteDetectionSource: String, Sendable, Equatable {
    case trashDirectory
    case appDisappeared
}

public struct AppInventorySnapshotEntry: Sendable, Equatable, Hashable {
    public let path: String
    public let name: String
    public let bundleIdentifier: String
    public let executableName: String?
    public let version: String?

    public init(
        path: String,
        name: String,
        bundleIdentifier: String,
        executableName: String? = nil,
        version: String? = nil
    ) {
        self.path = UninstallPathAllowlist.normalize(path)
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.executableName = executableName
        self.version = version
    }

    public func toInstalledApp(rootPrefix: String = "") -> InstalledApp {
        let protection = SystemAppProtection.assess(
            path: path,
            bundleIdentifier: bundleIdentifier,
            rootPrefix: rootPrefix
        )
        return InstalledApp(
            name: name,
            bundleIdentifier: bundleIdentifier,
            executableName: executableName,
            version: version,
            path: path,
            sizeBytes: nil,
            source: "已移除应用",
            kind: .application,
            isSystemOrProtected: protection.isProtected,
            protectionReason: protection.reason,
            isRunning: false
        )
    }
}

public struct SmartDeleteStatusSnapshot: Sendable, Equatable {
    public let mode: SmartDeleteWatchMode
    public let trashAccessDenied: Bool
    public let watchedDirectories: [String]
    public let snapshottedAppCount: Int

    public init(
        mode: SmartDeleteWatchMode,
        trashAccessDenied: Bool,
        watchedDirectories: [String],
        snapshottedAppCount: Int
    ) {
        self.mode = mode
        self.trashAccessDenied = trashAccessDenied
        self.watchedDirectories = watchedDirectories
        self.snapshottedAppCount = snapshottedAppCount
    }
}

// MARK: - Pure SmartDelete Leftover Analyzer

/// Pure, testable SmartDelete discovery analyzer.
/// Given a `.app` bundle (or a Trash directory snapshot) that the user already moved to Trash,
/// inspects its metadata and scans for remaining related Library files (excluding the `.app` itself).
///
/// Safety guarantees:
/// - Opt-in setting defaults to OFF (`MoleGUI.smartDeleteEnabled = false`).
/// - Never automatically deletes or trashes leftovers; only produces read-only candidates
///   for the user to review and explicitly confirm.
public struct SmartDeleteAnalyzer: Sendable {
    private let scanner: RelatedFileScanning

    public init(scanner: RelatedFileScanning = LocalRelatedFileScanner()) {
        self.scanner = scanner
    }

    /// Scans a single `.app` bundle that was moved to Trash and returns a candidate if leftovers exist.
    public func analyzeTrashedApp(at trashedAppURL: URL) async -> SmartDeleteCandidate? {
        guard trashedAppURL.pathExtension.lowercased() == "app" else { return nil }
        guard let report = await scanner.scanLeftoversForTrashedApp(at: trashedAppURL) else {
            return nil
        }
        guard report.app.canUninstall else {
            return nil
        }
        guard !report.relatedFiles.isEmpty else {
            return nil
        }
        return SmartDeleteCandidate(trashedAppPath: trashedAppURL.path, report: report)
    }

    /// Scans a directory representing a Trash folder (e.g. a synthetic test Trash folder)
    /// and returns candidates for any `.app` bundles that still have leftover files.
    public func analyzeTrashDirectory(at trashDirectoryURL: URL) async -> [SmartDeleteCandidate] {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: trashDirectoryURL.path) else {
            return []
        }

        var candidates: [SmartDeleteCandidate] = []
        for entry in entries where entry.lowercased().hasSuffix(".app") {
            let appURL = trashDirectoryURL.appendingPathComponent(entry)
            if let candidate = await analyzeTrashedApp(at: appURL) {
                candidates.append(candidate)
            }
        }
        return candidates.sorted { $0.leftoverBytes > $1.leftoverBytes }
    }

    /// Scans Library leftovers for a previously snapshotted app whose `.app` bundle has disappeared.
    public func analyzeRemovedSnapshotEntry(
        _ entry: AppInventorySnapshotEntry,
        rootPrefix: String = ""
    ) async -> SmartDeleteCandidate? {
        let app = entry.toInstalledApp(rootPrefix: rootPrefix)
        guard app.canUninstall else {
            return nil
        }
        let report = await scanner.scanRelatedFiles(for: app, includePrimaryBundle: false)
        guard !report.relatedFiles.isEmpty else {
            return nil
        }
        return SmartDeleteCandidate(trashedAppPath: entry.path, report: report)
    }
}

// MARK: - SmartDelete Background Watcher Engine

/// Dual-source SmartDelete watcher engine:
/// 1. Watches `~/.Trash` via `DispatchSource.makeFileSystemObjectSource` when readable (requires FDA).
///    If `~/.Trash` cannot be read, degrades calmly to `.snapshotFallbackNoFDA` without prompting or crashing.
/// 2. Watches `/Applications`, `~/Applications` (and any DEBUG-injected watch dir) with an in-memory
///    app metadata snapshot; when a snapshotted `.app` disappears, scans Library leftovers using cached metadata.
///
/// Nothing runs while stopped. All scanning is strictly read-only.
public actor SmartDeleteWatcherEngine {
    public typealias CandidateHandler = @Sendable (SmartDeleteCandidate, SmartDeleteDetectionSource) async -> Void
    public typealias StatusHandler = @Sendable (SmartDeleteStatusSnapshot) async -> Void

    private let trashDirectory: String
    private let watchedAppDirectories: [String]
    private let scanner: RelatedFileScanning
    private let analyzer: SmartDeleteAnalyzer
    private let fileSystem: SmartDeleteFileSystem
    private let allowlist: UninstallPathAllowlist
    private let debounceInterval: TimeInterval

    private let watchQueue = DispatchQueue(label: "com.wszf.MoleGUI.SmartDeleteWatcher", qos: .utility)
    private var activeSources: [DispatchSourceFileSystemObject] = []
    private var debounceTask: Task<Void, Never>?

    private var isRunning = false
    private var watchMode: SmartDeleteWatchMode = .stopped
    private var trashAccessDenied = false

    private var knownTrashApps: Set<String> = []
    private var appSnapshots: [String: AppInventorySnapshotEntry] = [:] // keyed by normalized app path

    private var ignoredBundleIDs: Set<String>
    private var recentOwnRemovalPaths: [String: Date] = [:]
    private var recentOwnRemovalBundleIDs: [String: Date] = [:]
    private var recentlyNotifiedKeys: [String: Date] = [:]

    private var onCandidateDetected: CandidateHandler?
    private var onStatusChanged: StatusHandler?

    public init(
        trashDirectory: String = UninstallPathAllowlist.normalize((NSHomeDirectory() as NSString).appendingPathComponent(".Trash")),
        watchedAppDirectories: [String] = [
            "/Applications",
            UninstallPathAllowlist.normalize((NSHomeDirectory() as NSString).appendingPathComponent("Applications")),
        ],
        scanner: RelatedFileScanning = LocalRelatedFileScanner(),
        fileSystem: SmartDeleteFileSystem = LiveSmartDeleteFileSystem(),
        allowlist: UninstallPathAllowlist = UninstallPathAllowlist(),
        debounceInterval: TimeInterval = 1.0,
        ignoredBundleIDs: Set<String> = []
    ) {
        self.trashDirectory = UninstallPathAllowlist.normalize(trashDirectory)
        var dedupedDirs: [String] = []
        for dir in watchedAppDirectories {
            let norm = UninstallPathAllowlist.normalize(dir)
            if !norm.isEmpty && !dedupedDirs.contains(norm) {
                dedupedDirs.append(norm)
            }
        }
        self.watchedAppDirectories = dedupedDirs
        self.scanner = scanner
        self.analyzer = SmartDeleteAnalyzer(scanner: scanner)
        self.fileSystem = fileSystem
        self.allowlist = allowlist
        self.debounceInterval = max(0.02, debounceInterval)
        self.ignoredBundleIDs = Set(ignoredBundleIDs.map { $0.lowercased() })
    }

    public func setHandlers(
        onCandidateDetected: @escaping CandidateHandler,
        onStatusChanged: StatusHandler? = nil
    ) {
        self.onCandidateDetected = onCandidateDetected
        self.onStatusChanged = onStatusChanged
    }

    public func updateIgnoredBundleIDs(_ bundleIDs: Set<String>) {
        ignoredBundleIDs = Set(bundleIDs.map { $0.lowercased() })
    }

    public func addIgnoredBundleID(_ bundleID: String) {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower != "unknown" else { return }
        ignoredBundleIDs.insert(lower)
    }

    /// Suppresses SmartDelete alerts for an app removed by MoleGUI's own in-app uninstaller.
    public func recordOwnRemoval(path: String, bundleID: String?) {
        let now = Date()
        let normPath = UninstallPathAllowlist.normalize(path)
        recentOwnRemovalPaths[normPath] = now
        let appNameKey = URL(fileURLWithPath: normPath).deletingPathExtension().lastPathComponent.lowercased()
        if !appNameKey.isEmpty {
            recentOwnRemovalPaths["name:" + appNameKey] = now
        }
        if let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bid.isEmpty, bid != "unknown" {
            recentOwnRemovalBundleIDs[bid] = now
        }
    }

    public func currentStatus() -> SmartDeleteStatusSnapshot {
        SmartDeleteStatusSnapshot(
            mode: watchMode,
            trashAccessDenied: trashAccessDenied,
            watchedDirectories: watchedAppDirectories,
            snapshottedAppCount: appSnapshots.count
        )
    }

    /// Starts watching `~/.Trash` (if readable without prompting) and all configured app directories.
    @discardableResult
    public func start() async -> SmartDeleteStatusSnapshot {
        stopInternal()
        isRunning = true

        // 1. Probe ~/.Trash readability gracefully (never prompts or crashes when FDA is missing).
        var trashWatchActive = false
        if fileSystem.isReadableDirectory(atPath: trashDirectory),
           let initialTrashEntries = try? fileSystem.contentsOfDirectory(atPath: trashDirectory) {
            knownTrashApps = Set(
                initialTrashEntries
                    .filter { $0.lowercased().hasSuffix(".app") }
                    .map { UninstallPathAllowlist.normalize((trashDirectory as NSString).appendingPathComponent($0)) }
            )
            if attachDirectoryWatcher(atPath: trashDirectory) {
                trashWatchActive = true
                trashAccessDenied = false
            } else {
                trashAccessDenied = true
            }
        } else {
            knownTrashApps = []
            trashAccessDenied = true
        }

        // 2. Build initial inventory snapshot of watched application directories & attach watchers.
        appSnapshots = await buildAppInventorySnapshot()
        for dir in watchedAppDirectories where fileSystem.isReadableDirectory(atPath: dir) {
            _ = attachDirectoryWatcher(atPath: dir)
        }

        watchMode = trashWatchActive ? .trashAndSnapshots : .snapshotFallbackNoFDA
        let snapshot = currentStatus()
        await onStatusChanged?(snapshot)
        return snapshot
    }

    /// Stops all filesystem watchers and pending debounce tasks immediately.
    public func stop() async {
        stopInternal()
        let snapshot = currentStatus()
        await onStatusChanged?(snapshot)
    }

    /// Schedules a debounced diff pass (called by DispatchSource events and unit tests).
    public func scheduleDebouncedScan() {
        guard isRunning else { return }
        debounceTask?.cancel()
        let delayNanos = UInt64(debounceInterval * 1_000_000_000)
        debounceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: delayNanos)
            guard !Task.isCancelled else { return }
            await self?.evaluateChangesNow()
        }
    }

    /// Performs an immediate diff across Trash (if readable) and watched app directory snapshots.
    /// Exposed for deterministic unit tests and manual refresh.
    public func evaluateChangesNow() async {
        guard isRunning else { return }
        pruneExpiredSuppressionRecords()

        // Source (a): Newly trashed `.app` bundles inside ~/.Trash (when FDA allows reading ~/.Trash)
        if !trashAccessDenied,
           let entries = try? fileSystem.contentsOfDirectory(atPath: trashDirectory) {
            let currentTrashApps = Set(
                entries
                    .filter { $0.lowercased().hasSuffix(".app") }
                    .map { UninstallPathAllowlist.normalize((trashDirectory as NSString).appendingPathComponent($0)) }
            )
            let newlyAdded = currentTrashApps.subtracting(knownTrashApps).sorted()
            knownTrashApps = currentTrashApps

            for trashedPath in newlyAdded {
                if isSuppressedByOwnRemoval(path: trashedPath, bundleID: nil) {
                    continue
                }
                if let candidate = await analyzer.analyzeTrashedApp(at: URL(fileURLWithPath: trashedPath)) {
                    await emitIfEligible(candidate: candidate, source: .trashDirectory)
                }
            }
        }

        // Source (b): Disappeared `.app` bundles from watched app directories (works with zero FDA!)
        let previousSnapshots = appSnapshots
        let updatedSnapshots = await buildAppInventorySnapshot()
        appSnapshots = updatedSnapshots

        let disappearedPaths = Set(previousSnapshots.keys).subtracting(Set(updatedSnapshots.keys)).sorted()
        for removedPath in disappearedPaths {
            guard let entry = previousSnapshots[removedPath] else { continue }
            if isSuppressedByOwnRemoval(path: entry.path, bundleID: entry.bundleIdentifier) {
                continue
            }
            if isBundleIgnored(entry.bundleIdentifier) {
                continue
            }
            let protection = SystemAppProtection.assess(
                path: entry.path,
                bundleIdentifier: entry.bundleIdentifier,
                rootPrefix: allowlist.rootPrefix
            )
            guard !protection.isProtected else { continue }

            if let candidate = await analyzer.analyzeRemovedSnapshotEntry(entry, rootPrefix: allowlist.rootPrefix) {
                await emitIfEligible(candidate: candidate, source: .appDisappeared)
            }
        }

        await onStatusChanged?(currentStatus())
    }

    // MARK: - Private Helpers

    /// Xcode 16 / Swift 6.0 rejects `Task { await self?... }` inside `setEventHandler`
    /// because the closure is treated as a `sending` parameter.
    nonisolated private static func hopScheduleDebouncedScan(_ engine: SmartDeleteWatcherEngine?) {
        guard let engine else { return }
        Task {
            await engine.scheduleDebouncedScan()
        }
    }

    private func stopInternal() {
        isRunning = false
        debounceTask?.cancel()
        debounceTask = nil
        for source in activeSources {
            source.cancel()
        }
        activeSources.removeAll()
        watchMode = .stopped
    }

    private func attachDirectoryWatcher(atPath path: String) -> Bool {
        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return false }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .delete, .rename, .link],
            queue: watchQueue
        )
        source.setEventHandler { [weak self] in
            Self.hopScheduleDebouncedScan(self)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        source.resume()
        activeSources.append(source)
        return true
    }

    private func buildAppInventorySnapshot() async -> [String: AppInventorySnapshotEntry] {
        var snapshot: [String: AppInventorySnapshotEntry] = [:]

        for dir in watchedAppDirectories {
            guard let entries = try? fileSystem.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.lowercased().hasSuffix(".app") {
                let fullPath = UninstallPathAllowlist.normalize((dir as NSString).appendingPathComponent(entry))
                guard fileSystem.fileExists(atPath: fullPath) else { continue }

                // Reuse previously cached metadata if bundle is still at the same path to keep rescans fast.
                if let existing = appSnapshots[fullPath] {
                    snapshot[fullPath] = existing
                    continue
                }

                if let inspected = await scanner.inspectBundle(at: URL(fileURLWithPath: fullPath), source: "目录快照", measureSize: false) {
                    guard !inspected.isSystemOrProtected else { continue }
                    snapshot[fullPath] = AppInventorySnapshotEntry(
                        path: fullPath,
                        name: inspected.name,
                        bundleIdentifier: inspected.bundleIdentifier,
                        executableName: inspected.executableName,
                        version: inspected.version
                    )
                }
            }
        }
        return snapshot
    }

    private func emitIfEligible(candidate: SmartDeleteCandidate, source: SmartDeleteDetectionSource) async {
        let app = candidate.report.app
        guard app.canUninstall else { return }
        guard !isBundleIgnored(app.bundleIdentifier) else { return }
        guard !isSuppressedByOwnRemoval(path: candidate.trashedAppPath, bundleID: app.bundleIdentifier) else { return }

        let dedupKey = deduplicationKey(for: app)
        if let lastTime = recentlyNotifiedKeys[dedupKey], Date().timeIntervalSince(lastTime) < 15.0 {
            return
        }
        recentlyNotifiedKeys[dedupKey] = Date()
        await onCandidateDetected?(candidate, source)
    }

    private func deduplicationKey(for app: InstalledApp) -> String {
        let bid = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !bid.isEmpty && bid != "unknown" {
            return "bid:" + bid
        }
        return "name:" + app.name.lowercased()
    }

    private func isBundleIgnored(_ bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower != "unknown" else { return false }
        return ignoredBundleIDs.contains(lower)
    }

    private func isSuppressedByOwnRemoval(path: String, bundleID: String?) -> Bool {
        let normPath = UninstallPathAllowlist.normalize(path)
        if recentOwnRemovalPaths[normPath] != nil {
            return true
        }
        let stemKey = "name:" + URL(fileURLWithPath: normPath).deletingPathExtension().lastPathComponent.lowercased()
        if recentOwnRemovalPaths[stemKey] != nil {
            return true
        }
        if let bid = bundleID?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !bid.isEmpty, bid != "unknown",
           recentOwnRemovalBundleIDs[bid] != nil {
            return true
        }
        return false
    }

    private func pruneExpiredSuppressionRecords(ttl: TimeInterval = 60.0) {
        let cutoff = Date().addingTimeInterval(-ttl)
        recentOwnRemovalPaths = recentOwnRemovalPaths.filter { $0.value > cutoff }
        recentOwnRemovalBundleIDs = recentOwnRemovalBundleIDs.filter { $0.value > cutoff }
        recentlyNotifiedKeys = recentlyNotifiedKeys.filter { $0.value > cutoff }
    }
}
