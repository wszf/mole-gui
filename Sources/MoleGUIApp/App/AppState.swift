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
                presentPreviewConfirmationForDebug()
            }
            #endif
        case .analyze:
            if analyzeStore.snapshot == nil && !analyzeStore.isScanning {
                analyzeStore.scan(path: nil)
            }
        case .uninstall:
            if uninstallStore.apps.isEmpty && !uninstallStore.isLoading {
                uninstallStore.loadApps()
            }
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
    private func presentPreviewConfirmationForDebug() {
        let req = DestructiveConfirmationRequest(
            title: "确认清理？",
            subtitle: "将由 Mole CLI 执行用户级缓存与日志清理（不会使用 sudo）",
            commandDisplay: "mo clean",
            arguments: ["clean"],
            estimatedBytes: 2_690_000_000,
            estimatedDisplay: "2.69 GB+",
            categories: [
                "User app cache · 50 项 · 314 MB",
                "User app logs · 123 项 · 618 MB",
                "Geod temp files · 4,954 项 · 1.11 GB",
                "Messages preview attachment cache · 125 项 · 166 MB",
                "npm cache directory · 3 项 · 217 MB",
            ],
            deletionBehavior: .permanent,
            confirmButtonLabel: "确认清理 2.69 GB+",
            warningNote: "Mole 1.75 不支持单独勾选子分类，将清理全部符合白名单规则的用户级可清理项。"
        )
        // DEBUG preview hook: never executes any real destructive command!
        requestConfirmation(req) { [weak self] in
            self?.showToast("调试预览模式：已拦截真实清理命令")
        }
    }
    #endif
}
