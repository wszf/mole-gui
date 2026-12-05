import AppKit
import Foundation
import MoleCore

// MARK: - Purge Store

@MainActor
@Observable
final class PurgeStore {
    private let runner: MoleRunning
    private var activeTask: Task<Void, Never>?
    private var progressConsumerTask: Task<Void, Never>?
    private var executionHeartbeatTask: Task<Void, Never>?

    var report: PurgePreviewReport?
    var liveLog: String = ""
    var isScanning = false
    var isExecuting = false
    var isCancellingExecution = false
    var executionProgress: CleanExecutionProgress?
    var completionTransition: OperationCompletionSummary?
    var executionResult: PurgeExecutionResult?
    var errorMessage: String?

    var showsOperationProgressStage: Bool {
        (isExecuting && executionProgress != nil) || completionTransition != nil
    }

    var canStartPurge: Bool {
        guard let report else { return false }
        return executionResult == nil && !isScanning && !isExecuting && completionTransition == nil && !report.items.isEmpty
    }

    init(runner: MoleRunning) {
        self.runner = runner
    }

    func cancel() {
        isCancellingExecution = false
        activeTask?.cancel()
        activeTask = nil
        progressConsumerTask?.cancel()
        progressConsumerTask = nil
        executionHeartbeatTask?.cancel()
        executionHeartbeatTask = nil
        isScanning = false
        isExecuting = false
        executionProgress = nil
        completionTransition = nil
    }

    /// Cooperative cancel during `mo purge --yes`: terminates the process group cleanly and builds a partial result.
    func requestCancelExecution() {
        guard isExecuting else {
            cancel()
            return
        }
        guard !isCancellingExecution else { return }
        isCancellingExecution = true
        activeTask?.cancel()
    }

    func startDryRunScan() {
        cancel()
        isScanning = true
        errorMessage = nil
        executionResult = nil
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
    func executeConfirmedPurge(freeSpaceBefore: Int64? = nil, onComplete: @escaping @MainActor () -> Void) {
        guard report != nil else { return }
        let estimatedCount = report?.items.count ?? 0
        let estimatedBytes = report?.totalMeasuredBytes ?? 0

        cancel()
        isExecuting = true
        isCancellingExecution = false
        errorMessage = nil
        executionResult = nil
        completionTransition = nil
        liveLog = "$ mo purge --yes\n"

        let startedAt = Date()
        executionProgress = PurgeDryRunTextParser.parseLiveExecutionProgress(
            liveLog,
            estimatedTotalCount: estimatedCount,
            estimatedTotalBytes: estimatedBytes,
            elapsed: 0
        )

        let (chunkStream, chunkContinuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let runner = self.runner

        progressConsumerTask = Task { [weak self] in
            var lastUIUpdate = Date.distantPast
            for await chunk in chunkStream {
                guard let store = self else { break }
                store.liveLog += chunk
                let now = Date()
                if now.timeIntervalSince(lastUIUpdate) >= 0.08 {
                    lastUIUpdate = now
                    store.executionProgress = PurgeDryRunTextParser.parseLiveExecutionProgress(
                        store.liveLog,
                        estimatedTotalCount: estimatedCount,
                        estimatedTotalBytes: estimatedBytes,
                        elapsed: now.timeIntervalSince(startedAt)
                    )
                }
            }
        }

        executionHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let store = self, store.isExecuting else { break }
                store.executionProgress = PurgeDryRunTextParser.parseLiveExecutionProgress(
                    store.liveLog,
                    estimatedTotalCount: estimatedCount,
                    estimatedTotalBytes: estimatedBytes,
                    elapsed: Date().timeIntervalSince(startedAt),
                    isHeartbeat: true
                )
            }
        }

        activeTask = Task { [weak self] in
            guard let store = self else {
                chunkContinuation.finish()
                return
            }
            do {
                let res = try await runner.run(arguments: ["purge", "--yes"]) { chunk in
                    chunkContinuation.yield(chunk)
                }
                chunkContinuation.finish()
                await store.progressConsumerTask?.value
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil

                let parsed = PurgeDryRunTextParser.parseExecutionResult(
                    res.combinedOutput,
                    freeSpaceBefore: freeSpaceBefore,
                    wasCancelled: false
                )
                await store.finishPurgeWithTransition(
                    result: parsed,
                    startedAt: startedAt,
                    estimatedCount: estimatedCount,
                    estimatedBytes: estimatedBytes,
                    onComplete: onComplete
                )
            } catch is CancellationError {
                chunkContinuation.finish()
                await store.progressConsumerTask?.value
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil
                if store.isCancellingExecution {
                    let partial = PurgeDryRunTextParser.parseExecutionResult(
                        store.liveLog,
                        freeSpaceBefore: freeSpaceBefore,
                        wasCancelled: true
                    )
                    await store.finishPurgeWithTransition(
                        result: partial,
                        startedAt: startedAt,
                        estimatedCount: estimatedCount,
                        estimatedBytes: estimatedBytes,
                        onComplete: onComplete
                    )
                } else {
                    store.isExecuting = false
                    store.executionProgress = nil
                }
            } catch MoleRunnerError.cancelled {
                chunkContinuation.finish()
                await store.progressConsumerTask?.value
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil
                if store.isCancellingExecution {
                    let partial = PurgeDryRunTextParser.parseExecutionResult(
                        store.liveLog,
                        freeSpaceBefore: freeSpaceBefore,
                        wasCancelled: true
                    )
                    await store.finishPurgeWithTransition(
                        result: partial,
                        startedAt: startedAt,
                        estimatedCount: estimatedCount,
                        estimatedBytes: estimatedBytes,
                        onComplete: onComplete
                    )
                } else {
                    store.isExecuting = false
                    store.executionProgress = nil
                }
            } catch {
                chunkContinuation.finish()
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil
                store.errorMessage = error.localizedDescription
                store.isExecuting = false
                store.isCancellingExecution = false
                store.executionProgress = nil
            }
        }
    }

    private func finishPurgeWithTransition(
        result: PurgeExecutionResult,
        startedAt: Date,
        estimatedCount: Int,
        estimatedBytes: Int64,
        onComplete: @escaping @MainActor () -> Void
    ) async {
        let prevBytes = executionProgress?.processedBytes ?? 0
        executionProgress = PurgeDryRunTextParser.parseLiveExecutionProgress(
            result.rawLog,
            estimatedTotalCount: estimatedCount,
            estimatedTotalBytes: estimatedBytes,
            elapsed: Date().timeIntervalSince(startedAt)
        )

        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            completionTransition = OperationCompletionSummary(
                targetBytes: result.removedBytes,
                startBytes: min(prevBytes, result.removedBytes),
                itemCount: result.removedCount,
                wasCancelled: result.wasCancelled,
                hasFailures: !result.failures.isEmpty,
                style: .permanent,
                title: result.wasCancelled ? "项目清理已取消" : "项目构建产物清理完成",
                subtitle: result.wasCancelled
                    ? "已安全终止 mo purge · 已释放 \(result.removedText)"
                    : "永久删除 · 已释放 \(result.removedText)"
            )
            try? await Task.sleep(for: .milliseconds(750))
        }

        completionTransition = nil
        executionProgress = nil
        isExecuting = false
        isCancellingExecution = false
        executionResult = result
        report = nil
        onComplete()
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
