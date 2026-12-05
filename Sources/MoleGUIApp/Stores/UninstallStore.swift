import AppKit
import Foundation
import MoleCore

@MainActor
@Observable
final class UninstallStore {
    private let runner: MoleRunning
    private let scanner: RelatedFileScanning
    let trashCoordinator: CompositeTrashCoordinator
    let trashRestorer: TrashRestoring
    let allowlist: UninstallPathAllowlist

    var onAppTrashed: ((String, String?) -> Void)?
    var onBeforeUndoRestore: ((String, String?) -> Void)?
    var onEnvironmentMutated: (() -> Void)?

    private var listTask: Task<Void, Never>?
    private var loadingTab: UninstallTab?
    private var scanTask: Task<Void, Never>?
    private var molePreviewTask: Task<Void, Never>?
    private var trashTask: Task<Void, Never>?
    private var trashProgressTask: Task<Void, Never>?
    private var activeTrashHandle: TrashExecutionHandle?

    var activeTab: UninstallTab = .applications
    var apps: [InstalledApp] = []
    var extrasByTab: [UninstallTab: [InstalledApp]] = [:]

    var isLoading = false
    var isScanningRelated = false
    var isPreviewingMole = false
    var isTrashing = false
    var isCancellingTrash = false
    var isUndoingTrash = false
    var trashProgress: CleanExecutionProgress?
    var trashCompletionTransition: OperationCompletionSummary?

    var showsTrashProgressStage: Bool {
        (isTrashing && trashProgress != nil) || trashCompletionTransition != nil
    }

    var inspectedApp: InstalledApp?
    var scanReport: UninstallScanReport?
    var selectedFileIDs: Set<String> = []
    var lastTrashResult: TrashRemovalResult?
    var postTrashState: UninstallPostTrashState?
    var missingAppNotice: MissingAppNotice?
    var pendingNextApp: InstalledApp?
    var molePreview: UninstallDryRunPreview?
    var errorMessage: String?
    var inventoryScrollResetNonce: Int = 0

    init(
        runner: MoleRunning,
        scanner: RelatedFileScanning = LocalRelatedFileScanner(),
        trashCoordinator: CompositeTrashCoordinator = CompositeTrashCoordinator(),
        trashRestorer: TrashRestoring = LiveTrashRestorer(),
        allowlist: UninstallPathAllowlist = UninstallPathAllowlist()
    ) {
        self.runner = runner
        self.scanner = scanner
        self.trashCoordinator = trashCoordinator
        self.trashRestorer = trashRestorer
        self.allowlist = allowlist
    }

    var currentTabItems: [InstalledApp] {
        switch activeTab {
        case .applications:
            return apps
        case .plugins, .widgets, .preferencePanes:
            return extrasByTab[activeTab] ?? []
        }
    }

    var selectedFiles: [RelatedFile] {
        guard let report = scanReport else { return [] }
        return report.relatedFiles.filter { selectedFileIDs.contains($0.id) && $0.isSelectable }
    }

    var selectedTotalBytes: Int64 {
        selectedFiles.reduce(0) { $0 + $1.sizeBytes }
    }

    var selectedAdminCount: Int {
        selectedFiles.filter(\.needsAdmin).count
    }

    var removableFilesCount: Int {
        guard let report = scanReport, report.app.canUninstall else { return 0 }
        return report.relatedFiles.filter(\.isSelectable).count
    }

    /// True when the detail pane should show the dedicated full-pane Post-Trash Result Card.
    var showsFullPostTrashResultCard: Bool {
        guard let post = postTrashState else { return false }
        let hasRemainingFiles = !(scanReport?.relatedFiles.isEmpty ?? true)
        return post.bundleWasRemoved && !hasRemainingFiles
    }

    var canRequestTrashRemoval: Bool {
        guard missingAppNotice == nil, !showsFullPostTrashResultCard else { return false }
        guard let app = inspectedApp, app.canUninstall, !app.isRunning else { return false }
        guard !isScanningRelated, !isTrashing, !isUndoingTrash else { return false }
        let files = selectedFiles
        guard !files.isEmpty else { return false }
        // If no post-trash residual context exists, require the primary bundle itself to still exist.
        if postTrashState == nil && !UninstallPostActionHelper.isAppBundlePresent(app) {
            return false
        }
        return true
    }

    var canUseTerminalHandoff: Bool {
        guard missingAppNotice == nil, !showsFullPostTrashResultCard else { return false }
        guard let app = inspectedApp, app.kind == .application, app.canUninstall else { return false }
        if postTrashState?.bundleWasRemoved == true { return false }
        return UninstallPostActionHelper.isAppBundlePresent(app)
    }

    func cancel() {
        isCancellingTrash = false
        activeTrashHandle?.cancel()
        activeTrashHandle = nil
        listTask?.cancel()
        listTask = nil
        loadingTab = nil
        scanTask?.cancel()
        scanTask = nil
        molePreviewTask?.cancel()
        molePreviewTask = nil
        trashTask?.cancel()
        trashTask = nil
        trashProgressTask?.cancel()
        trashProgressTask = nil
        isLoading = false
        isScanningRelated = false
        isPreviewingMole = false
        isTrashing = false
        isUndoingTrash = false
        trashProgress = nil
        trashCompletionTransition = nil
    }

    func requestCancelTrash() {
        guard isTrashing else {
            cancel()
            return
        }
        guard !isCancellingTrash else { return }
        isCancellingTrash = true
        activeTrashHandle?.cancel()
    }

    // MARK: - Discovery (Read-Only)

    func loadApps() {
        loadItems(for: activeTab, force: true)
    }

    func loadItemsIfNeeded(for tab: UninstallTab) {
        if isLoading && loadingTab == tab { return }
        switch tab {
        case .applications:
            if apps.isEmpty {
                loadItems(for: .applications, force: false)
            }
        case .plugins, .widgets, .preferencePanes:
            if extrasByTab[tab] == nil {
                loadItems(for: tab, force: false)
            }
        }
    }

    func loadItems(for tab: UninstallTab, force: Bool) {
        listTask?.cancel()
        loadingTab = tab
        isLoading = true
        errorMessage = nil

        let runner = self.runner
        let scanner = self.scanner

        listTask = Task { [weak self] in
            if tab == .applications {
                var moleItems: [UninstallAppItem] = []
                if runner.binaryPath() != nil {
                    do {
                        let res = try await runner.run(arguments: ["uninstall", "--list"])
                        if !Task.isCancelled {
                            moleItems = (try? UninstallListJSONParser.parse(res.stdout)) ?? []
                        }
                    } catch is CancellationError {
                        self?.isLoading = false
                        return
                    } catch {
                        // Fall back cleanly to direct filesystem discovery of `/Applications` & `~/Applications`.
                    }
                }
                guard !Task.isCancelled else { return }
                let discovered = await scanner.discoverApplications(moleInventory: moleItems)
                guard !Task.isCancelled else { return }
                let liveOnly = UninstallPostActionHelper.pruneMissingApps(discovered)
                self?.apps = liveOnly
                if self?.loadingTab == .applications {
                    self?.loadingTab = nil
                    self?.isLoading = false
                }
                self?.reconcileInspectedAppAfterListRefresh()
            } else {
                let discovered = await scanner.discoverExtras(for: tab)
                guard !Task.isCancelled else { return }
                let liveOnly = UninstallPostActionHelper.pruneMissingApps(discovered)
                self?.extrasByTab[tab] = liveOnly
                if self?.loadingTab == tab {
                    self?.loadingTab = nil
                    self?.isLoading = false
                }
                self?.reconcileInspectedAppAfterListRefresh()
            }
        }
    }

    // MARK: - Related File Scanning (Read-Only)

    func inspectApp(_ app: InstalledApp, orderedVisibleItems: [InstalledApp] = []) {
        scanTask?.cancel()
        molePreviewTask?.cancel()

        // Guard: never open a dead/deleted bundle as a live 0 B app.
        if !UninstallPostActionHelper.isAppBundlePresent(app) {
            transitionToRemovedState(for: app, orderedVisibleItems: orderedVisibleItems)
            return
        }

        // Refresh live running status before scanning
        let liveRunning = Self.isBundleRunning(app.bundleIdentifier)
        let refreshedApp = InstalledApp(
            name: app.name,
            bundleIdentifier: app.bundleIdentifier,
            executableName: app.executableName,
            version: app.version,
            path: app.path,
            sizeBytes: app.sizeBytes,
            source: app.source,
            kind: app.kind,
            isSystemOrProtected: app.isSystemOrProtected,
            protectionReason: app.protectionReason,
            isRunning: liveRunning,
            uninstallName: app.uninstallName
        )

        inspectedApp = refreshedApp
        scanReport = nil
        selectedFileIDs = []
        lastTrashResult = nil
        postTrashState = nil
        missingAppNotice = nil
        pendingNextApp = nil
        molePreview = nil
        isScanningRelated = true
        errorMessage = nil

        let scanner = self.scanner
        scanTask = Task { [weak self] in
            let report = await scanner.scanRelatedFiles(for: refreshedApp, includePrimaryBundle: true)
            guard !Task.isCancelled else { return }
            self?.inspectedApp = report.app
            self?.scanReport = report
            self?.selectedFileIDs = report.defaultSelectedIDs
            self?.isScanningRelated = false
        }
    }

    /// Safe per-app refresh (↻ button in detail header):
    /// - If the inspected app bundle no longer exists on disk, NEVER wipes `postTrashState` into a blank 0 B detail;
    ///   instead preserves the post-trash result card or transitions to the dedicated 「已移除」 state and drops the ghost from the list.
    /// - If the bundle still exists, rescans directly from disk with no stale cache.
    func rescanInspectedApp(orderedVisibleItems: [InstalledApp] = []) {
        guard let app = inspectedApp else { return }
        scanTask?.cancel()
        molePreviewTask?.cancel()

        let currentPost = postTrashState
        let scanner = self.scanner
        isScanningRelated = true
        errorMessage = nil

        scanTask = Task { [weak self] in
            let decision = await UninstallPostActionHelper.evaluateRescan(
                for: app,
                previousPostTrash: currentPost,
                scanner: scanner
            )
            guard !Task.isCancelled else { return }
            self?.isScanningRelated = false

            switch decision {
            case .activeReport(let freshReport):
                self?.missingAppNotice = nil
                if self?.postTrashState?.bundleWasRemoved == true {
                    self?.postTrashState = nil
                }
                self?.inspectedApp = freshReport.app
                self?.scanReport = freshReport
                self?.selectedFileIDs = freshReport.defaultSelectedIDs
            case .alreadyRemovedWithTrashResult(let preserved):
                self?.postTrashState = preserved
                self?.lastTrashResult = preserved.result
                self?.missingAppNotice = nil
                self?.scanReport = nil
                self?.selectedFileIDs = []
                self?.dropAppFromInventory(app, orderedVisibleItems: orderedVisibleItems)
            case .missingBundle(let notice):
                self?.missingAppNotice = notice
                self?.postTrashState = nil
                self?.scanReport = nil
                self?.selectedFileIDs = []
                self?.dropAppFromInventory(app, orderedVisibleItems: orderedVisibleItems)
            }
        }
    }

    /// Inspects a dropped file URL (`.app`, Finder alias to `.app`, `.prefPane`, `.qlgenerator`, `.saver`, `.plugin`, etc.).
    @discardableResult
    func handleDroppedURLs(_ urls: [URL]) async -> String? {
        for url in urls {
            if let inspected = await scanner.inspectBundle(at: url, source: "拖拽导入") {
                activeTab = inspected.kind.tab
                if inspected.kind == .application {
                    if !apps.contains(where: { $0.id == inspected.id }) {
                        apps.insert(inspected, at: 0)
                    }
                } else {
                    var list = extrasByTab[inspected.kind.tab] ?? []
                    if !list.contains(where: { $0.id == inspected.id }) {
                        list.insert(inspected, at: 0)
                        extrasByTab[inspected.kind.tab] = list
                    }
                }
                inspectApp(inspected)
                return "已扫描「\(inspected.name)」的关联文件"
            }
        }
        return "未识别为可卸载的应用、插件或偏好设置面板（请拖入 .app / .prefPane / 插件包）"
    }

    /// Gracefully asks a running target application to quit (never force-quits), then rescans.
    func quitInspectedAppAndRescan() async -> String {
        guard let app = inspectedApp else { return "未选中应用" }
        let lowerID = app.bundleIdentifier.lowercased()
        guard lowerID != "unknown", !lowerID.isEmpty else {
            return "无法识别该应用的 Bundle ID，请手动退出后再重新扫描"
        }

        let running = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier?.lowercased() == lowerID
        }
        guard !running.isEmpty else {
            rescanInspectedApp()
            return "「\(app.name)」已退出，正在重新扫描"
        }

        for proc in running {
            _ = proc.terminate()
        }

        let deadline = Date().addingTimeInterval(2.5)
        while Date() < deadline {
            if !Self.isBundleRunning(app.bundleIdentifier) {
                break
            }
            try? await Task.sleep(for: .milliseconds(200))
        }

        rescanInspectedApp()
        if Self.isBundleRunning(app.bundleIdentifier) {
            return "已向「\(app.name)」发送退出请求，请在应用确认保存并退出后点击「重新扫描」"
        }
        return "已退出「\(app.name)」，正在重新扫描关联文件"
    }

    // MARK: - Selection Management

    func toggleFileSelection(_ file: RelatedFile) {
        guard let app = inspectedApp, app.canUninstall, file.isSelectable else { return }
        if selectedFileIDs.contains(file.id) {
            selectedFileIDs.remove(file.id)
        } else {
            selectedFileIDs.insert(file.id)
        }
    }

    func selectAllRemovable() {
        guard let report = scanReport, report.app.canUninstall else { return }
        selectedFileIDs = Set(report.relatedFiles.filter(\.isSelectable).map(\.id))
    }

    func deselectAll() {
        selectedFileIDs.removeAll()
    }

    // MARK: - Trash Confirmation & Execution (ONLY via Confirmation Sheet)

    func buildTrashConfirmationRequest() -> DestructiveConfirmationRequest? {
        guard canRequestTrashRemoval, let app = inspectedApp else { return nil }
        let files = selectedFiles
        guard !files.isEmpty else { return nil }

        let totalBytes = selectedTotalBytes
        let totalDisplay = ByteSizeParser.formatDecimal(totalBytes)
        let adminSelectedCount = files.filter(\.needsAdmin).count
        let uncheckedAdminCount = (scanReport?.adminOnlyCount ?? 0) - adminSelectedCount
        let adminNote = uncheckedAdminCount > 0
            ? "；另有 \(uncheckedAdminCount) 项需要管理员授权的文件保持未勾选"
            : ""

        let itemsDisplay = files.map { file in
            let adminTag = file.needsAdmin ? " [需管理员授权]" : ""
            return "[\(file.category.displayName)] \(abbreviateHomePath(file.path)) · \(file.sizeDisplay)\(adminTag)"
        }

        let commandText = adminSelectedCount > 0
            ? "macOS Finder / NSWorkspace 移至废纸篓（\(files.count) 项，含 \(adminSelectedCount) 项管理员授权）"
            : "macOS Finder / FileManager 移至废纸篓（\(files.count) 项 · 安全白名单校验）"

        return DestructiveConfirmationRequest(
            title: "确认将「\(app.name)」移至废纸篓？",
            subtitle: "将把已勾选的 \(files.count) 项文件（含所选程序本体与关联残留）移入系统废纸篓，随时可从废纸篓恢复",
            commandDisplay: commandText,
            arguments: [],
            estimatedBytes: totalBytes,
            estimatedDisplay: totalDisplay,
            categories: itemsDisplay,
            deletionBehavior: .trash,
            confirmButtonLabel: "移至废纸篓（\(files.count) 项）",
            warningNote: "所有勾选项目均仅移至系统废纸篓（绝不执行 rm 永久删除），且严格限制在允许的应用与资料库目录内\(adminNote)。",
            adminAuthorizedCount: adminSelectedCount
        )
    }

    /// Executes Finder/FileManager Trash removal strictly AFTER explicit user confirmation.
    /// Records destination Trash URLs for Reveal/Undo, updates inventory + disk ring + history,
    /// and transitions cleanly to the first-class Post-Trash Result state.
    func executeConfirmedTrashRemoval(orderedVisibleItems: [InstalledApp] = []) {
        guard canRequestTrashRemoval, let app = inspectedApp else { return }
        let targets = selectedFiles
        guard !targets.isEmpty else { return }

        trashTask?.cancel()
        trashProgressTask?.cancel()
        activeTrashHandle?.cancel()
        isTrashing = true
        isCancellingTrash = false
        lastTrashResult = nil
        trashCompletionTransition = nil
        errorMessage = nil

        // Inform SmartDelete before trashing so our own uninstall never triggers a duplicate prompt.
        onAppTrashed?(app.path, app.bundleIdentifier)

        let coordinator = self.trashCoordinator
        let allowlist = self.allowlist
        let snapshotOrder = orderedVisibleItems.isEmpty ? currentTabItems : orderedVisibleItems
        let totalBytes = targets.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }

        trashProgress = CleanExecutionProgress(
            completed: 0,
            total: targets.count,
            processedBytes: 0,
            totalBytes: totalBytes,
            currentPath: targets.first.map { abbreviateHomePath($0.path) } ?? "",
            currentDisplayName: targets.first?.name ?? app.name,
            currentItemBytes: targets.first?.sizeBytes,
            currentSection: nil,
            phaseLabel: "正在将「\(app.name)」及关联文件移至废纸篓（可恢复）",
            elapsed: 0,
            currentItemStartedAt: Date(),
            isHeartbeat: false,
            isIndeterminate: false,
            recentCompletedPaths: []
        )

        let handle = coordinator.startMoveToTrash(
            items: targets,
            allowlist: allowlist,
            heartbeatIntervalMilliseconds: 200
        )
        activeTrashHandle = handle

        trashProgressTask = Task { [weak self] in
            for await progress in handle.progressStream {
                self?.trashProgress = progress
            }
        }

        trashTask = Task { [weak self] in
            let result = await handle.resultTask.value
            guard let self else { return }
            await self.trashProgressTask?.value
            self.trashProgressTask = nil
            self.activeTrashHandle = nil

            let prevBytes = self.trashProgress?.processedBytes ?? 0
            let finalElapsed = self.trashProgress?.elapsed ?? 0
            let wasCancelled = self.isCancellingTrash || result.wasAdminCancelled

            self.trashProgress = CleanExecutionProgress(
                completed: wasCancelled ? result.trashedPaths.count : targets.count,
                total: targets.count,
                processedBytes: result.freedBytes,
                totalBytes: totalBytes,
                currentPath: "",
                currentDisplayName: wasCancelled ? "已取消" : "已完成",
                phaseLabel: wasCancelled ? "已停止移至废纸篓" : "移至废纸篓完成",
                elapsed: finalElapsed,
                isHeartbeat: false,
                isIndeterminate: false,
                recentCompletedPaths: self.trashProgress?.recentCompletedPaths ?? []
            )

            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                self.trashCompletionTransition = OperationCompletionSummary(
                    targetBytes: result.freedBytes,
                    startBytes: min(prevBytes, result.freedBytes),
                    itemCount: result.trashedPaths.count,
                    wasCancelled: wasCancelled,
                    hasFailures: result.hasPartialFailure,
                    style: .trash,
                    title: wasCancelled
                        ? "已取消 · 已移入 \(result.trashedPaths.count) 项"
                        : "已将「\(app.name)」移至废纸篓",
                    subtitle: "可随时在结果卡中查看废纸篓或一键撤销还原"
                )
                try? await Task.sleep(for: .milliseconds(720))
            }

            self.trashCompletionTransition = nil
            self.trashProgress = nil
            self.lastTrashResult = result
            self.isTrashing = false
            self.isCancellingTrash = false

            let trashedSet = Set(result.trashedPaths)
            let bundleWasRemoved = trashedSet.contains(app.path) || !UninstallPostActionHelper.isAppBundlePresent(app)

            self.postTrashState = UninstallPostTrashState(
                app: app,
                result: result,
                bundleWasRemoved: bundleWasRemoved,
                restoreResult: nil
            )
            self.missingAppNotice = nil

            if bundleWasRemoved {
                self.dropAppFromInventory(app, orderedVisibleItems: snapshotOrder)
            }

            if let existing = self.scanReport {
                let remaining = existing.relatedFiles.filter {
                    !trashedSet.contains($0.path) && FileManager.default.fileExists(atPath: $0.path)
                }
                if remaining.isEmpty && bundleWasRemoved {
                    self.scanReport = nil
                    self.selectedFileIDs = []
                } else {
                    self.scanReport = UninstallScanReport(
                        app: existing.app,
                        relatedFiles: remaining,
                        scannedAt: Date(),
                        warnings: existing.warnings
                    )
                    let remainingIDs = Set(remaining.map(\.id))
                    self.selectedFileIDs = self.selectedFileIDs.intersection(remainingIDs)
                }
            }

            self.onEnvironmentMutated?()
        }
    }

    // MARK: - Post-Trash Actions: Reveal in Trash, Undo, Advance to Next

    func revealLastTrashedInFinder() -> Bool {
        guard let urls = postTrashState?.result.trashURLs, !urls.isEmpty else { return false }
        let existingURLs = urls.filter { FileManager.default.fileExists(atPath: $0.path) }
        guard !existingURLs.isEmpty else { return false }
        NSWorkspace.shared.activateFileViewerSelecting(existingURLs)
        return true
    }

    func undoLastTrash() async -> String {
        guard let post = postTrashState, post.result.canUndo, !isUndoingTrash else {
            return "当前没有可撤销的废纸篓记录"
        }

        isUndoingTrash = true
        defer { isUndoingTrash = false }

        // Suppress SmartDelete during our own undo restore.
        onBeforeUndoRestore?(post.app.path, post.app.bundleIdentifier)

        let restoreResult = await trashRestorer.restore(
            records: post.result.trashedRecords,
            allowlist: allowlist
        )

        let appRestored = restoreResult.restoredPaths.contains(post.app.path)
            || UninstallPostActionHelper.isAppBundlePresent(post.app)

        if appRestored {
            reinsertAppIntoInventory(post.app)
        }

        onEnvironmentMutated?()

        if restoreResult.isFullSuccess {
            postTrashState = nil
            lastTrashResult = nil
            missingAppNotice = nil
            pendingNextApp = nil
            inventoryScrollResetNonce &+= 1
            if appRestored {
                inspectApp(post.app)
            }
            return "已撤销并还原 \(restoreResult.restoredPaths.count) 项至原路径"
        }

        // Partial or failed restore: preserve result card with exact per-item restore diagnostics.
        postTrashState = UninstallPostTrashState(
            id: post.id,
            app: post.app,
            result: post.result,
            bundleWasRemoved: !appRestored,
            restoreResult: restoreResult
        )
        if restoreResult.restoredPaths.isEmpty {
            return "未能还原项目：\(restoreResult.failures.first?.outcome.detailText ?? "废纸篓中找不到原文件")"
        }
        return "已还原 \(restoreResult.restoredPaths.count) 项，另有 \(restoreResult.failures.count) 项未能还原"
    }

    /// Dismisses the Post-Trash Result Card or Missing-App Card and selects the next app
    /// in the current filtered/sorted list (or falls back to the clean empty/drop-zone state).
    func dismissPostActionAndSelectNext(orderedVisibleItems: [InstalledApp] = []) {
        let candidateNext = pendingNextApp
        postTrashState = nil
        missingAppNotice = nil
        lastTrashResult = nil
        pendingNextApp = nil
        scanReport = nil
        selectedFileIDs = []

        if let next = candidateNext, UninstallPostActionHelper.isAppBundlePresent(next) {
            inspectApp(next, orderedVisibleItems: orderedVisibleItems)
            return
        }
        let fallbackList = orderedVisibleItems.isEmpty ? currentTabItems : orderedVisibleItems
        if let firstLive = fallbackList.first(where: { UninstallPostActionHelper.isAppBundlePresent($0) }) {
            inspectApp(firstLive, orderedVisibleItems: fallbackList)
        } else {
            inspectedApp = nil
        }
    }

    // MARK: - Fallback: Mole CLI Dry-Run & Terminal Handoff

    func previewWithMoleDryRun() {
        guard canUseTerminalHandoff, let app = inspectedApp else { return }
        molePreviewTask?.cancel()
        isPreviewingMole = true
        molePreview = nil
        errorMessage = nil

        let args = ["uninstall", "--dry-run", app.uninstallName]
        let runner = self.runner

        molePreviewTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: args)
                guard !Task.isCancelled else { return }
                self?.molePreview = UninstallDryRunTextParser.parse(res.combinedOutput, appNames: [app.name])
                self?.isPreviewingMole = false
            } catch is CancellationError {
                self?.isPreviewingMole = false
            } catch {
                self?.errorMessage = error.localizedDescription
                self?.isPreviewingMole = false
            }
        }
    }

    func terminalCommandForInspectedApp() -> String {
        guard let app = inspectedApp, app.kind == .application else { return "mo uninstall" }
        let escaped = app.uninstallName.replacingOccurrences(of: "'", with: "'\\''")
        return "mo uninstall '\(escaped)'"
    }

    // MARK: - Internal State Helpers

    private func transitionToRemovedState(for app: InstalledApp, orderedVisibleItems: [InstalledApp]) {
        inspectedApp = app
        scanReport = nil
        selectedFileIDs = []
        molePreview = nil
        isScanningRelated = false

        if let existingPost = postTrashState, existingPost.app.id == app.id {
            postTrashState = UninstallPostTrashState(
                id: existingPost.id,
                app: existingPost.app,
                result: existingPost.result,
                bundleWasRemoved: true,
                restoreResult: existingPost.restoreResult
            )
            missingAppNotice = nil
        } else {
            postTrashState = nil
            missingAppNotice = MissingAppNotice(app: app)
        }
        dropAppFromInventory(app, orderedVisibleItems: orderedVisibleItems)
    }

    private func dropAppFromInventory(_ app: InstalledApp, orderedVisibleItems: [InstalledApp]) {
        let referenceOrder = orderedVisibleItems.isEmpty ? currentTabItems : orderedVisibleItems
        if pendingNextApp == nil || pendingNextApp?.id == app.id {
            pendingNextApp = UninstallPostActionHelper.nextAppAfterRemoving(removedID: app.id, from: referenceOrder)
        }
        apps.removeAll { $0.id == app.id }
        for tab in UninstallTab.allCases where tab != .applications {
            extrasByTab[tab]?.removeAll { $0.id == app.id }
        }
    }

    private func reinsertAppIntoInventory(_ app: InstalledApp) {
        if app.kind == .application {
            if !apps.contains(where: { $0.id == app.id }) {
                apps.insert(app, at: 0)
            }
        } else {
            var list = extrasByTab[app.kind.tab] ?? []
            if !list.contains(where: { $0.id == app.id }) {
                list.insert(app, at: 0)
                extrasByTab[app.kind.tab] = list
            }
        }
    }

    private func reconcileInspectedAppAfterListRefresh() {
        guard let app = inspectedApp else { return }
        if !UninstallPostActionHelper.isAppBundlePresent(app) && missingAppNotice == nil && postTrashState == nil {
            transitionToRemovedState(for: app, orderedVisibleItems: currentTabItems)
        }
    }

    // MARK: - Helpers

    func abbreviateHomePath(_ path: String) -> String {
        let home = allowlist.homeDirectory
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    private static func isBundleRunning(_ bundleID: String) -> Bool {
        let lower = bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !lower.isEmpty, lower != "unknown" else { return false }
        return NSWorkspace.shared.runningApplications.contains {
            $0.bundleIdentifier?.lowercased() == lower
        }
    }
}
