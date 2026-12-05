import AppKit
import Foundation
import MoleCore

@MainActor
@Observable
final class UninstallStore {
    private let runner: MoleRunning
    private let scanner: RelatedFileScanning
    let trashCoordinator: CompositeTrashCoordinator
    let allowlist: UninstallPathAllowlist
    var onAppTrashed: ((String, String?) -> Void)?

    private var listTask: Task<Void, Never>?
    private var loadingTab: UninstallTab?
    private var scanTask: Task<Void, Never>?
    private var molePreviewTask: Task<Void, Never>?
    private var trashTask: Task<Void, Never>?

    var activeTab: UninstallTab = .applications
    var apps: [InstalledApp] = []
    var extrasByTab: [UninstallTab: [InstalledApp]] = [:]

    var isLoading = false
    var isScanningRelated = false
    var isPreviewingMole = false
    var isTrashing = false

    var inspectedApp: InstalledApp?
    var scanReport: UninstallScanReport?
    var selectedFileIDs: Set<String> = []
    var lastTrashResult: TrashRemovalResult?
    var molePreview: UninstallDryRunPreview?
    var errorMessage: String?

    init(
        runner: MoleRunning,
        scanner: RelatedFileScanning = LocalRelatedFileScanner(),
        trashCoordinator: CompositeTrashCoordinator = CompositeTrashCoordinator(),
        allowlist: UninstallPathAllowlist = UninstallPathAllowlist()
    ) {
        self.runner = runner
        self.scanner = scanner
        self.trashCoordinator = trashCoordinator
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

    var removableFilesCount: Int {
        guard let report = scanReport, report.app.canUninstall else { return 0 }
        return report.relatedFiles.filter(\.isSelectable).count
    }

    var canRequestTrashRemoval: Bool {
        guard let app = inspectedApp, app.canUninstall, !app.isRunning else { return false }
        return !isScanningRelated && !isTrashing && !selectedFiles.isEmpty
    }

    func cancel() {
        listTask?.cancel()
        listTask = nil
        loadingTab = nil
        scanTask?.cancel()
        scanTask = nil
        molePreviewTask?.cancel()
        molePreviewTask = nil
        trashTask?.cancel()
        trashTask = nil
        isLoading = false
        isScanningRelated = false
        isPreviewingMole = false
        isTrashing = false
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
                self?.apps = discovered
                if self?.loadingTab == .applications {
                    self?.loadingTab = nil
                    self?.isLoading = false
                }
            } else {
                let discovered = await scanner.discoverExtras(for: tab)
                guard !Task.isCancelled else { return }
                self?.extrasByTab[tab] = discovered
                if self?.loadingTab == tab {
                    self?.loadingTab = nil
                    self?.isLoading = false
                }
            }
        }
    }

    // MARK: - Related File Scanning (Read-Only)

    func inspectApp(_ app: InstalledApp) {
        scanTask?.cancel()
        molePreviewTask?.cancel()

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

    func rescanInspectedApp() {
        guard let app = inspectedApp else { return }
        inspectApp(app)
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
            inspectApp(app)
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

        inspectApp(app)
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

    var selectedAdminCount: Int {
        selectedFiles.filter(\.needsAdmin).count
    }

    func buildTrashConfirmationRequest() -> DestructiveConfirmationRequest? {
        guard let app = inspectedApp, app.canUninstall, !app.isRunning else { return nil }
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
    /// User-writable items execute first via `LiveTrashRemover`, then any explicitly checked
    /// admin items via `LiveAdminTrashRemover` (`NSWorkspace.recycle` / Finder fallback).
    func executeConfirmedTrashRemoval() {
        guard let app = inspectedApp, app.canUninstall, !app.isRunning else { return }
        let targets = selectedFiles
        guard !targets.isEmpty else { return }

        trashTask?.cancel()
        isTrashing = true
        lastTrashResult = nil
        errorMessage = nil

        // Inform SmartDelete before trashing so our own uninstall never triggers a duplicate prompt.
        onAppTrashed?(app.path, app.bundleIdentifier)

        let coordinator = self.trashCoordinator
        let allowlist = self.allowlist

        trashTask = Task { [weak self] in
            let result = await coordinator.moveToTrash(items: targets, allowlist: allowlist)
            guard !Task.isCancelled else { return }
            self?.lastTrashResult = result
            self?.isTrashing = false

            // Remove trashed items from current view & refresh inventory
            let trashedSet = Set(result.trashedPaths)
            if trashedSet.contains(app.path) {
                self?.apps.removeAll { $0.id == app.id }
                for tab in UninstallTab.allCases where tab != .applications {
                    self?.extrasByTab[tab]?.removeAll { $0.id == app.id }
                }
            }
            if let existing = self?.scanReport {
                let remaining = existing.relatedFiles.filter { !trashedSet.contains($0.path) }
                self?.scanReport = UninstallScanReport(
                    app: existing.app,
                    relatedFiles: remaining,
                    scannedAt: Date(),
                    warnings: existing.warnings
                )
                self?.selectedFileIDs.subtract(trashedSet)
            }
        }
    }

    // MARK: - Fallback: Mole CLI Dry-Run & Terminal Handoff

    func previewWithMoleDryRun() {
        guard let app = inspectedApp, app.kind == .application else { return }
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
