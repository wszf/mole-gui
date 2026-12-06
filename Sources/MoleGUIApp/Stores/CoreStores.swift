import AppKit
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
    var activeExecutionHandle: CleanExecutionHandle?
    var progressConsumerTask: Task<Void, Never>?
    var executionHeartbeatTask: Task<Void, Never>?

    var report: CleanPreviewReport?
    var executionResult: CleanExecutionResult?
    var liveLog: String = ""
    var isScanning = false
    var isExecuting = false
    var isExecutingFullMoleClean = false
    var isCancellingExecution = false
    var executionMode: CleanExecutionMode = .moveToTrash
    var completionTransition: OperationCompletionSummary?
    var errorMessage: String?
    var lastScanDate: Date?
    var useDebugFlag = false
    var debugItemDelayMilliseconds: Int = 0
    var debugForceReduceMotion: Bool = false

    var showsOperationProgressStage: Bool {
        (isExecuting && executionProgress != nil) || completionTransition != nil
    }

    var canStartClean: Bool {
        guard let report else { return false }
        return executionResult == nil && !isScanning && !isExecuting && completionTransition == nil && report.totalCategoryCount > 0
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
        isCancellingExecution = false
        activeExecutionHandle?.cancel()
        activeExecutionHandle = nil
        activeTask?.cancel()
        activeTask = nil
        progressConsumerTask?.cancel()
        progressConsumerTask = nil
        executionHeartbeatTask?.cancel()
        executionHeartbeatTask = nil
        backgroundRescanTask?.cancel()
        backgroundRescanTask = nil
        isScanning = false
        isExecuting = false
        isExecutingFullMoleClean = false
        isBackgroundRescanning = false
        executionProgress = nil
        completionTransition = nil
    }

    /// Cooperative cancellation during an active cleanup:
    /// - Selective clean: lets the single in-flight `trashItem`/`removeItem` finish, then transitions to a partial result card.
    /// - Full `mo clean`: terminates the `mo` process group cleanly and builds a partial cancelled result card.
    func requestCancelExecution() {
        guard isExecuting else {
            cancel()
            return
        }
        guard !isCancellingExecution else { return }
        isCancellingExecution = true
        if let handle = activeExecutionHandle {
            handle.cancel()
        } else if isExecutingFullMoleClean {
            activeTask?.cancel()
        } else {
            cancel()
        }
    }

    var shouldSkipCompletionMotion: Bool {
        debugForceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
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
        let estimatedBytes = report?.measuredTotalBytes ?? 0
        let estimatedCategories = report?.totalCategoryCount ?? 0

        cancel()
        isExecuting = true
        isExecutingFullMoleClean = true
        isCancellingExecution = false
        executionMode = .permanentDelete
        errorMessage = nil
        executionResult = nil
        selectionResult = nil
        completionTransition = nil
        liveLog = "$ mo clean\n"

        let startedAt = Date()
        executionProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
            liveLog,
            estimatedTotalBytes: estimatedBytes,
            estimatedTotalCategories: estimatedCategories,
            elapsed: 0
        )

        let (chunkStream, chunkContinuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let runner = self.runner

        // Single MainActor consumer for streamed chunks (never nests per-chunk Tasks)
        progressConsumerTask = Task { [weak self] in
            var lastUIUpdate = Date.distantPast
            for await chunk in chunkStream {
                guard let store = self else { break }
                store.liveLog += chunk
                let now = Date()
                if now.timeIntervalSince(lastUIUpdate) >= 0.08 {
                    lastUIUpdate = now
                    store.executionProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
                        store.liveLog,
                        estimatedTotalBytes: estimatedBytes,
                        estimatedTotalCategories: estimatedCategories,
                        elapsed: now.timeIntervalSince(startedAt)
                    )
                }
            }
        }

        // 5 Hz elapsed heartbeat while waiting on coarse Mole CLI stdout lines
        executionHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let store = self, store.isExecuting, store.isExecutingFullMoleClean else {
                    break
                }
                let elapsed = Date().timeIntervalSince(startedAt)
                store.executionProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
                    store.liveLog,
                    estimatedTotalBytes: estimatedBytes,
                    estimatedTotalCategories: estimatedCategories,
                    elapsed: elapsed,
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
                let res = try await runner.run(arguments: ["clean"]) { chunk in
                    chunkContinuation.yield(chunk)
                }
                chunkContinuation.finish()
                await store.progressConsumerTask?.value
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil

                let parsed = CleanDryRunTextParser.parseExecutionResult(
                    res.combinedOutput,
                    freeSpaceBefore: freeSpaceBefore,
                    wasCancelled: false
                )
                await store.finishFullMoleCleanWithTransition(
                    result: parsed,
                    startedAt: startedAt,
                    estimatedBytes: estimatedBytes,
                    estimatedCategories: estimatedCategories,
                    onComplete: onComplete
                )
            } catch is CancellationError {
                chunkContinuation.finish()
                await store.progressConsumerTask?.value
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil
                if store.isCancellingExecution {
                    let partial = CleanDryRunTextParser.parseExecutionResult(
                        store.liveLog,
                        freeSpaceBefore: freeSpaceBefore,
                        wasCancelled: true
                    )
                    await store.finishFullMoleCleanWithTransition(
                        result: partial,
                        startedAt: startedAt,
                        estimatedBytes: estimatedBytes,
                        estimatedCategories: estimatedCategories,
                        onComplete: onComplete
                    )
                } else {
                    store.isExecuting = false
                    store.isExecutingFullMoleClean = false
                    store.executionProgress = nil
                }
            } catch MoleRunnerError.cancelled {
                chunkContinuation.finish()
                await store.progressConsumerTask?.value
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil
                if store.isCancellingExecution {
                    let partial = CleanDryRunTextParser.parseExecutionResult(
                        store.liveLog,
                        freeSpaceBefore: freeSpaceBefore,
                        wasCancelled: true
                    )
                    await store.finishFullMoleCleanWithTransition(
                        result: partial,
                        startedAt: startedAt,
                        estimatedBytes: estimatedBytes,
                        estimatedCategories: estimatedCategories,
                        onComplete: onComplete
                    )
                } else {
                    store.isExecuting = false
                    store.isExecutingFullMoleClean = false
                    store.executionProgress = nil
                }
            } catch {
                chunkContinuation.finish()
                store.executionHeartbeatTask?.cancel()
                store.executionHeartbeatTask = nil
                store.errorMessage = error.localizedDescription
                store.isExecuting = false
                store.isExecutingFullMoleClean = false
                store.isCancellingExecution = false
                store.executionProgress = nil
            }
        }
    }

    private func finishFullMoleCleanWithTransition(
        result: CleanExecutionResult,
        startedAt: Date,
        estimatedBytes: Int64,
        estimatedCategories: Int,
        onComplete: @escaping @MainActor () -> Void
    ) async {
        let finalElapsed = Date().timeIntervalSince(startedAt)
        let prevBytes = executionProgress?.processedBytes ?? 0
        executionProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
            result.rawLog,
            estimatedTotalBytes: estimatedBytes,
            estimatedTotalCategories: estimatedCategories,
            elapsed: finalElapsed
        )

        if !shouldSkipCompletionMotion {
            completionTransition = OperationCompletionSummary(
                targetBytes: result.removedBytes,
                startBytes: min(prevBytes, result.removedBytes),
                itemCount: result.itemsRemoved ?? (executionProgress?.completed ?? 0),
                wasCancelled: result.wasCancelled,
                hasFailures: !result.failures.isEmpty,
                style: .permanent,
                title: result.wasCancelled ? "清理已取消" : "清理完成",
                subtitle: result.wasCancelled
                    ? "已安全终止 mo clean · 已释放 \(result.removedText)"
                    : "永久删除 · 已释放 \(result.removedText)"
            )
            try? await Task.sleep(for: .milliseconds(750))
        }

        completionTransition = nil
        executionProgress = nil
        isExecuting = false
        isExecutingFullMoleClean = false
        isCancellingExecution = false
        executionResult = result
        report = nil
        snapshot = nil
        selectionModel = nil
        onComplete()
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

enum AnalyzeDisplayMode: String, CaseIterable, Identifiable {
    case treemap = "矩形树图"
    case list = "列表"
    var id: String { rawValue }
}

@MainActor
@Observable
final class AnalyzeStore {
    let runner: MoleRunning
    let nativeScanner: NativeDiskScanning
    let trashExecutor: AnalyzeTrashExecuting
    let permanentDeleteExecutor: AnalyzePermanentDeleting
    let trashRestorer: AnalyzeTrashRestoring
    let pathValidator: AnalyzePathValidator
    let lastDirectoryStore: AnalyzeLastDirectoryStore

    var activeTask: Task<Void, Never>?
    var activeScanHandle: NativeDiskScanHandle?
    var scanProgressTask: Task<Void, Never>?
    var activeRemovalHandle: AnalyzeRemovalHandle?
    var removalProgressTask: Task<Void, Never>?
    var removalTask: Task<Void, Never>?

    var snapshot: AnalyzeSnapshot?
    var pathStack: [String?] = [nil] // nil = machine overview
    var isScanning = false
    var errorMessage: String?
    var cache: [String: AnalyzeSnapshot] = [:]

    // Stage p14: Native Swift directory scanner + measure modes + incomplete paths
    var measureMode: DiskMeasureMode = .allocated
    var scanProgress: NativeDiskScanProgress?
    var nativeTrees: [String: NativeDiskScanTree] = [:]
    var nativeTreeOrder: [String] = []
    var lastNativeScanDuration: TimeInterval?
    var showingUnreadablePathsSheet = false

    // Stage p15: Navigation polish (zoom/pan, transitions, breadcrumbs, 80-item list paging + filter, last dir)
    var displayMode: AnalyzeDisplayMode = .treemap
    var camera: TreemapCameraState = TreemapCameraState()
    var navigationDirection: AnalyzeNavigationDirection = .none
    var navigationEpoch: Int = 0
    var allCurrentEntries: [AnalyzeEntry] = []
    var listFilterQuery: String = ""
    var listPageIndex: Int = 0
    var didUserCancelScan: Bool = false
    var hasPerformedInitialOpenScan: Bool = false
    var persistsLastDirectory: Bool = true

    // Stage p16: Display-only classification (category coloring toggle + legend filter)
    var colorByCategory: Bool = true
    var selectedCategoryFilter: DiskItemCategory? = nil

    // Stage p12 + p13: Mark for removal + Review + Move to Trash / Permanent Delete state
    var markSession: AnalyzeMarkSession = AnalyzeMarkSession()
    var selectedEntry: AnalyzeEntry?
    var showingReviewSheet = false
    var showingPermanentDeleteSheet = false
    var activeRemovalMode: AnalyzeRemovalMode = .moveToTrash
    var trashEmptiedSinceLastRemoval = false

    var isRemoving = false
    var isCancellingRemoval = false
    var removalProgress: CleanExecutionProgress?
    var completionTransition: OperationCompletionSummary?
    var removalResult: AnalyzeRemovalResult?
    var restoreResult: TrashRestoreResult?
    var isRestoring = false
    var debugItemDelayMilliseconds: Int = 0
    var debugForceReduceMotion: Bool = false

    /// Called after Trash removal or Undo restore completes so sidebar free space & history refresh.
    var onEnvironmentMutated: (() -> Void)?

    init(
        runner: MoleRunning,
        nativeScanner: NativeDiskScanning = LiveNativeDiskScanner(),
        trashExecutor: AnalyzeTrashExecuting = LiveAnalyzeTrashExecutor(),
        permanentDeleteExecutor: AnalyzePermanentDeleting = LiveAnalyzeTrashExecutor(),
        trashRestorer: AnalyzeTrashRestoring = LiveAnalyzeTrashRestorer(),
        pathValidator: AnalyzePathValidator? = nil,
        lastDirectoryStore: AnalyzeLastDirectoryStore = AnalyzeLastDirectoryStore()
    ) {
        self.runner = runner
        self.nativeScanner = nativeScanner
        self.trashExecutor = trashExecutor
        self.permanentDeleteExecutor = permanentDeleteExecutor
        self.trashRestorer = trashRestorer
        self.lastDirectoryStore = lastDirectoryStore
        if let pathValidator {
            self.pathValidator = pathValidator
        } else {
            let wlURL = CleanSnapshotLoader.defaultWhitelistURL()
            let wlPatterns = CleanPathValidator.loadWhitelistPatterns(from: wlURL)
            self.pathValidator = AnalyzePathValidator(whitelistPatterns: wlPatterns)
        }
    }

    var currentPath: String? {
        pathStack.last ?? nil
    }

    var breadcrumbs: [AnalyzeBreadcrumb] {
        AnalyzeBreadcrumbBuilder.buildTrail(for: currentPath, homeDirectory: pathValidator.homeDirectory)
    }

    var canNavigateUp: Bool {
        AnalyzeBreadcrumbBuilder.parentTarget(for: currentPath, homeDirectory: pathValidator.homeDirectory).canAscend
    }

    var currentListPage: AnalyzeListPage {
        let source = allCurrentEntries.isEmpty ? (snapshot?.entries ?? []) : allCurrentEntries
        return AnalyzeListPagination.paginate(
            entries: source,
            filterQuery: listFilterQuery,
            pageIndex: listPageIndex,
            pageSize: AnalyzeListPagination.defaultPageSize,
            categoryFilter: selectedCategoryFilter
        )
    }

    var currentCategoryBreakdowns: [DiskCategoryBreakdown] {
        let source = allCurrentEntries.isEmpty ? (snapshot?.entries ?? []) : allCurrentEntries
        return DiskItemClassifier.summarize(entries: source, measureMode: effectiveMeasureMode)
    }

    func toggleCategoryFilter(_ category: DiskItemCategory) {
        if selectedCategoryFilter == category {
            selectedCategoryFilter = nil
        } else {
            selectedCategoryFilter = category
        }
        listPageIndex = 0
    }

    func setCategoryFilter(_ category: DiskItemCategory?) {
        guard selectedCategoryFilter != category else { return }
        selectedCategoryFilter = category
        listPageIndex = 0
    }

    var effectiveMeasureMode: DiskMeasureMode {
        if snapshot?.overview == true {
            return .allocated
        }
        return measureMode
    }

    var isCurrentExternalVolume: Bool {
        if let p = currentPath {
            return PathSafety.isExternalVolume(p)
        }
        return snapshot?.isExternalVolume ?? false
    }

    var showsOperationProgressStage: Bool {
        (isRemoving && removalProgress != nil) || completionTransition != nil
    }

    var shouldSkipCompletionMotion: Bool {
        debugForceReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    func setListFilterQuery(_ query: String) {
        guard listFilterQuery != query else { return }
        listFilterQuery = query
        listPageIndex = 0
    }

    func setListPageIndex(_ index: Int) {
        let total = currentListPage.totalPages
        listPageIndex = min(max(0, index), max(0, total - 1))
    }

    func goToPreviousListPage() {
        setListPageIndex(listPageIndex - 1)
    }

    func goToNextListPage() {
        setListPageIndex(listPageIndex + 1)
    }

    func setMeasureMode(_ mode: DiskMeasureMode) {
        guard measureMode != mode else { return }
        measureMode = mode
        camera.reset()
        listPageIndex = 0
        guard let path = currentPath else { return }
        let norm = NativeDiskScanTree.normalizePath(path)
        if let projected = projectFromCachedNativeTrees(path: norm, mode: mode) {
            snapshot = projected.snapshot
            allCurrentEntries = projected.allEntries
            cache[norm] = projected.snapshot
            selectedEntry = nil
        }
    }

    /// Restores the last browsed directory from UserDefaults (if still valid) and auto-scans on first open.
    /// Respects user cancellation so cancelled scans do not restart behind the user's back.
    func autoScanOnOpenIfNeeded() {
        guard snapshot == nil, !isScanning, !didUserCancelScan, !hasPerformedInitialOpenScan else {
            return
        }
        hasPerformedInitialOpenScan = true
        let restoredPath = persistsLastDirectory ? lastDirectoryStore.loadValidDirectory() : nil
        pathStack = AnalyzeBreadcrumbBuilder
            .buildTrail(for: restoredPath, homeDirectory: pathValidator.homeDirectory)
            .map(\.path)
        navigationDirection = .none
        scan(path: restoredPath)
    }

    func cancel() {
        cancelScanOnly(userInitiated: false)
        cancelRemovalTasks()
    }

    func cancelScanOnly(userInitiated: Bool = true) {
        if userInitiated {
            didUserCancelScan = true
        }
        activeScanHandle?.cancel()
        activeScanHandle = nil
        scanProgressTask?.cancel()
        scanProgressTask = nil
        activeTask?.cancel()
        activeTask = nil
        isScanning = false
        scanProgress = nil
    }

    func cancelRemovalTasks() {
        isCancellingRemoval = false
        activeRemovalHandle?.cancel()
        activeRemovalHandle = nil
        removalTask?.cancel()
        removalTask = nil
        removalProgressTask?.cancel()
        removalProgressTask = nil
        isRemoving = false
        removalProgress = nil
        completionTransition = nil
    }

    func scan(path: String?, forceRefresh: Bool = false) {
        didUserCancelScan = false
        // Machine overview keeps using `mo analyze --json` for curated macOS categories & cleanable insights.
        guard let rawPath = path else {
            scanOverview(forceRefresh: forceRefresh)
            return
        }
        scanDirectoryNatively(path: rawPath, forceRefresh: forceRefresh)
    }

    private func scanOverview(forceRefresh: Bool) {
        let key = "__overview__"
        if !forceRefresh, let cached = cache[key] {
            snapshot = cached
            allCurrentEntries = cached.entries
            listPageIndex = 0
            camera.reset()
            selectedEntry = nil
            errorMessage = nil
            if persistsLastDirectory {
                lastDirectoryStore.save(nil)
            }
            return
        }
        cancelScanOnly(userInitiated: false)
        isScanning = true
        errorMessage = nil
        let runner = self.runner

        activeTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: ["analyze", "--json"])
                guard !Task.isCancelled else { return }
                let parsed = try AnalyzeJSONParser.parse(res.stdout)
                self?.cache[key] = parsed
                self?.snapshot = parsed
                self?.allCurrentEntries = parsed.entries
                self?.listPageIndex = 0
                self?.camera.reset()
                self?.selectedEntry = nil
                self?.isScanning = false
                if self?.persistsLastDirectory == true {
                    self?.lastDirectoryStore.save(nil)
                }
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

    private func scanDirectoryNatively(path rawPath: String, forceRefresh: Bool) {
        let normPath = NativeDiskScanTree.normalizePath(rawPath)
        if !forceRefresh, let projected = projectFromCachedNativeTrees(path: normPath, mode: measureMode) {
            snapshot = projected.snapshot
            allCurrentEntries = projected.allEntries
            cache[normPath] = projected.snapshot
            listPageIndex = 0
            camera.reset()
            selectedEntry = nil
            errorMessage = nil
            if persistsLastDirectory {
                lastDirectoryStore.save(normPath)
            }
            return
        }

        cancelScanOnly(userInitiated: false)
        isScanning = true
        errorMessage = nil
        scanProgress = NativeDiskScanProgress(
            rootPath: normPath,
            scannedFiles: 0,
            scannedDirectories: 0,
            scannedAllocatedBytes: 0,
            scannedApparentBytes: 0,
            unreadableCount: 0,
            skippedCloudCount: 0,
            currentDirectory: normPath,
            elapsed: 0,
            isHeartbeat: false
        )

        let handle = nativeScanner.startScan(rootPath: normPath, options: NativeDiskScanOptions())
        activeScanHandle = handle

        scanProgressTask = Task { [weak self] in
            var lastUIUpdate = Date.distantPast
            for await progress in handle.progressStream {
                guard let store = self else { break }
                let now = Date()
                if progress.isHeartbeat || now.timeIntervalSince(lastUIUpdate) >= 0.05 {
                    lastUIUpdate = now
                    store.scanProgress = progress
                }
            }
        }

        activeTask = Task { [weak self] in
            do {
                let tree = try await handle.resultTask.value
                guard let store = self else { return }
                await store.scanProgressTask?.value
                store.scanProgressTask = nil
                store.activeScanHandle = nil
                guard !Task.isCancelled else { return }

                store.storeNativeTree(tree)
                let projected = tree.snapshot(at: normPath, mode: store.measureMode)
                let allEntries = tree.allDirectEntries(at: normPath, mode: store.measureMode) ?? projected?.entries ?? []
                if let projected {
                    store.cache[normPath] = projected
                    store.snapshot = projected
                }
                store.allCurrentEntries = allEntries
                store.listPageIndex = 0
                store.camera.reset()
                store.lastNativeScanDuration = tree.scanDuration
                store.selectedEntry = nil
                store.scanProgress = nil
                store.isScanning = false
                if store.persistsLastDirectory {
                    store.lastDirectoryStore.save(normPath)
                }
            } catch is CancellationError {
                guard let store = self else { return }
                store.scanProgressTask?.cancel()
                store.scanProgressTask = nil
                store.activeScanHandle = nil
                store.scanProgress = nil
                store.isScanning = false
            } catch {
                guard let store = self else { return }
                store.scanProgressTask?.cancel()
                store.scanProgressTask = nil
                store.activeScanHandle = nil
                store.scanProgress = nil
                store.errorMessage = error.localizedDescription
                store.isScanning = false
            }
        }
    }

    private func projectFromCachedNativeTrees(
        path normPath: String,
        mode: DiskMeasureMode
    ) -> (snapshot: AnalyzeSnapshot, allEntries: [AnalyzeEntry])? {
        // Prefer exact root match, then most specific enclosing tree
        if let exact = nativeTrees[normPath], let snap = exact.snapshot(at: normPath, mode: mode) {
            lastNativeScanDuration = exact.scanDuration
            let all = exact.allDirectEntries(at: normPath, mode: mode) ?? snap.entries
            return (snap, all)
        }
        let matchingTrees = nativeTrees.values
            .filter { $0.contains(path: normPath) }
            .sorted { $0.rootPath.count > $1.rootPath.count }
        for tree in matchingTrees {
            if let snap = tree.snapshot(at: normPath, mode: mode) {
                lastNativeScanDuration = tree.scanDuration
                let all = tree.allDirectEntries(at: normPath, mode: mode) ?? snap.entries
                return (snap, all)
            }
        }
        return nil
    }

    private func storeNativeTree(_ tree: NativeDiskScanTree) {
        let root = tree.rootPath
        // Drop any cached descendant trees now subsumed by this fresher scan
        let redundantKeys = nativeTrees.keys.filter { key in
            key != root && tree.contains(path: key)
        }
        for key in redundantKeys {
            nativeTrees.removeValue(forKey: key)
            nativeTreeOrder.removeAll { $0 == key }
        }
        nativeTrees[root] = tree
        nativeTreeOrder.removeAll { $0 == root }
        nativeTreeOrder.append(root)
        // Bound cached tree count to avoid holding excessive memory across unrelated roots
        while nativeTreeOrder.count > 4 {
            let oldest = nativeTreeOrder.removeFirst()
            nativeTrees.removeValue(forKey: oldest)
        }
    }

    func navigateToPath(_ targetPath: String?, direction: AnalyzeNavigationDirection? = nil) {
        let normalizedTarget = targetPath.map { NativeDiskScanTree.normalizePath($0) }
        let previous = currentPath
        if previous == normalizedTarget, snapshot != nil {
            return
        }

        let resolvedDirection: AnalyzeNavigationDirection
        if let direction {
            resolvedDirection = direction
        } else if normalizedTarget == nil {
            resolvedDirection = .ascend
        } else if let prev = previous, let next = normalizedTarget {
            if next.hasPrefix(prev == "/" ? "/" : prev + "/") {
                resolvedDirection = .drillDown
            } else if prev.hasPrefix(next == "/" ? "/" : next + "/") {
                resolvedDirection = .ascend
            } else {
                resolvedDirection = .jump
            }
        } else {
            resolvedDirection = .drillDown
        }

        navigationDirection = resolvedDirection
        navigationEpoch += 1
        listFilterQuery = ""
        selectedCategoryFilter = nil
        listPageIndex = 0
        camera.reset()
        selectedEntry = nil
        pathStack = AnalyzeBreadcrumbBuilder
            .buildTrail(for: normalizedTarget, homeDirectory: pathValidator.homeDirectory)
            .map(\.path)
        scan(path: normalizedTarget)
    }

    func drillDown(to entry: AnalyzeEntry) {
        guard entry.isDir, !entry.isAggregate, !entry.path.isEmpty else { return }
        navigateToPath(entry.path, direction: .drillDown)
    }

    func navigateUp() {
        let parent = AnalyzeBreadcrumbBuilder.parentTarget(
            for: currentPath,
            homeDirectory: pathValidator.homeDirectory
        )
        guard parent.canAscend else { return }
        navigateToPath(parent.targetPath, direction: .ascend)
    }

    func navigateToBreadcrumb(index: Int) {
        let crumbs = breadcrumbs
        guard index >= 0, index < crumbs.count else { return }
        navigateToPath(crumbs[index].path, direction: .ascend)
    }

    func jumpToRoot(_ path: String?) {
        navigateToPath(path, direction: .jump)
    }
}
