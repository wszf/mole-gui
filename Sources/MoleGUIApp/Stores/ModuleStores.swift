import Foundation
import MoleCore

// MARK: - Uninstall Store

@MainActor
@Observable
final class UninstallStore {
    private let runner: MoleRunning
    private var listTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?

    var apps: [UninstallAppItem] = []
    var selectedAppIDs: Set<String> = []
    var isLoading = false
    var isPreviewing = false
    var preview: UninstallDryRunPreview?
    var errorMessage: String?

    init(runner: MoleRunning) {
        self.runner = runner
    }

    var selectedApps: [UninstallAppItem] {
        apps.filter { selectedAppIDs.contains($0.id) }
    }

    func cancel() {
        listTask?.cancel()
        listTask = nil
        previewTask?.cancel()
        previewTask = nil
        isLoading = false
        isPreviewing = false
    }

    func loadApps() {
        listTask?.cancel()
        isLoading = true
        errorMessage = nil
        let runner = self.runner

        listTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: ["uninstall", "--list"])
                guard !Task.isCancelled else { return }
                let parsed = try UninstallListJSONParser.parse(res.stdout)
                self?.apps = parsed
                self?.isLoading = false
            } catch is CancellationError {
                self?.isLoading = false
            } catch {
                self?.errorMessage = error.localizedDescription
                self?.isLoading = false
            }
        }
    }

    func previewSelectedApps() {
        let targets = selectedApps
        guard !targets.isEmpty else {
            preview = nil
            return
        }
        previewTask?.cancel()
        isPreviewing = true
        preview = nil
        errorMessage = nil

        let names = targets.map(\.uninstallName)
        let args = ["uninstall", "--dry-run"] + names
        let runner = self.runner

        previewTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: args)
                guard !Task.isCancelled else { return }
                let parsed = UninstallDryRunTextParser.parse(res.combinedOutput, appNames: targets.map(\.name))
                self?.preview = parsed
                self?.isPreviewing = false
            } catch is CancellationError {
                self?.isPreviewing = false
            } catch {
                self?.errorMessage = error.localizedDescription
                self?.isPreviewing = false
            }
        }
    }

    func terminalCommandForSelection() -> String {
        let targets = selectedApps
        guard !targets.isEmpty else { return "mo uninstall" }
        let quoted = targets.map { name -> String in
            let escaped = name.uninstallName.replacingOccurrences(of: "'", with: "'\\''")
            return "'\(escaped)'"
        }
        return "mo uninstall " + quoted.joined(separator: " ")
    }
}

// MARK: - Purge Store

@MainActor
@Observable
final class PurgeStore {
    private let runner: MoleRunning
    private var activeTask: Task<Void, Never>?

    var report: PurgePreviewReport?
    var liveLog: String = ""
    var isScanning = false
    var isExecuting = false
    var executionCompleteMessage: String?
    var errorMessage: String?

    init(runner: MoleRunning) {
        self.runner = runner
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isScanning = false
        isExecuting = false
    }

    func startDryRunScan() {
        cancel()
        isScanning = true
        errorMessage = nil
        executionCompleteMessage = nil
        liveLog = "$ mo purge --dry-run\n"
        let runner = self.runner

        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: ["purge", "--dry-run"]) { [weak store] chunk in
                    Task { @MainActor in
                        store?.liveLog += chunk
                    }
                }
                guard !Task.isCancelled else { return }
                store.report = PurgeDryRunTextParser.parse(res.combinedOutput)
                store.isScanning = false
            } catch is CancellationError {
                store.isScanning = false
            } catch MoleRunnerError.cancelled {
                store.isScanning = false
            } catch {
                store.errorMessage = error.localizedDescription
                store.isScanning = false
            }
        }
    }

    func buildConfirmationRequest() -> DestructiveConfirmationRequest? {
        guard let report, !report.items.isEmpty else { return nil }
        let safeItems = report.items.filter { !$0.isExternalVolume }
        guard !safeItems.isEmpty else { return nil }
        let sizeText = ByteSizeParser.formatDecimal(report.totalMeasuredBytes)
        return DestructiveConfirmationRequest(
            title: "确认清理项目构建产物？",
            subtitle: "将清理预览中所有符合条件的非活跃项目构建目录",
            commandDisplay: "mo purge --yes",
            arguments: ["purge", "--yes"],
            estimatedBytes: report.totalMeasuredBytes,
            estimatedDisplay: sizeText,
            categories: safeItems.map { "\($0.path) · \($0.sizeText)" },
            deletionBehavior: .permanent,
            confirmButtonLabel: "确认清理 \(sizeText)",
            warningNote: "mo purge --yes 会跳过近期活跃项目与云同步目录，但会永久删除其余已发现的构建产物（不进废纸篓）。如需逐个勾选，请使用「在终端中选择」。"
        )
    }

    /// MUST only be invoked from ConfirmationSheetView's confirmed action.
    func executeConfirmedPurge(onComplete: @escaping @MainActor () -> Void) {
        guard report != nil else { return }
        cancel()
        isExecuting = true
        errorMessage = nil
        liveLog = "$ mo purge --yes\n"
        let runner = self.runner

        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: ["purge", "--yes"]) { [weak store] chunk in
                    Task { @MainActor in
                        store?.liveLog += chunk
                    }
                }
                guard !Task.isCancelled else { return }
                let parsed = PurgeDryRunTextParser.parse(res.combinedOutput)
                let freed = ByteSizeParser.formatDecimal(parsed.totalMeasuredBytes)
                store.executionCompleteMessage = "项目构建产物清理完成（预计释放 \(freed)）"
                store.isExecuting = false
                onComplete()
            } catch is CancellationError {
                store.isExecuting = false
            } catch MoleRunnerError.cancelled {
                store.isExecuting = false
            } catch {
                store.errorMessage = error.localizedDescription
                store.isExecuting = false
            }
        }
    }
}

// MARK: - Installer Store (Preview-only + Terminal Handoff)

@MainActor
@Observable
final class InstallerStore {
    private let runner: MoleRunning
    private var activeTask: Task<Void, Never>?

    var report: InstallerPreviewReport?
    var liveLog: String = ""
    var isScanning = false
    var errorMessage: String?

    init(runner: MoleRunning) {
        self.runner = runner
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isScanning = false
    }

    func startDryRunScan() {
        cancel()
        isScanning = true
        errorMessage = nil
        liveLog = "$ mo installer --dry-run\n"
        let runner = self.runner

        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: ["installer", "--dry-run"]) { [weak store] chunk in
                    Task { @MainActor in
                        store?.liveLog += chunk
                    }
                }
                guard !Task.isCancelled else { return }
                store.report = InstallerDryRunTextParser.parse(res.combinedOutput)
                store.isScanning = false
            } catch is CancellationError {
                store.isScanning = false
            } catch MoleRunnerError.cancelled {
                store.isScanning = false
            } catch {
                store.errorMessage = error.localizedDescription
                store.isScanning = false
            }
        }
    }
}

// MARK: - Optimize Store

@MainActor
@Observable
final class OptimizeStore {
    private let runner: MoleRunning
    private var activeTask: Task<Void, Never>?

    var report: OptimizePreviewReport?
    var liveLog: String = ""
    var isScanning = false
    var isExecuting = false
    var executionCompleteMessage: String?
    var errorMessage: String?

    init(runner: MoleRunning) {
        self.runner = runner
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isScanning = false
        isExecuting = false
    }

    func startDryRunScan() {
        cancel()
        isScanning = true
        errorMessage = nil
        executionCompleteMessage = nil
        liveLog = "$ mo optimize --dry-run\n"
        let runner = self.runner

        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: ["optimize", "--dry-run"]) { [weak store] chunk in
                    Task { @MainActor in
                        store?.liveLog += chunk
                    }
                }
                guard !Task.isCancelled else { return }
                store.report = OptimizeDryRunTextParser.parse(res.combinedOutput)
                store.isScanning = false
            } catch is CancellationError {
                store.isScanning = false
            } catch MoleRunnerError.cancelled {
                store.isScanning = false
            } catch {
                store.errorMessage = error.localizedDescription
                store.isScanning = false
            }
        }
    }

    func buildConfirmationRequest() -> DestructiveConfirmationRequest? {
        guard let report else { return nil }
        let applyTasks = report.tasks.filter { $0.state == .willApply }
        let count = max(report.wouldApplyCount, applyTasks.count)
        return DestructiveConfirmationRequest(
            title: "确认执行系统优化？",
            subtitle: "刷新 Finder 缩略图、图标缓存及用户级系统服务（自动跳过需要 sudo 的项目）",
            commandDisplay: "mo optimize",
            arguments: ["optimize"],
            estimatedBytes: nil,
            estimatedDisplay: "\(count) 项可优化任务",
            categories: applyTasks.map {
                "\(MoleMessageLocalizer.localizeOptimizeSection($0.section))：\(MoleMessageLocalizer.localizeOptimizeDetail($0.detail))"
            },
            deletionBehavior: .systemMaintenance,
            confirmButtonLabel: "确认执行优化",
            warningNote: "无需管理员权限，不会删除个人文档；需要 sudo 的底层项目将被自动跳过。"
        )
    }

    /// MUST only be invoked from ConfirmationSheetView's confirmed action.
    func executeConfirmedOptimize(onComplete: @escaping @MainActor () -> Void) {
        guard report != nil else { return }
        cancel()
        isExecuting = true
        errorMessage = nil
        liveLog = "$ mo optimize\n"
        let runner = self.runner

        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: ["optimize"]) { [weak store] chunk in
                    Task { @MainActor in
                        store?.liveLog += chunk
                    }
                }
                guard !Task.isCancelled else { return }
                store.report = OptimizeDryRunTextParser.parse(res.combinedOutput)
                store.executionCompleteMessage = "系统优化已完成"
                store.isExecuting = false
                onComplete()
            } catch is CancellationError {
                store.isExecuting = false
            } catch MoleRunnerError.cancelled {
                store.isExecuting = false
            } catch {
                store.errorMessage = error.localizedDescription
                store.isExecuting = false
            }
        }
    }
}

// MARK: - History Store

@MainActor
@Observable
final class HistoryStore {
    private let runner: MoleRunning
    private var activeTask: Task<Void, Never>?

    var snapshot: HistorySnapshot?
    var isLoading = false
    var errorMessage: String?

    init(runner: MoleRunning) {
        self.runner = runner
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isLoading = false
    }

    func load(limit: Int = 50) {
        activeTask?.cancel()
        isLoading = true
        errorMessage = nil
        let runner = self.runner

        activeTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: ["history", "--json", "--limit", "\(limit)"])
                guard !Task.isCancelled else { return }
                self?.snapshot = try HistoryJSONParser.parse(res.stdout)
                self?.isLoading = false
            } catch is CancellationError {
                self?.isLoading = false
            } catch {
                self?.errorMessage = error.localizedDescription
                self?.isLoading = false
            }
        }
    }
}
