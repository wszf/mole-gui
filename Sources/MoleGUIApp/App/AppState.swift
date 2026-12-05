import AppKit
import Foundation
import MoleCore
import SwiftUI

@MainActor
@Observable
final class AppState {
    let runner: LiveMoleRunner
    let launchOptions: LaunchOptions

    var selectedPage: NavigationPage
    var appearance: AppAppearance {
        didSet {
            UserDefaults.standard.set(appearance.rawValue, forKey: "MoleGUI.appearance")
            applyWindowAppearance()
        }
    }
    var customMolePath: String {
        didSet {
            UserDefaults.standard.set(customMolePath, forKey: "MoleGUI.customMolePath")
            runner.setCustomBinaryPath(customMolePath.isEmpty ? nil : customMolePath)
            Task { await refreshBinaryInfo() }
        }
    }

    /// Opt-in SmartDelete preference (default OFF; never touches Trash unless explicitly enabled by user).
    var smartDeleteEnabled: Bool {
        didSet {
            UserDefaults.standard.set(smartDeleteEnabled, forKey: "MoleGUI.smartDeleteEnabled")
        }
    }

    var moleBinaryPath: String?
    var moleVersion: String?
    var isCheckingBinary = false
    var brewInstallLog = ""
    var isInstallingViaBrew = false

    // Shared confirmation sheet
    var pendingConfirmation: DestructiveConfirmationRequest?
    var pendingConfirmAction: (() -> Void)?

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

    init(launchOptions: LaunchOptions = .parse()) {
        self.launchOptions = launchOptions
        let savedPath = UserDefaults.standard.string(forKey: "MoleGUI.customMolePath") ?? ""
        self.customMolePath = savedPath
        self.smartDeleteEnabled = UserDefaults.standard.object(forKey: "MoleGUI.smartDeleteEnabled") as? Bool ?? false
        let runner = LiveMoleRunner(customBinaryPath: savedPath.isEmpty ? nil : savedPath)
        self.runner = runner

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
        self.cleanStore = CleanStore(runner: runner)
        self.analyzeStore = AnalyzeStore(runner: runner)
        self.uninstallStore = UninstallStore(runner: runner)
        if let tab = launchOptions.uninstallTab {
            self.uninstallStore.activeTab = tab
        }
        self.purgeStore = PurgeStore(runner: runner)
        self.installerStore = InstallerStore(runner: runner)
        self.optimizeStore = OptimizeStore(runner: runner)
        self.historyStore = HistoryStore(runner: runner)

        self.moleBinaryPath = runner.binaryPath()
        applyWindowAppearance()
    }

    func cancelAllTasks() {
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
            window.backgroundColor = bg
        }
    }

    func bootstrap() async {
        applyWindowAppearance()
        await refreshBinaryInfo()
        guard moleBinaryPath != nil else { return }

        // Always fetch initial read-only status snapshot so sidebar ring + overview have live numbers
        await statusStore.refreshOnce()

        // Trigger safe read-only / dry-run initial load for the active page
        switch selectedPage {
        case .overview:
            if cleanStore.report == nil && !cleanStore.isScanning {
                cleanStore.startDryRunScan()
            }
        case .clean:
            if cleanStore.report == nil && !cleanStore.isScanning {
                cleanStore.startDryRunScan()
            }
            #if DEBUG
            if launchOptions.showConfirmSheet {
                Task { [weak self] in
                    await self?.presentLivePreviewConfirmationForDebug()
                }
            }
            #endif
        case .analyze:
            if analyzeStore.snapshot == nil && !analyzeStore.isScanning {
                analyzeStore.scan(path: nil)
            }
        case .uninstall:
            if let tab = launchOptions.uninstallTab {
                uninstallStore.activeTab = tab
            }
            uninstallStore.loadItemsIfNeeded(for: uninstallStore.activeTab)
            #if DEBUG
            if launchOptions.inspectAppTarget != nil || launchOptions.showConfirmSheet {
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
    }

    func refreshBinaryInfo() async {
        isCheckingBinary = true
        defer { isCheckingBinary = false }
        moleBinaryPath = runner.binaryPath()
        guard moleBinaryPath != nil else {
            moleVersion = nil
            return
        }
        do {
            let res = try await runner.run(arguments: ["--version"])
            let cleaned = ANSIStripper.clean(res.stdout)
            if let line = cleaned.components(separatedBy: "\n").first(where: { $0.localizedCaseInsensitiveContains("Mole version") }) {
                let version = line.replacingOccurrences(of: "Mole version", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
                moleVersion = version.isEmpty ? nil : version
            } else {
                moleVersion = cleaned.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "\n").first
            }
        } catch {
            moleVersion = nil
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

    /// User-initiated Homebrew installation when `mo` is missing. Never runs automatically.
    func installMoleViaHomebrew() {
        guard !isInstallingViaBrew else { return }
        isInstallingViaBrew = true
        brewInstallLog = "$ brew install mole\n"

        Task.detached { [weak self] in
            guard let appState = self else { return }
            let process = Process()
            let brewCandidates = ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"]
            guard let brewPath = brewCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) else {
                await MainActor.run {
                    appState.brewInstallLog += "错误：未找到 Homebrew，请先访问 https://brew.sh 安装 Homebrew。\n"
                    appState.isInstallingViaBrew = false
                }
                return
            }
            process.executableURL = URL(fileURLWithPath: brewPath)
            process.arguments = ["install", "mole"]
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = MoleBinaryLocator.defaultSearchPATH + ":" + (env["PATH"] ?? "")
            process.environment = env
            process.standardInput = FileHandle.nullDevice

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            pipe.fileHandleForReading.readabilityHandler = { [weak appState] handle in
                let data = handle.availableData
                if data.isEmpty {
                    handle.readabilityHandler = nil
                    return
                }
                if let text = String(data: data, encoding: .utf8) {
                    let clean = ANSIStripper.clean(text)
                    Task { @MainActor in
                        appState?.brewInstallLog += clean
                    }
                }
            }
            do {
                try process.run()
                process.waitUntilExit()
                pipe.fileHandleForReading.readabilityHandler = nil
                await MainActor.run {
                    appState.isInstallingViaBrew = false
                }
                await appState.refreshBinaryInfo()
            } catch {
                await MainActor.run {
                    appState.brewInstallLog += "安装失败：\(error.localizedDescription)\n"
                    appState.isInstallingViaBrew = false
                }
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

        if let report = cleanStore.report,
           report.totalCategoryCount > 0,
           let liveRequest = cleanStore.buildConfirmationRequest() {
            // DEBUG preview hook: displays real completed dry-run data, but intercepts confirm so nothing destructive ever runs.
            requestConfirmation(liveRequest) { [weak self] in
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

        if launchOptions.showConfirmSheet,
           !uninstallStore.isScanningRelated,
           let req = uninstallStore.buildTrashConfirmationRequest() {
            requestConfirmation(req) { [weak self] in
                self?.showToast("调试预览模式：已拦截移至废纸篓操作")
            }
        }
    }
    #endif
}
