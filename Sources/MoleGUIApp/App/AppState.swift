import AppKit
import Foundation
import MoleCore
import SwiftUI
@preconcurrency import UserNotifications

private final class RuntimeInfoBox: @unchecked Sendable {
    private let lock = NSLock()
    private var directoryPath: String?
    private var version: String

    init(directoryPath: String?, version: String) {
        self.directoryPath = directoryPath
        self.version = version
    }

    func update(directoryPath: String?, version: String?) {
        lock.withLock {
            if let directoryPath {
                self.directoryPath = directoryPath
            }
            if let version, !version.isEmpty {
                self.version = version
            }
        }
    }

    func currentDirectoryPath() -> String? {
        lock.withLock { directoryPath }
    }

    func currentVersion() -> String {
        lock.withLock { version }
    }
}

@MainActor
@Observable
final class AppState {
    let runner: LiveMoleRunner
    let bundledRuntime: BundledMoleRuntime
    let launchOptions: LaunchOptions
    @ObservationIgnored private let runtimeInfoBox: RuntimeInfoBox

    var selectedPage: NavigationPage
    var appearance: AppAppearance {
        didSet {
            if !launchOptions.isAutomatedDebugRun {
                UserDefaults.standard.set(appearance.rawValue, forKey: "MoleGUI.appearance")
            }
            applyWindowAppearance()
        }
    }

    /// Opt-in SmartDelete preference (default OFF; never touches Trash unless explicitly enabled by user).
    var smartDeleteEnabled: Bool {
        didSet {
            if !launchOptions.smartDeleteForceOn {
                UserDefaults.standard.set(smartDeleteEnabled, forKey: "MoleGUI.smartDeleteEnabled")
            }
            handleSmartDeleteToggleChanged(smartDeleteEnabled)
        }
    }

    var smartDeleteWatchMode: SmartDeleteWatchMode = .stopped
    var smartDeleteTrashAccessDenied: Bool = false
    var smartDeleteSnapshottedCount: Int = 0
    var smartDeleteIgnoredBundleIDs: Set<String> = []
    var smartDeleteLastCandidate: SmartDeleteCandidate?

    let loginItemService: LoginItemService
    let updaterService: UpdaterService
    let fullDiskAccessState: FullDiskAccessState
    let smartDeletePanelController = SmartDeletePanelController()
    private let smartDeleteWatcher: SmartDeleteWatcherEngine
    private var smartDeleteLifecycleTask: Task<Void, Never>?
    @ObservationIgnored
    nonisolated(unsafe) private var didBecomeActiveObserver: NSObjectProtocol?

    var moleBinaryPath: String?
    var moleVersion: String?
    var isCheckingBinary = true
    var bundledPreparation: BundledMolePreparationResult?
    var bundledMetadata: BundledMoleMetadata?

    // Shared confirmation sheet
    var pendingConfirmation: DestructiveConfirmationRequest?
    var pendingConfirmAction: (() -> Void)?
    var pendingConfirmWithModeAction: ((Bool) -> Void)?

    // Stage p13: Shared Empty Trash confirmation & execution state (user-only destructive action)
    let trashEmptier: TrashEmptying
    var showingEmptyTrashSheet = false
    var emptyTrashSummary: TrashSummary?
    var isInspectingTrash = false
    var isEmptyingTrash = false
    var lastTrashEmptyResult: TrashEmptyResult?
    private var trashInspectTask: Task<Void, Never>?
    #if DEBUG
    /// When true, DEBUG screenshot hooks open confirmation sheets with fixture data and
    /// strictly intercept confirm so real Trash / files can NEVER be touched.
    var debugEmptyTrashIntercepted = false
    var debugPermanentDeleteIntercepted = false
    #endif

    // Stage p17: Persistent SQLite Disk Index Management (Settings → 索引管理)
    var diskIndexes: [DiskIndexEntryInfo] = []
    var totalDiskIndexBytes: Int64 = 0
    var isLoadingDiskIndexes = false
    private var diskIndexRefreshTask: Task<Void, Never>?

    // Toast notification
    var toastMessage: String?
    private var toastTask: Task<Void, Never>?

    // Shared stores (single source of truth across Overview and sub-pages)
    let statusStore: StatusStore
    let cleanStore: CleanStore
    let analyzeStore: AnalyzeStore
    let uninstallStore: UninstallStore
    let purgeStore: PurgeStore
    let installerStore: InstallerStore
    let optimizeStore: OptimizeStore
    let historyStore: HistoryStore

    init(
        launchOptions: LaunchOptions = .parse(),
        trashEmptier: TrashEmptying = LiveTrashEmptier(),
        bundledRuntime: BundledMoleRuntime = .shared
    ) {
        self.launchOptions = launchOptions
        self.trashEmptier = trashEmptier
        self.bundledRuntime = bundledRuntime
        // Clean up deprecated runtime-selection preference keys from earlier versions.
        MoleBinaryLocator.clearLegacyRuntimeDefaults()
        let savedSmartDelete = UserDefaults.standard.object(forKey: "MoleGUI.smartDeleteEnabled") as? Bool ?? false
        self.smartDeleteEnabled = launchOptions.smartDeleteForceOn ? true : savedSmartDelete
        let savedIgnored = UserDefaults.standard.stringArray(forKey: "MoleGUI.smartDeleteIgnoredBundleIDs") ?? []
        let ignoredSet = Set(savedIgnored.map { $0.lowercased() })
        self.smartDeleteIgnoredBundleIDs = ignoredSet
        self.loginItemService = LoginItemService()
        self.updaterService = UpdaterService(launchOptions: launchOptions)
        #if DEBUG
        self.fullDiskAccessState = FullDiskAccessState(
            persistChanges: !launchOptions.isAutomatedDebugRun,
            forcedStatus: launchOptions.fdaForcedStatus,
            forcedLastGrantedBuild: launchOptions.fdaForcedLastGrantedBuild
        )
        #else
        self.fullDiskAccessState = FullDiskAccessState()
        #endif

        var watchDirs = [
            "/Applications",
            UninstallPathAllowlist.normalize((NSHomeDirectory() as NSString).appendingPathComponent("Applications")),
        ]
        #if DEBUG
        if let extraDir = launchOptions.smartDeleteExtraWatchDir {
            watchDirs.append(extraDir)
        }
        #endif
        self.smartDeleteWatcher = SmartDeleteWatcherEngine(
            watchedAppDirectories: watchDirs,
            debounceInterval: launchOptions.smartDeleteForceOn ? 0.4 : 1.0,
            ignoredBundleIDs: ignoredSet
        )

        let runner = LiveMoleRunner(bundledDirectory: nil)
        self.runner = runner
        let initialRuntimeDir = BundledMoleRuntime.defaultSourceDirectory()
        let initialMeta = initialRuntimeDir.map {
            BundledMoleMetadata.load(from: $0)
        }
        self.bundledMetadata = initialMeta
        let runtimeInfoBox = RuntimeInfoBox(
            directoryPath: initialRuntimeDir?.path,
            version: initialMeta?.version ?? "1.75.0"
        )
        self.runtimeInfoBox = runtimeInfoBox

        if let forced = launchOptions.forcedAppearance {
            self.appearance = forced
        } else if let saved = UserDefaults.standard.string(forKey: "MoleGUI.appearance"),
                  let parsed = AppAppearance(rawValue: saved) {
            self.appearance = parsed
        } else {
            self.appearance = .dark // DESIGN.md: 深色为默认推荐外观
        }

        self.selectedPage = launchOptions.initialPage ?? .overview

        self.statusStore = StatusStore(runner: runner)
        self.cleanStore = CleanStore(
            runner: runner,
            runtimeDirectoryProvider: { runtimeInfoBox.currentDirectoryPath() },
            runtimeVersionProvider: { runtimeInfoBox.currentVersion() }
        )
        #if DEBUG
        self.cleanStore.debugItemDelayMilliseconds = launchOptions.cleanProgressDelayMS
        self.cleanStore.debugForceReduceMotion = launchOptions.forceReduceMotion
        #endif
        self.analyzeStore = AnalyzeStore(runner: runner)
        #if DEBUG
        let uninstallAllowlist: UninstallPathAllowlist
        if let extraDir = launchOptions.smartDeleteExtraWatchDir {
            uninstallAllowlist = UninstallPathAllowlist(extraAllowedDirectories: [extraDir])
        } else {
            uninstallAllowlist = UninstallPathAllowlist()
        }
        self.uninstallStore = UninstallStore(
            runner: runner,
            scanner: LocalRelatedFileScanner(allowlist: uninstallAllowlist),
            allowlist: uninstallAllowlist
        )
        #else
        self.uninstallStore = UninstallStore(runner: runner)
        #endif
        if let tab = launchOptions.uninstallTab {
            self.uninstallStore.activeTab = tab
        }
        self.purgeStore = PurgeStore(runner: runner)
        self.installerStore = InstallerStore(runner: runner)
        self.optimizeStore = OptimizeStore(runner: runner)
        self.historyStore = HistoryStore(runner: runner)

        self.moleBinaryPath = runner.binaryPath()
        let watcher = self.smartDeleteWatcher
        self.uninstallStore.onAppTrashed = { path, bundleID in
            Task {
                await watcher.recordOwnRemoval(path: path, bundleID: bundleID)
            }
        }
        self.uninstallStore.onBeforeUndoRestore = { path, bundleID in
            Task {
                await watcher.recordOwnRemoval(path: path, bundleID: bundleID)
            }
        }
        let status = self.statusStore
        let history = self.historyStore
        self.uninstallStore.onEnvironmentMutated = {
            Task {
                await status.refreshOnce()
                history.load()
            }
        }
        self.analyzeStore.onEnvironmentMutated = {
            Task {
                await status.refreshOnce()
                history.load()
            }
        }
        self.analyzeStore.onIndexStorageChanged = { [weak self] in
            self?.refreshDiskIndexes()
        }
        self.updaterService.onWillRelaunch = { [weak self] in
            self?.cancelAllTasks()
        }
        #if DEBUG
        self.analyzeStore.debugForceReduceMotion = launchOptions.forceReduceMotion
        self.analyzeStore.persistsLastDirectory = !launchOptions.isAutomatedDebugRun
        #endif
        applyWindowAppearance()
        self.didBecomeActiveObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.fullDiskAccessState.refresh()
            }
        }
        if !launchOptions.isAutomatedDebugRun {
            let manager = self.analyzeStore.indexManager
            Task.detached(priority: .utility) {
                _ = manager.pruneIfNeeded()
            }
        }
    }

    deinit {
        if let observer = didBecomeActiveObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func cancelAllTasks() {
        #if DEBUG
        updaterService.cancelDebugLaunchUpdateCheck()
        #endif
        diskIndexRefreshTask?.cancel()
        diskIndexRefreshTask = nil
        trashInspectTask?.cancel()
        trashInspectTask = nil
        smartDeleteLifecycleTask?.cancel()
        smartDeleteLifecycleTask = nil
        smartDeletePanelController.close()
        let watcher = self.smartDeleteWatcher
        Task {
            await watcher.stop()
        }
        statusStore.stopLivePolling()
        cleanStore.cancel()
        analyzeStore.cancel()
        purgeStore.cancel()
        installerStore.cancel()
        optimizeStore.cancel()
        uninstallStore.cancel()
        historyStore.cancel()
        MoleProcessRegistry.shared.terminateAllSynchronously()
    }

    func applyWindowAppearance() {
        let isDark: Bool
        switch appearance {
        case .dark:
            NSApp?.appearance = NSAppearance(named: .darkAqua)
            isDark = true
        case .light:
            NSApp?.appearance = NSAppearance(named: .aqua)
            isDark = false
        case .system:
            NSApp?.appearance = nil
            isDark = NSApp?.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        }
        let bg = isDark
            ? NSColor(calibratedRed: 7.0 / 255.0, green: 3.0 / 255.0, blue: 26.0 / 255.0, alpha: 1.0)
            : NSColor(calibratedRed: 244.0 / 255.0, green: 246.0 / 255.0, blue: 251.0 / 255.0, alpha: 1.0)
        for window in NSApp?.windows ?? [] {
            if window is NSPanel { continue }
            let className = String(describing: type(of: window))
            if className.hasPrefix("SU") || className.hasPrefix("SPU") { continue }
            if window.titleVisibility == .hidden {
                window.backgroundColor = bg
            }
        }
    }

    func bootstrap() async {
        CleanScanTimingLogger.shared.record(
            event: "bootstrap_start",
            metadata: ["page": selectedPage.rawValue]
        )
        applyWindowAppearance()
        loginItemService.refreshStatus()
        updaterService.refreshStatus()
        fullDiskAccessState.refresh()
        #if DEBUG
        updaterService.scheduleDebugLaunchUpdateCheckIfNeeded(launchOptions: launchOptions)
        #endif

        // Warm launch: immediately show validated stale cached snapshot on Overview/Clean
        // before waiting for runtime preparation or `mo status --json`.
        let skipAutoCleanCache: Bool = {
            #if DEBUG
            return launchOptions.showMockMoleCleanProgress
                || launchOptions.showCleanResultFixture
                || launchOptions.cleanFixtureDir != nil
                || launchOptions.p23AuditDir != nil
                || launchOptions.p24AuditDir != nil
            #else
            return false
            #endif
        }()
        if !skipAutoCleanCache && (selectedPage == .overview || selectedPage == .clean) {
            _ = cleanStore.loadCachedSnapshotIfAvailable()
        }

        await configureSmartDeleteWatcherHandlers()
        if smartDeleteEnabled {
            await startSmartDeleteWatcher()
        }

        await refreshBinaryInfo()
        CleanScanTimingLogger.shared.record(
            event: "runtime_ready",
            metadata: [
                "version": moleVersion ?? bundledMetadata?.version ?? "unknown",
                "available": moleBinaryPath != nil ? "true" : "false",
            ]
        )
        guard moleBinaryPath != nil else { return }

        await loadInitialDataAfterRuntimeReady()
    }

    func retryBundledRuntimePreparation() async {
        await refreshBinaryInfo(forceReprepare: true)
        guard moleBinaryPath != nil else { return }
        await loadInitialDataAfterRuntimeReady()
    }

    private func loadInitialDataAfterRuntimeReady() async {
        // Run read-only status refresh IN PARALLEL with the active page's initial scan
        // so `cleanStore.startDryRunScan()` never waits 1–1.8s on `mo status --json`.
        CleanScanTimingLogger.shared.record(event: "status_refresh_start")
        let statusTask = Task { [weak self] in
            await self?.statusStore.refreshOnce()
            CleanScanTimingLogger.shared.record(event: "status_refresh_complete")
        }

        // Trigger safe read-only / dry-run initial load for the active page immediately
        switch selectedPage {
        case .overview:
            if (cleanStore.snapshot == nil || cleanStore.isShowingStaleCache) && !cleanStore.isScanning {
                cleanStore.startDryRunScan()
            }
        case .clean:
            #if DEBUG
            if launchOptions.p23AuditDir != nil || launchOptions.p24AuditDir != nil {
                break
            }
            if launchOptions.showMockMoleCleanProgress {
                cleanStore.loadDebugMockMoleCleanMidProgress()
                break
            }
            if launchOptions.showCleanResultFixture {
                presentSyntheticCleanResultFixtureForDebug()
                break
            }
            if let fixtureDir = launchOptions.cleanFixtureDir {
                if cleanStore.loadSyntheticFixtureSnapshot(directory: fixtureDir) {
                    if launchOptions.expandClean || launchOptions.partialCleanSelection {
                        cleanStore.applyDebugExpandAndPartialSelection(
                            expand: launchOptions.expandClean,
                            partialSelection: launchOptions.partialCleanSelection
                        )
                    }
                    if launchOptions.cleanAutoConfirmFixture {
                        Task { [weak self] in
                            await self?.executeDebugCleanFixtureIfSafe(fixtureDir: fixtureDir)
                        }
                    } else if launchOptions.showConfirmSheet {
                        Task { [weak self] in
                            await self?.presentLivePreviewConfirmationForDebug()
                        }
                    }
                }
                break
            }
            #endif
            if (cleanStore.snapshot == nil || cleanStore.isShowingStaleCache) && !cleanStore.isScanning {
                cleanStore.startDryRunScan()
            }
            #if DEBUG
            if launchOptions.showConfirmSheet || launchOptions.expandClean || launchOptions.partialCleanSelection {
                Task { [weak self] in
                    await self?.presentLivePreviewConfirmationForDebug()
                }
            }
            #endif
        case .analyze:
            #if DEBUG
            if launchOptions.p12AnalyzeAuditDir != nil
                || launchOptions.p13AuditDir != nil
                || launchOptions.p14AuditDir != nil
                || launchOptions.p15AuditDir != nil
                || launchOptions.p16AuditDir != nil {
                break
            }
            #endif
            analyzeStore.autoScanOnOpenIfNeeded()
        case .uninstall:
            if let tab = launchOptions.uninstallTab {
                uninstallStore.activeTab = tab
            }
            uninstallStore.loadItemsIfNeeded(for: uninstallStore.activeTab)
            #if DEBUG
            if launchOptions.p10LayoutAuditDir != nil {
                // Driven sequentially by runP10LiveLayoutAudit
            } else if launchOptions.showAdminConfirmFixture {
                presentSyntheticAdminConfirmFixtureForDebug()
            } else if launchOptions.showRemovedAppFixture {
                Task { [weak self] in
                    await self?.presentRemovedAppFixtureForDebug()
                }
            } else if launchOptions.inspectAppTarget != nil || launchOptions.showConfirmSheet {
                Task { [weak self] in
                    await self?.runDebugUninstallInspection()
                }
            }
            #endif
        case .purge:
            if purgeStore.report == nil && !purgeStore.isScanning {
                purgeStore.startDryRunScan()
            }
        case .installer:
            if installerStore.report == nil && !installerStore.isScanning {
                installerStore.startDryRunScan()
            }
        case .optimize:
            if optimizeStore.report == nil && !optimizeStore.isScanning {
                optimizeStore.startDryRunScan()
            }
        case .status:
            break
        case .history:
            if historyStore.snapshot == nil && !historyStore.isLoading {
                historyStore.load()
            }
        case .settings:
            break
        }

        await statusTask.value
    }

    func refreshBinaryInfo(forceReprepare: Bool = false) async {
        isCheckingBinary = true
        defer { isCheckingBinary = false }

        // Prepare bundled runtime off the main actor before running the first `--version`.
        let prep = await bundledRuntime.prepare(forceRefresh: forceReprepare)
        bundledPreparation = prep
        if let meta = prep.metadata {
            bundledMetadata = meta
        } else if let defaultDir = BundledMoleRuntime.defaultSourceDirectory() {
            bundledMetadata = BundledMoleMetadata.load(from: defaultDir)
        }
        runner.setBundledDirectory(prep.directory)
        runtimeInfoBox.update(
            directoryPath: prep.directory?.path,
            version: bundledMetadata?.version
        )

        let resolvedPath = runner.binaryPath()
        moleBinaryPath = resolvedPath

        if resolvedPath != nil {
            do {
                let res = try await runner.run(arguments: ["--version"])
                moleVersion = res.exitCode == 0 ? LiveMoleRunner.parseVersionOutput(res.stdout) : nil
                runtimeInfoBox.update(
                    directoryPath: prep.directory?.path,
                    version: moleVersion ?? bundledMetadata?.version
                )
            } catch {
                moleVersion = nil
            }
        } else {
            moleVersion = nil
        }
    }

    static let latestReleasesURL = URL(string: "https://github.com/wszf/mole-gui/releases/latest")!

    func openLatestReleasesPage() {
        NSWorkspace.shared.open(Self.latestReleasesURL)
    }

    var bundledLicenseFileURL: URL? {
        if let url = bundledMetadata?.licenseFileURL {
            return url
        }
        if let dir = bundledPreparation?.directory ?? BundledMoleRuntime.defaultSourceDirectory() {
            let candidate = dir.appendingPathComponent("LICENSE")
            if FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
        }
        return nil
    }

    var bundledSourceTagURL: URL? {
        bundledMetadata?.sourceTagURL
    }

    var bundledSourceTagLabel: String? {
        bundledMetadata?.sourceTagLabel
    }

    func openBundledLicense() {
        guard let url = bundledLicenseFileURL else {
            showToast("未找到内置 Mole 许可证文件")
            return
        }
        NSWorkspace.shared.open(url)
    }

    func openBundledSourceTag() {
        guard let url = bundledSourceTagURL else {
            showToast("未找到 Mole 源码标签链接")
            return
        }
        NSWorkspace.shared.open(url)
    }

    // MARK: - SmartDelete Watcher Coordination

    private func handleSmartDeleteToggleChanged(_ enabled: Bool) {
        smartDeleteLifecycleTask?.cancel()
        if enabled {
            smartDeleteLifecycleTask = Task { [weak self] in
                await self?.configureSmartDeleteWatcherHandlers()
                await self?.startSmartDeleteWatcher()
                if self?.launchOptions.isAutomatedDebugRun == false {
                    await self?.requestNotificationAuthorizationIfInteractive()
                }
            }
        } else {
            smartDeletePanelController.close()
            if loginItemService.isEnabled {
                loginItemService.setEnabled(false)
            }
            smartDeleteLifecycleTask = Task { [weak self] in
                await self?.smartDeleteWatcher.stop()
                await MainActor.run {
                    self?.smartDeleteWatchMode = .stopped
                    self?.smartDeleteTrashAccessDenied = false
                    self?.smartDeleteSnapshottedCount = 0
                }
            }
        }
    }

    private func configureSmartDeleteWatcherHandlers() async {
        await smartDeleteWatcher.setHandlers(
            onCandidateDetected: { [weak self] candidate, source in
                await MainActor.run {
                    self?.handleSmartDeleteCandidate(candidate, source: source)
                }
            },
            onStatusChanged: { [weak self] snapshot in
                await MainActor.run {
                    self?.smartDeleteWatchMode = snapshot.mode
                    self?.smartDeleteTrashAccessDenied = snapshot.trashAccessDenied
                    self?.smartDeleteSnapshottedCount = snapshot.snapshottedAppCount
                }
            }
        )
    }

    private func startSmartDeleteWatcher() async {
        let status = await smartDeleteWatcher.start()
        smartDeleteWatchMode = status.mode
        smartDeleteTrashAccessDenied = status.trashAccessDenied
        smartDeleteSnapshottedCount = status.snapshottedAppCount
    }

    func ignoreSmartDeleteBundleID(_ bundleID: String) {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower != "unknown" else { return }
        smartDeleteIgnoredBundleIDs.insert(lower)
        UserDefaults.standard.set(Array(smartDeleteIgnoredBundleIDs).sorted(), forKey: "MoleGUI.smartDeleteIgnoredBundleIDs")
        let watcher = self.smartDeleteWatcher
        Task {
            await watcher.addIgnoredBundleID(lower)
        }
        showToast("已忽略该应用的 SmartDelete 提醒")
    }

    func clearSmartDeleteIgnoredBundleIDs() {
        smartDeleteIgnoredBundleIDs.removeAll()
        UserDefaults.standard.set([String](), forKey: "MoleGUI.smartDeleteIgnoredBundleIDs")
        let watcher = self.smartDeleteWatcher
        Task {
            await watcher.updateIgnoredBundleIDs([])
        }
        showToast("已清空 SmartDelete 忽略列表")
    }

    func openFullDiskAccessSettings() {
        let opened = FullDiskAccessSettingsTargets.open { url in
            if url.isFileURL && !FileManager.default.fileExists(atPath: url.path) {
                return false
            }
            return NSWorkspace.shared.open(url)
        }
        if opened == nil {
            showToast("无法自动打开系统设置，请手动前往「隐私与安全性 → 完全磁盘访问权限」")
        }
    }

    func revealAppInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func recheckFullDiskAccess(showFeedback: Bool = false) {
        let status = fullDiskAccessState.refresh()
        if showFeedback {
            switch status {
            case .granted:
                showToast("完全磁盘访问权限：已授权")
            case .denied:
                showToast("完全磁盘访问权限：未授权")
            case .unknown:
                showToast("完全磁盘访问权限：状态未知")
            }
        }
    }

    func dismissFullDiskAccessBanner() {
        fullDiskAccessState.dismissBanner()
    }

    // MARK: - Stage p17: Settings Disk Index Management

    func refreshDiskIndexes() {
        diskIndexRefreshTask?.cancel()
        isLoadingDiskIndexes = true
        let manager = analyzeStore.indexManager
        diskIndexRefreshTask = Task { [weak self] in
            let loaded: ([DiskIndexEntryInfo], Int64) = await Task.detached(priority: .userInitiated) {
                let items = manager.listIndexes()
                let total = manager.totalIndexBytes()
                return (items, total)
            }.value
            guard let self, !Task.isCancelled else { return }
            self.diskIndexes = loaded.0
            self.totalDiskIndexBytes = loaded.1
            self.isLoadingDiskIndexes = false
        }
    }

    func deleteDiskIndex(_ entry: DiskIndexEntryInfo) {
        analyzeStore.handleIndexesClearedOrDeleted(deletedURL: entry.databaseURL)
        let manager = analyzeStore.indexManager
        let url = entry.databaseURL
        Task { [weak self] in
            let result: Result<Int64, Error> = await Task.detached(priority: .userInitiated) {
                Result { try manager.deleteIndex(at: url) }
            }.value
            guard let self else { return }
            switch result {
            case .success(let freed):
                self.showToast("已删除索引（释放 \(ByteSizeParser.formatDecimal(freed))）")
                self.refreshDiskIndexes()
            case .failure(let err):
                self.showToast("删除索引失败：\(err.localizedDescription)")
            }
        }
    }

    func clearAllDiskIndexes() {
        analyzeStore.handleIndexesClearedOrDeleted(deletedURL: nil)
        let manager = analyzeStore.indexManager
        Task { [weak self] in
            let result: Result<(Int, Int64), Error> = await Task.detached(priority: .userInitiated) {
                Result { try manager.clearAllIndexes() }
            }.value
            guard let self else { return }
            switch result {
            case .success(let (count, freed)):
                if count > 0 {
                    self.showToast("已清除 \(count) 个磁盘索引（释放 \(ByteSizeParser.formatDecimal(freed))）")
                } else {
                    self.showToast("索引目录已清空")
                }
                self.refreshDiskIndexes()
            case .failure(let err):
                self.showToast("清除索引失败：\(err.localizedDescription)")
            }
        }
    }

    func pruneExpiredDiskIndexes() {
        let manager = analyzeStore.indexManager
        let activeURL = analyzeStore.activeIndexDatabaseURL
        Task { [weak self] in
            let res: DiskIndexPruneResult = await Task.detached(priority: .userInitiated) {
                let excluded: Set<URL> = activeURL.map { [$0] } ?? []
                return manager.pruneIfNeeded(excluding: excluded)
            }.value
            guard let self else { return }
            if res.removedCount > 0 {
                self.showToast("已自动清理 \(res.removedCount) 个过期或超额索引（释放 \(ByteSizeParser.formatDecimal(res.reclaimedBytes))）")
            } else {
                self.showToast("所有索引均在 30 天有效期且 2 GB 上限内，无需清理")
            }
            self.refreshDiskIndexes()
        }
    }

    private func handleSmartDeleteCandidate(_ candidate: SmartDeleteCandidate, source: SmartDeleteDetectionSource) {
        smartDeleteLastCandidate = candidate

        #if DEBUG
        if let snapshotPath = launchOptions.smartDeletePanelSnapshotPath {
            smartDeletePanelController.capturePanelSnapshot(
                candidate: candidate,
                source: source,
                appearance: appearance,
                allowlist: uninstallStore.allowlist,
                to: snapshotPath
            )
            if !launchOptions.debugAutoConfirmDummy {
                cancelAllTasks()
                MoleProcessRegistry.shared.terminateAllSynchronously()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    exit(0)
                }
                return
            }
        }
        #endif

        let shouldAutoConfirm: Bool = {
            #if DEBUG
            return launchOptions.debugAutoConfirmDummy
            #else
            return false
            #endif
        }()

        smartDeletePanelController.present(
            candidate: candidate,
            source: source,
            appearance: appearance,
            allowlist: uninstallStore.allowlist,
            coordinator: uninstallStore.trashCoordinator,
            restorer: uninstallStore.trashRestorer,
            trashEmptier: trashEmptier,
            fallbackTrashBytes: statusStore.snapshot?.trashSize,
            fallbackTrashIsApprox: statusStore.snapshot?.trashApprox ?? false,
            autoConfirmDummy: shouldAutoConfirm,
            onIgnoreApp: { [weak self] bid in
                self?.ignoreSmartDeleteBundleID(bid)
            },
            onBeforeUndoRestore: { [weak self] path, bid in
                guard let watcher = self?.smartDeleteWatcher else { return }
                Task {
                    await watcher.recordOwnRemoval(path: path, bundleID: bid)
                }
            },
            onOpenFullDiskAccessSettings: { [weak self] in
                self?.openFullDiskAccessSettings()
            },
            onTrashEmptied: { [weak self] result in
                guard let self else { return }
                self.handleTrashEmptyCompleted(result)
            },
            onTrashCompleted: { [weak self] result in
                guard let self else { return }
                self.showToast("SmartDelete 已移至废纸篓 \(result.trashedPaths.count) 项（\(ByteSizeParser.formatDecimal(result.freedBytes))）")
                Task {
                    await self.statusStore.refreshOnce()
                    self.historyStore.load()
                }
                #if DEBUG
                if self.launchOptions.debugAutoConfirmDummy {
                    self.cancelAllTasks()
                    MoleProcessRegistry.shared.terminateAllSynchronously()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        exit(0)
                    }
                }
                #endif
            }
        )

        if !launchOptions.isAutomatedDebugRun {
            postSmartDeleteNotificationIfAuthorized(candidate: candidate)
        }
    }

    private func requestNotificationAuthorizationIfInteractive() async {
        guard !launchOptions.isAutomatedDebugRun else { return }
        _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
    }

    private func postSmartDeleteNotificationIfAuthorized(candidate: SmartDeleteCandidate) {
        let appName = candidate.report.app.name
        let count = candidate.leftoverCount
        let sizeText = ByteSizeParser.formatDecimal(candidate.leftoverBytes)
        Task {
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard settings.authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = "SmartDelete 检测到残留文件"
            content.body = "「\(appName)」还有 \(count) 项残留（共 \(sizeText)），点击查看并确认移至废纸篓。"
            content.sound = .default
            let request = UNNotificationRequest(
                identifier: "MoleGUI.SmartDelete.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    func handleExternalDroppedURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        selectedPage = .uninstall
        Task { [weak self] in
            guard let self else { return }
            if let feedback = await self.uninstallStore.handleDroppedURLs(urls) {
                self.showToast(feedback)
            }
        }
    }

    func requestConfirmation(_ request: DestructiveConfirmationRequest, onConfirm: @escaping () -> Void) {
        pendingConfirmation = request
        pendingConfirmAction = onConfirm
        pendingConfirmWithModeAction = nil
    }

    func requestConfirmationWithMode(_ request: DestructiveConfirmationRequest, onConfirm: @escaping (Bool) -> Void) {
        pendingConfirmation = request
        pendingConfirmAction = nil
        pendingConfirmWithModeAction = onConfirm
    }

    // MARK: - Stage p13: Empty Trash Confirmation & Execution (User-only)

    func requestEmptyTrashConfirmation() {
        guard !isEmptyingTrash else { return }
        #if DEBUG
        debugEmptyTrashIntercepted = false
        #endif
        trashInspectTask?.cancel()
        showingEmptyTrashSheet = true
        isInspectingTrash = true
        emptyTrashSummary = nil

        let emptier = self.trashEmptier
        let fallbackBytes = statusStore.snapshot?.trashSize
        let fallbackApprox = statusStore.snapshot?.trashApprox ?? false
        trashInspectTask = Task { [weak self] in
            let summary = await emptier.inspectTrash(
                fallbackStatusBytes: fallbackBytes,
                fallbackIsApprox: fallbackApprox
            )
            guard !Task.isCancelled, let self else { return }
            self.emptyTrashSummary = summary
            self.isInspectingTrash = false
        }
    }

    func cancelEmptyTrashConfirmation() {
        trashInspectTask?.cancel()
        trashInspectTask = nil
        isInspectingTrash = false
        showingEmptyTrashSheet = false
        #if DEBUG
        debugEmptyTrashIntercepted = false
        #endif
    }

    /// MUST only be called from `EmptyTrashConfirmationSheet`'s explicit user confirm action.
    func executeConfirmedEmptyTrash() {
        guard !isEmptyingTrash else { return }
        #if DEBUG
        if debugEmptyTrashIntercepted {
            showingEmptyTrashSheet = false
            debugEmptyTrashIntercepted = false
            showToast("调试预览模式：已拦截清空废纸篓操作")
            return
        }
        #endif

        isEmptyingTrash = true
        let emptier = self.trashEmptier
        Task { [weak self] in
            let result = await emptier.emptyTrash()
            guard let self else { return }
            self.isEmptyingTrash = false
            self.showingEmptyTrashSheet = false
            self.handleTrashEmptyCompleted(result)
        }
    }

    func handleTrashEmptyCompleted(_ result: TrashEmptyResult) {
        lastTrashEmptyResult = result
        showToast(result.summaryToastMessage)
        if !result.wasCancelled && !result.accessDenied && (result.isFullSuccess || result.isPartialSuccess) {
            analyzeStore.markTrashEmptied()
            analyzeStore.invalidateAllCacheAndRefreshIfNeeded()
            Task {
                await statusStore.refreshOnce()
                historyStore.load()
            }
        }
    }

    func openTrashInFinder() {
        let trashURL = LiveTrashEmptier.defaultTrashDirectory()
        NSWorkspace.shared.open(trashURL)
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        toastMessage = message
        toastTask = Task {
            try? await Task.sleep(for: .seconds(2.8))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    #if DEBUG
    /// Waits until the real dry-run scan has completely finished (`isScanning == false`),
    /// then builds the confirmation sheet strictly from the completed `cleanStore.report`
    /// so every number matches the page behind it (never opening mid-scan with partial numbers).
    private func presentLivePreviewConfirmationForDebug() async {
        // Default 900s (15m) budget, overridable by `-MoleGUIConfirmTimeout <seconds>`; never pop a partial/mismatched sheet.
        let timeoutSeconds = launchOptions.confirmTimeoutSeconds
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while cleanStore.isScanning && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(250))
        }

        guard !cleanStore.isScanning else {
            let mins = Int(ceil(timeoutSeconds / 60.0))
            showToast("调试预览超时：dry-run 扫描超过 \(mins) 分钟（\(Int(timeoutSeconds)) 秒）未完成，未展示未完成确认弹窗")
            return
        }

        if launchOptions.expandClean || launchOptions.partialCleanSelection {
            cleanStore.applyDebugExpandAndPartialSelection(
                expand: launchOptions.expandClean,
                partialSelection: launchOptions.partialCleanSelection
            )
        }

        guard launchOptions.showConfirmSheet else { return }

        if let liveRequest = cleanStore.hasPerItemSelection
            ? cleanStore.buildSelectionConfirmationRequest()
            : cleanStore.buildConfirmationRequest() {
            // DEBUG preview hook: displays real completed dry-run data, but intercepts confirm so nothing destructive ever runs.
            requestConfirmationWithMode(liveRequest) { [weak self] _ in
                self?.showToast("调试预览模式：已拦截真实清理命令")
            }
        } else {
            // Only reached if the completed real dry-run scan yielded 0 items; clearly labeled as debug sample.
            let fallback = DestructiveConfirmationRequest(
                title: "确认清理？（调试示例数据）",
                subtitle: "当前实机预览已完成但无可清理项，以下为调试示例占位视图",
                commandDisplay: "mo clean",
                arguments: ["clean"],
                estimatedBytes: 0,
                estimatedDisplay: "0 B（调试示例）",
                categories: ["当前无待清理项目（调试示例数据）"],
                deletionBehavior: .permanent,
                confirmButtonLabel: "确认清理（调试示例）",
                warningNote: "此弹窗为调试钩子占位预览，点击确认不会执行任何真实删除。"
            )
            requestConfirmation(fallback) { [weak self] in
                self?.showToast("调试预览模式：已拦截真实清理命令")
            }
        }
    }

    /// DEBUG-only read-only discovery hook for verifying Uninstall related-file scanning & Trash confirmation sheet.
    /// Strictly intercepts confirm so Trash removal NEVER executes.
    private func runDebugUninstallInspection() async {
        // Wait for app list to finish loading (up to 15s)
        let listDeadline = Date().addingTimeInterval(15.0)
        while uninstallStore.isLoading && Date() < listDeadline {
            try? await Task.sleep(for: .milliseconds(200))
        }

        if let target = launchOptions.inspectAppTarget {
            if target.hasPrefix("/") {
                _ = await uninstallStore.handleDroppedURLs([URL(fileURLWithPath: target)])
            } else {
                let lower = target.lowercased()
                if let match = uninstallStore.currentTabItems.first(where: {
                    $0.name.lowercased() == lower
                        || $0.bundleIdentifier.lowercased() == lower
                        || $0.name.lowercased().contains(lower)
                }) {
                    uninstallStore.inspectApp(match)
                }
            }
        }

        // Wait for related-file scan to complete (up to 25s)
        let scanDeadline = Date().addingTimeInterval(25.0)
        while (uninstallStore.isScanningRelated || (launchOptions.inspectAppTarget != nil && uninstallStore.scanReport == nil))
                && Date() < scanDeadline {
            try? await Task.sleep(for: .milliseconds(200))
        }

        if launchOptions.autoTrashDummyUninstall,
           !uninstallStore.isScanningRelated {
            let paths = uninstallStore.selectedFiles.map(\.path)
            if DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: paths) {
                uninstallStore.executeConfirmedTrashRemoval()
                let trashDeadline = Date().addingTimeInterval(15.0)
                while (uninstallStore.isTrashing || uninstallStore.postTrashState == nil) && Date() < trashDeadline {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                if launchOptions.autoUndoAfterDummyTrash {
                    try? await Task.sleep(for: .milliseconds(400))
                    _ = await uninstallStore.undoLastTrash()
                }
            }
            return
        }

        if launchOptions.showConfirmSheet,
           !uninstallStore.isScanningRelated,
           let req = uninstallStore.buildTrashConfirmationRequest() {
            requestConfirmation(req) { [weak self] in
                self?.showToast("调试预览模式：已拦截移至废纸篓操作")
            }
        }
    }

    /// DEBUG-only fixture simulating clicking ↻ on a removed app (exercises the exact `rescanInspectedApp` missing-bundle path).
    private func presentRemovedAppFixtureForDebug() async {
        let listDeadline = Date().addingTimeInterval(15.0)
        while uninstallStore.isLoading && Date() < listDeadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let missingPath = (NSHomeDirectory() as NSString).appendingPathComponent("Scratch/MoleGUI-p6-fixtures/Dummy P6 Missing.app")
        let ghostApp = InstalledApp(
            name: "Dummy P6",
            bundleIdentifier: "com.wszf.dummy.molegui-p6",
            path: missingPath,
            sizeBytes: 12_000,
            source: "拖拽导入"
        )
        uninstallStore.inspectedApp = ghostApp
        uninstallStore.rescanInspectedApp()
    }

    /// DEBUG-only synthetic Clean post-run result fixture (never runs real `mo clean`).
    func presentSyntheticCleanResultFixtureForDebug() {
        let freeNow = statusStore.snapshot?.primaryDisk?.free ?? 41_200_000_000
        cleanStore.report = nil
        cleanStore.snapshot = nil
        cleanStore.selectionModel = nil
        cleanStore.selectionResult = nil
        cleanStore.executionResult = CleanExecutionResult(
            removedBytes: 2_680_000_000,
            removedText: "2.68 GB",
            itemsRemoved: 248,
            freeSpaceBefore: freeNow - 2_680_000_000,
            freeSpaceAfter: freeNow,
            freeSpaceAfterText: ByteSizeParser.formatDecimal(freeNow),
            failures: [],
            rawLog: "$ mo clean (DEBUG synthetic fixture)\nRemoved: 2.68GB (248 items)\nFree space: \(ByteSizeParser.formatDecimal(freeNow))\n"
        )
        cleanStore.liveLog = cleanStore.executionResult?.rawLog ?? ""
    }

    /// DEBUG-only synthetic Purge post-run result fixture (never runs real `mo purge`).
    func presentSyntheticPurgeResultFixtureForDebug() {
        let freeNow = statusStore.snapshot?.primaryDisk?.free ?? 41_200_000_000
        purgeStore.report = nil
        purgeStore.executionResult = PurgeExecutionResult(
            removedCount: 5,
            removedBytes: 4_850_000_000,
            removedText: "4.85 GB",
            freeSpaceBefore: freeNow - 4_850_000_000,
            freeSpaceAfter: freeNow,
            freeSpaceAfterText: ByteSizeParser.formatDecimal(freeNow),
            failures: [],
            rawLog: "$ mo purge --yes (DEBUG synthetic fixture)\n✓ ~/Projects/demo/build, 2.40GB\n✓ ~/Projects/demo/node_modules, 2.45GB\nSpace freed: 4.85GB\n"
        )
        purgeStore.liveLog = purgeStore.executionResult?.rawLog ?? ""
    }

    /// DEBUG-only synthetic fixture to verify the ConfirmationSheet admin authorization notice visually
    /// using nonexistent dummy paths (never executed on any real file).
    private func presentSyntheticAdminConfirmFixtureForDebug() {
        let dummyApp = InstalledApp(
            name: "Dummy Admin Fixture",
            bundleIdentifier: "com.wszf.dummy.admin-preview",
            path: "/Applications/Dummy Admin Fixture.app",
            sizeBytes: 28_400_000,
            source: "调试示例"
        )
        let files = [
            RelatedFile(
                path: "/Applications/Dummy Admin Fixture.app",
                category: .appBundle,
                sizeBytes: 28_400_000,
                isDirectory: true,
                matchReason: .primaryBundle,
                needsAdmin: true
            ),
            RelatedFile(
                path: "/Library/LaunchDaemons/com.wszf.dummy.admin-preview.plist",
                category: .launchAgents,
                sizeBytes: 4_096,
                isDirectory: false,
                matchReason: .bundleIdentifier("com.wszf.dummy.admin-preview"),
                needsAdmin: true
            ),
            RelatedFile(
                path: (NSHomeDirectory() as NSString).appendingPathComponent("Library/Preferences/com.wszf.dummy.admin-preview.plist"),
                category: .preferences,
                sizeBytes: 12_288,
                isDirectory: false,
                matchReason: .bundleIdentifier("com.wszf.dummy.admin-preview"),
                needsAdmin: false
            ),
        ]
        let report = UninstallScanReport(app: dummyApp, relatedFiles: files)
        uninstallStore.inspectedApp = dummyApp
        uninstallStore.scanReport = report
        uninstallStore.selectedFileIDs = Set(files.map(\.id))

        if let req = uninstallStore.buildTrashConfirmationRequest() {
            requestConfirmation(req) { [weak self] in
                self?.showToast("调试预览模式：已拦截管理员授权废纸篓示例操作")
            }
        }
    }

    /// DEBUG-only fixture execution hook: strictly refuses unless the active fixture directory is
    /// inside `~/Scratch/` and named `molegui-clean-fixture-*` or `molegui-p8-fixture-*`, AND every
    /// selected item basename carries an explicit MoleGUI fixture safety marker.
    /// Never runs against real user home files.
    private func executeDebugCleanFixtureIfSafe(fixtureDir: String) async {
        guard let validated = DebugHookConfig.validatedExtraWatchDirectory(fixtureDir) else {
            return
        }
        let dirBase = URL(fileURLWithPath: validated).lastPathComponent
        let dirSafe = dirBase.hasPrefix("molegui-clean-fixture-") || dirBase.hasPrefix("molegui-p8-fixture-")
        guard dirSafe,
              cleanStore.activeFixtureHomeDirectory == validated,
              let model = cleanStore.selectionModel,
              model.selectedCount > 0
        else {
            return
        }
        let allSafeFixtureItems = model.selectedItems.allSatisfy { item in
            let base = URL(fileURLWithPath: item.path).lastPathComponent
            let hasMarker = base.contains("molegui-clean-fixture")
                || base.contains("molegui-clean-test")
                || base.contains("molegui-p8-fixture")
            return item.path.hasPrefix(validated + "/") && hasMarker
        }
        guard allSafeFixtureItems else { return }

        cleanStore.executeConfirmedSelection(mode: .moveToTrash, freeSpaceBefore: nil) { [weak self] in
            // Record exact resulting Trash URLs into a marker file inside the fixture dir so cleanup
            // only ever removes those exact returned paths (asserting parent == ~/.Trash + marker).
            guard let records = self?.cleanStore.selectionResult?.trashRecords else { return }
            let paths = records.compactMap(\.trashPath).joined(separator: "\n")
            let logURL = URL(fileURLWithPath: validated).appendingPathComponent(".trashed-fixture-paths.txt")
            try? paths.write(to: logURL, atomically: true, encoding: .utf8)
        }
    }
    #endif
}
