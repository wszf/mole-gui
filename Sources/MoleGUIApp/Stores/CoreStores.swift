import Foundation
import MoleCore

@MainActor
@Observable
final class StatusStore {
    private let runner: MoleRunning
    private var pollTask: Task<Void, Never>?

    var snapshot: StatusSnapshot?
    var isLoading = false
    var errorMessage: String?
    var lastUpdated: Date?
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []

    init(runner: MoleRunning) {
        self.runner = runner
    }

    func refreshOnce() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let res = try await runner.run(arguments: ["status", "--json"])
            let parsed = try StatusJSONParser.parse(res.stdout)
            snapshot = parsed
            errorMessage = nil
            lastUpdated = Date()
            cpuHistory.append(parsed.cpu.usage)
            if cpuHistory.count > 30 { cpuHistory.removeFirst() }
            memoryHistory.append(parsed.memory.usedPercent)
            if memoryHistory.count > 30 { memoryHistory.removeFirst() }
        } catch is CancellationError {
            // ignore
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func startLivePolling(intervalSeconds: Double = 3.0) {
        stopLivePolling()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshOnce()
                try? await Task.sleep(for: .seconds(intervalSeconds))
            }
        }
    }

    func stopLivePolling() {
        pollTask?.cancel()
        pollTask = nil
    }
}

@MainActor
@Observable
final class CleanStore {
    let runner: MoleRunning
    let selectionExecutor: CleanSelectionExecuting
    var activeTask: Task<Void, Never>?
    var backgroundRescanTask: Task<Void, Never>?

    var report: CleanPreviewReport?
    var executionResult: CleanExecutionResult?
    var liveLog: String = ""
    var isScanning = false
    var isExecuting = false
    var errorMessage: String?
    var lastScanDate: Date?
    var useDebugFlag = false

    var canStartClean: Bool {
        guard let report else { return false }
        return executionResult == nil && !isScanning && !isExecuting && report.totalCategoryCount > 0
    }

    // Per-item selection & snapshot state (p7)
    var snapshot: CleanSnapshot?
    var selectionModel: CleanSelectionModel?
    var selectionResult: CleanSelectionResult?
    var executionProgress: CleanExecutionProgress?
    var restoreResult: TrashRestoreResult?
    var isRestoring = false
    var isBackgroundRescanning = false
    var activeFixtureHomeDirectory: String?

    // Selection UI filter/sort/expansion state
    var searchQuery: String = ""
    var sortOrder: CleanSortOrder = .sizeDescending
    var showSelectedOnly: Bool = false
    var expandedSectionIDs: Set<String> = []
    var expandedGroupIDs: Set<String> = []
    var visibleLimitByGroup: [String: Int] = [:]

    init(
        runner: MoleRunning,
        selectionExecutor: CleanSelectionExecuting = LiveCleanSelectionExecutor()
    ) {
        self.runner = runner
        self.selectionExecutor = selectionExecutor
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        backgroundRescanTask?.cancel()
        backgroundRescanTask = nil
        isScanning = false
        isExecuting = false
        isBackgroundRescanning = false
        executionProgress = nil
    }

    func startDryRunScan() {
        cancel()
        isScanning = true
        errorMessage = nil
        executionResult = nil
        selectionResult = nil
        restoreResult = nil
        activeFixtureHomeDirectory = nil
        liveLog = "$ mo clean --dry-run\(useDebugFlag ? " --debug" : "")\n"

        let scanStartedAt = Date()
        let args = useDebugFlag ? ["clean", "--dry-run", "--debug"] : ["clean", "--dry-run"]
        let runner = self.runner

        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: args) { [weak store] chunk in
                    Task { @MainActor in
                        guard let store else { return }
                        store.liveLog += chunk
                        // Incrementally update parsed preview as sections stream in!
                        let partial = CleanDryRunTextParser.parse(store.liveLog)
                        if !partial.sections.isEmpty {
                            store.report = partial
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                let parsed = CleanDryRunTextParser.parse(res.combinedOutput)
                // Immediately snapshot ~/.config/mole/clean-list.txt off the main thread
                let loadedSnapshot = await Task.detached(priority: .userInitiated) {
                    CleanSnapshotLoader.loadSnapshotIfFresh(
                        after: scanStartedAt,
                        report: parsed
                    )
                }.value
                guard !Task.isCancelled else { return }
                store.report = parsed
                store.applyLoadedSnapshot(loadedSnapshot)
                store.lastScanDate = Date()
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

    /// MUST only be called from ConfirmationSheetView's confirmed action after a dry-run preview.
    func executeConfirmedClean(freeSpaceBefore: Int64?, onComplete: @escaping @MainActor () -> Void) {
        guard report != nil else { return }
        cancel()
        isExecuting = true
        errorMessage = nil
        executionResult = nil
        liveLog = "$ mo clean\n"

        let runner = self.runner
        activeTask = Task { [weak self] in
            guard let store = self else { return }
            do {
                let res = try await runner.run(arguments: ["clean"]) { [weak store] chunk in
                    Task { @MainActor in
                        store?.liveLog += chunk
                    }
                }
                guard !Task.isCancelled else { return }
                let parsed = CleanDryRunTextParser.parseExecutionResult(
                    res.combinedOutput,
                    freeSpaceBefore: freeSpaceBefore
                )
                store.executionResult = parsed
                store.report = nil // Clear stale pre-clean preview so UI enters post-clean result state
                store.snapshot = nil // 全量 mo clean 后逐项快照已失效
                store.selectionModel = nil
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

    func buildConfirmationRequest() -> DestructiveConfirmationRequest? {
        guard let report else { return nil }
        let totalText = ByteSizeParser.formatDecimal(report.measuredTotalBytes, includePlus: report.hasUnmeasuredItems)
        var categories: [String] = []
        for section in report.sections {
            for item in section.items {
                let title = MoleMessageLocalizer.localizeCategoryTitle(item.name)
                if let count = item.itemCount {
                    categories.append("\(title) · \(count) 项 · \(item.sizeText)")
                } else {
                    categories.append("\(title) · \(item.sizeText)")
                }
            }
        }
        return DestructiveConfirmationRequest(
            title: "确认清理？",
            subtitle: "将执行用户级缓存与日志清理（跳过需要 sudo 的系统缓存）",
            commandDisplay: "mo clean",
            arguments: ["clean"],
            estimatedBytes: report.measuredTotalBytes,
            estimatedDisplay: totalText,
            categories: categories,
            deletionBehavior: .permanent,
            confirmButtonLabel: "确认清理 \(totalText)",
            warningNote: "Mole 1.75 不支持按分类勾选过滤，仅受 Mole 白名单保护；确认后将永久删除以上用户级可清理项。"
        )
    }
}

@MainActor
@Observable
final class AnalyzeStore {
    private let runner: MoleRunning
    private var activeTask: Task<Void, Never>?

    var snapshot: AnalyzeSnapshot?
    var pathStack: [String?] = [nil] // nil = machine overview
    var isScanning = false
    var errorMessage: String?
    var cache: [String: AnalyzeSnapshot] = [:]

    init(runner: MoleRunning) {
        self.runner = runner
    }

    var currentPath: String? {
        pathStack.last ?? nil
    }

    var isCurrentExternalVolume: Bool {
        if let p = currentPath {
            return PathSafety.isExternalVolume(p)
        }
        return snapshot?.isExternalVolume ?? false
    }

    func cancel() {
        activeTask?.cancel()
        activeTask = nil
        isScanning = false
    }

    func scan(path: String?, forceRefresh: Bool = false) {
        let key = path ?? "__overview__"
        if !forceRefresh, let cached = cache[key] {
            snapshot = cached
            errorMessage = nil
            return
        }
        cancel()
        isScanning = true
        errorMessage = nil
        let args = path.map { ["analyze", "--json", $0] } ?? ["analyze", "--json"]
        let runner = self.runner

        activeTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: args)
                guard !Task.isCancelled else { return }
                let parsed = try AnalyzeJSONParser.parse(res.stdout)
                self?.cache[key] = parsed
                self?.snapshot = parsed
                self?.isScanning = false
            } catch is CancellationError {
                self?.isScanning = false
            } catch MoleRunnerError.cancelled {
                self?.isScanning = false
            } catch {
                self?.errorMessage = error.localizedDescription
                self?.isScanning = false
            }
        }
    }

    func drillDown(to entry: AnalyzeEntry) {
        guard entry.isDir, !entry.path.isEmpty else { return }
        if pathStack.last != entry.path {
            pathStack.append(entry.path)
        }
        scan(path: entry.path)
    }

    func navigateToBreadcrumb(index: Int) {
        guard index >= 0, index < pathStack.count else { return }
        pathStack = Array(pathStack.prefix(index + 1))
        scan(path: currentPath)
    }

    func jumpToRoot(_ path: String?) {
        pathStack = path == nil ? [nil] : [nil, path]
        scan(path: path)
    }
}
