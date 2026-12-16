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
    let cacheStore: CleanPreviewCacheStore
    private let runtimeDirectoryProvider: @Sendable () -> String?
    private let runtimeVersionProvider: @Sendable () -> String
    private let previewCoordinator: CleanPreviewCoordinator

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

    // Fast scanner streaming, stale cache & authoritative Mole verification state (p23b)
    var isShowingStaleCache = false
    var staleCacheScannedAt: Date?
    var completedSectionCount = 0
    var totalExpectedSectionCount = FastCleanSectionKind.canonicalOrder.count
    var completedSectionTitles: [String] = []
    var lastFastMetrics: FastCleanScanMetrics?
    var verificationState: CleanMoleVerificationState = .idle

    var isVerifyingWithMole: Bool {
        verificationState.isVerifying
    }

    var showsOperationProgressStage: Bool {
        (isExecuting && executionProgress != nil) || completionTransition != nil
    }

    var canStartClean: Bool {
        guard let report else { return false }
        guard !isShowingStaleCache, verificationState.isVerified else { return false }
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
        selectionExecutor: CleanSelectionExecuting = LiveCleanSelectionExecutor(),
        cacheStore: CleanPreviewCacheStore = CleanPreviewCacheStore(),
        runtimeDirectoryProvider: @escaping @Sendable () -> String? = {
            BundledMoleRuntime.defaultSourceDirectory()?.path
        },
        runtimeVersionProvider: @escaping @Sendable () -> String = { "1.75.0" }
    ) {
        self.runner = runner
        self.selectionExecutor = selectionExecutor
        self.cacheStore = cacheStore
        self.runtimeDirectoryProvider = runtimeDirectoryProvider
        self.runtimeVersionProvider = runtimeVersionProvider
        self.previewCoordinator = CleanPreviewCoordinator(
            scannerFactory: {
                let ruleDir = runtimeDirectoryProvider()
                let ruleSource = ruleDir.map { MoleRuleSource(runtimeRootDirectory: $0) }
                    ?? MoleRuleSource.defaultBundled()
                let config = FastCleanScanConfiguration(
                    ruleSource: ruleSource,
                    appNameResolver: CachedAppBundleNameResolver.shared
                )
                return FastCleanScanner(configuration: config)
            },
            runner: runner,
            cacheStore: cacheStore,
            runtimeVersionProvider: runtimeVersionProvider
        )
        self.previewCoordinator.onStateChanged = { [weak self] newState in
            self?.applyCoordinatorState(newState)
        }
    }

    private func applyCoordinatorState(_ newState: CleanPreviewCoordinatorState) {
        let wasStale = isShowingStaleCache
        let previousSnapshot = snapshot

        isScanning = newState.isScanningFastPreview
        isShowingStaleCache = newState.isShowingStaleCache
        staleCacheScannedAt = newState.staleCacheScannedAt
        completedSectionCount = newState.completedSectionCount
        totalExpectedSectionCount = newState.totalExpectedSectionCount
        completedSectionTitles = newState.completedSectionTitles
        lastFastMetrics = newState.lastFastMetrics
        verificationState = newState.verificationState
        lastScanDate = newState.lastScanDate
        errorMessage = newState.errorMessage
        liveLog = newState.liveLog
        report = newState.report

        if let newSnap = newState.snapshot {
            if previousSnapshot == nil || (wasStale && !newState.isShowingStaleCache) {
                snapshot = newSnap
                selectionModel = CleanSelectionModel(snapshot: newSnap)
                expandedSectionIDs = []
                expandedGroupIDs = []
                visibleLimitByGroup = [:]
            } else if previousSnapshot != newSnap {
                snapshot = newSnap
                if selectionModel == nil {
                    selectionModel = CleanSelectionModel(snapshot: newSnap)
                } else {
                    selectionModel?.applyUpdatedSnapshot(newSnap)
                }
            }
        } else if previousSnapshot != nil && !isBackgroundRescanning {
            snapshot = nil
            selectionModel = nil
        }

        if isBackgroundRescanning && !newState.isScanningFastPreview {
            isBackgroundRescanning = false
        }
    }

    @discardableResult
    func loadCachedSnapshotIfAvailable() -> Bool {
        guard snapshot == nil, !isScanning, !isExecuting else { return false }
        return previewCoordinator.loadCachedSnapshotIfAvailable()
    }

    func retryMoleVerification() {
        guard !isScanning, !isExecuting, !isShowingStaleCache else { return }
        previewCoordinator.retryMoleVerification(useDebugFlag: useDebugFlag)
    }

    func cancel() {
        isCancellingExecution = false
        previewCoordinator.cancel()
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

    func startDryRunScan(loadCacheFirst: Bool = true) {
        cancel()
        errorMessage = nil
        executionResult = nil
        selectionResult = nil
        restoreResult = nil
        activeFixtureHomeDirectory = nil
        previewCoordinator.startPreviewScan(
            useDebugFlag: useDebugFlag,
            loadCacheFirst: loadCacheFirst,
            runBackgroundMoleVerification: true
        )
    }

    /// Starts a fast streaming background rescan after deletion or undo, keeping the result card visible.
    func startFastBackgroundRescan() {
        isBackgroundRescanning = true
        previewCoordinator.startPreviewScan(
            useDebugFlag: useDebugFlag,
            loadCacheFirst: false,
            runBackgroundMoleVerification: true
        )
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
        let incrementalParser = IncrementalCleanTextStreamProcessor()
        let runner = self.runner

        // Off-MainActor incremental parser (O(chunk) per arrival, never reparses full log on MainActor)
        progressConsumerTask = Task.detached(priority: .userInitiated) { [weak self] in
            await incrementalParser.append("$ mo clean\n")
            var lastUIUpdate = Date.distantPast
            var pendingLogBuffer = ""

            for await chunk in chunkStream {
                await incrementalParser.append(chunk)
                pendingLogBuffer += chunk
                let now = Date()
                if now.timeIntervalSince(lastUIUpdate) >= 0.08 {
                    lastUIUpdate = now
                    let progress = await incrementalParser.executionProgress(
                        estimatedTotalBytes: estimatedBytes,
                        estimatedTotalCategories: estimatedCategories,
                        elapsed: now.timeIntervalSince(startedAt)
                    )
                    let flushLog = pendingLogBuffer
                    pendingLogBuffer = ""
                    await MainActor.run { [weak self] in
                        guard let store = self else { return }
                        store.liveLog += flushLog
                        store.executionProgress = progress
                    }
                }
            }

            await incrementalParser.finish()
            if !pendingLogBuffer.isEmpty {
                let flushLog = pendingLogBuffer
                let finalProgress = await incrementalParser.executionProgress(
                    estimatedTotalBytes: estimatedBytes,
                    estimatedTotalCategories: estimatedCategories,
                    elapsed: Date().timeIntervalSince(startedAt)
                )
                await MainActor.run { [weak self] in
                    guard let store = self else { return }
                    store.liveLog += flushLog
                    store.executionProgress = finalProgress
                }
            }
        }

        // 5 Hz elapsed heartbeat reading off-MainActor incremental parser (O(1), no reparse)
        executionHeartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled, let store = self, store.isExecuting, store.isExecutingFullMoleClean else {
                    break
                }
                let elapsed = Date().timeIntervalSince(startedAt)
                let progress = await incrementalParser.executionProgress(
                    estimatedTotalBytes: estimatedBytes,
                    estimatedTotalCategories: estimatedCategories,
                    elapsed: elapsed,
                    isHeartbeat: true
                )
                guard !Task.isCancelled else { break }
                store.executionProgress = progress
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
    let indexedScanner: IndexedDiskScanner
    var indexManager: DiskIndexManager
    let trashExecutor: AnalyzeTrashExecuting
    let permanentDeleteExecutor: AnalyzePermanentDeleting
    let trashRestorer: AnalyzeTrashRestoring
    let pathValidator: AnalyzePathValidator
    let lastDirectoryStore: AnalyzeLastDirectoryStore

    var activeTask: Task<Void, Never>?
    var activeScanHandle: NativeDiskScanHandle?
    var activeIndexedScanHandle: IndexedDiskScanHandle?
    var scanProgressTask: Task<Void, Never>?
    var activeRemovalHandle: AnalyzeRemovalHandle?
    var removalProgressTask: Task<Void, Never>?
    var removalTask: Task<Void, Never>?

    var snapshot: AnalyzeSnapshot?
    var pathStack: [String?] = [nil] // nil = machine overview
    var isScanning = false
    var errorMessage: String?
    var cache: [String: AnalyzeSnapshot] = [:]

    // Stage p14 + p17: Persistent SQLite index session (bounded LRU, never retains full tree in RAM)
    var measureMode: DiskMeasureMode = .allocated
    var scanProgress: NativeDiskScanProgress?
    var activeIndexSession: DiskIndexQuerySession?
    var isViewingCachedIndex: Bool = false
    var activeIndexLastScanAt: Date?
    var activeIndexRootPath: String?
    var activeIndexDatabaseURL: URL?
    var activeIndexDatabaseSizeBytes: Int64 = 0
    var activeIndexHasFSEventsCursor: Bool = false
    var lastScanSummary: DiskIndexScanSummary?
    var lastNativeScanDuration: TimeInterval?
    var showingUnreadablePathsSheet = false
    var indexedListPage: AnalyzeListPage?
    var indexedCategoryBreakdowns: [DiskCategoryBreakdown] = []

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
    /// Called whenever on-disk SQLite index files are created, updated, or deleted.
    var onIndexStorageChanged: (() -> Void)?

    init(
        runner: MoleRunning,
        nativeScanner: NativeDiskScanning = LiveNativeDiskScanner(),
        indexedScanner: IndexedDiskScanner = IndexedDiskScanner(),
        indexManager: DiskIndexManager = DiskIndexManager(),
        trashExecutor: AnalyzeTrashExecuting = LiveAnalyzeTrashExecutor(),
        permanentDeleteExecutor: AnalyzePermanentDeleting = LiveAnalyzeTrashExecutor(),
        trashRestorer: AnalyzeTrashRestoring = LiveAnalyzeTrashRestorer(),
        pathValidator: AnalyzePathValidator? = nil,
        lastDirectoryStore: AnalyzeLastDirectoryStore = AnalyzeLastDirectoryStore()
    ) {
        self.runner = runner
        self.nativeScanner = nativeScanner
        self.indexedScanner = indexedScanner
        self.indexManager = indexManager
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
        if let currentPath, activeIndexSession?.contains(path: currentPath) == true, let indexedListPage {
            return indexedListPage
        }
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
        if let currentPath, activeIndexSession?.contains(path: currentPath) == true {
            return indexedCategoryBreakdowns
        }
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
        refreshIndexedListPage()
    }

    func setCategoryFilter(_ category: DiskItemCategory?) {
        guard selectedCategoryFilter != category else { return }
        selectedCategoryFilter = category
        listPageIndex = 0
        refreshIndexedListPage()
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

    var isCurrentWholeVolume: Bool {
        guard let p = currentPath else { return false }
        return WholeVolumeScanPolicy.isWholeVolumeRoot(p)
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
        refreshIndexedListPage()
    }

    func setListPageIndex(_ index: Int) {
        let total = currentListPage.totalPages
        listPageIndex = min(max(0, index), max(0, total - 1))
        refreshIndexedListPage()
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
        if projectFromActiveIndexSession(path: norm, mode: mode) {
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
        activeIndexedScanHandle?.cancel()
        activeIndexedScanHandle = nil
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

    /// Entry point for 「扫描整个磁盘」 from Overview or Quick Roots.
    func scanWholeDisk(forceFullRescan: Bool = false) {
        if currentPath == "/" {
            if forceFullRescan {
                fullRescanCurrentIndex()
            } else {
                scan(path: "/", forceRefresh: false)
            }
        } else {
            navigateToPath("/", direction: .jump)
            if forceFullRescan {
                fullRescanCurrentIndex()
            }
        }
    }

    /// Incremental 「更新」 action from the cached-index banner (FSEvents replay + mtime fallback).
    func incrementalUpdateCurrentIndex() {
        guard let path = currentPath else {
            scan(path: nil, forceRefresh: true)
            return
        }
        let normPath = NativeDiskScanTree.normalizePath(path)
        let targetRoot = activeIndexRootPath ?? normPath
        runIndexedScan(scanRoot: targetRoot, displayPath: normPath, forceFullScan: false)
    }

    /// Forced 「完整重新扫描」 action from the cached-index banner or header.
    func fullRescanCurrentIndex() {
        guard let path = currentPath else {
            scan(path: nil, forceRefresh: true)
            return
        }
        let normPath = NativeDiskScanTree.normalizePath(path)
        let targetRoot = activeIndexRootPath ?? normPath
        runIndexedScan(scanRoot: targetRoot, displayPath: normPath, forceFullScan: true)
    }

    /// Called when the user deletes or clears SQLite indexes in Settings → 索引管理.
    func handleIndexesClearedOrDeleted(deletedURL: URL? = nil) {
        if let deletedURL {
            if activeIndexDatabaseURL?.path == deletedURL.path {
                closeActiveIndexSession()
                cache.removeAll()
            }
        } else {
            closeActiveIndexSession()
            cache.removeAll()
        }
    }

    func closeActiveIndexSession() {
        activeIndexSession?.close()
        activeIndexSession = nil
        isViewingCachedIndex = false
        activeIndexLastScanAt = nil
        activeIndexRootPath = nil
        activeIndexDatabaseURL = nil
        activeIndexDatabaseSizeBytes = 0
        activeIndexHasFSEventsCursor = false
        indexedListPage = nil
        indexedCategoryBreakdowns = []
    }

    func scan(path: String?, forceRefresh: Bool = false) {
        didUserCancelScan = false
        // Machine overview keeps using `mo analyze --json` for curated macOS categories & cleanable insights.
        guard let rawPath = path else {
            scanOverview(forceRefresh: forceRefresh)
            return
        }
        scanDirectoryIndexed(path: rawPath, forceRefresh: forceRefresh)
    }

    private func scanOverview(forceRefresh: Bool) {
        let key = "__overview__"
        isViewingCachedIndex = false
        activeIndexLastScanAt = nil
        activeIndexRootPath = nil
        indexedListPage = nil
        indexedCategoryBreakdowns = []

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

    private func scanDirectoryIndexed(path rawPath: String, forceRefresh: Bool) {
        let normPath = NativeDiskScanTree.normalizePath(rawPath)

        // 1. Try already-opened bounded LRU session first (instant navigation inside indexed tree)
        if !forceRefresh,
           let session = activeIndexSession,
           session.contains(path: normPath),
           projectFromActiveIndexSession(path: normPath, mode: measureMode) {
            listPageIndex = 0
            camera.reset()
            selectedEntry = nil
            errorMessage = nil
            if persistsLastDirectory {
                lastDirectoryStore.save(normPath)
            }
            return
        }

        // 2. Try loading an existing persisted SQLite index from disk (never ship stale numbers silently —
        //    sets `isViewingCachedIndex = true` so the 「使用 <time> 的缓存索引」 banner is always shown!)
        if !forceRefresh, let matched = indexManager.bestMatchingIndex(forPath: normPath) {
            if openAndProjectIndex(
                databaseURL: matched.databaseURL,
                displayPath: normPath,
                markAsCached: true,
                sizeBytes: matched.sizeBytes
            ) {
                listPageIndex = 0
                camera.reset()
                selectedEntry = nil
                errorMessage = nil
                if persistsLastDirectory {
                    lastDirectoryStore.save(normPath)
                }
                return
            }
        }

        // 3. No matching persisted index (or explicit refresh): run persistent SQLite indexed scan
        let targetRoot = forceRefresh ? (activeIndexRootPath ?? normPath) : normPath
        runIndexedScan(scanRoot: targetRoot, displayPath: normPath, forceFullScan: forceRefresh)
    }

    private func runIndexedScan(
        scanRoot rawScanRoot: String,
        displayPath rawDisplayPath: String,
        forceFullScan: Bool
    ) {
        let normRoot = NativeDiskScanTree.normalizePath(rawScanRoot)
        let normDisplay = NativeDiskScanTree.normalizePath(rawDisplayPath)
        cancelScanOnly(userInitiated: false)

        let manager = self.indexManager
        let scanner = self.indexedScanner
        let dbURL = manager.databaseURL(forRoot: normRoot)
        let isWholeVolume = WholeVolumeScanPolicy.isWholeVolumeRoot(normRoot)
        let compactionPolicy: DiskIndexCompactionPolicy = isWholeVolume ? .wholeVolume : .standard
        let isIncrementalAttempt = !forceFullScan && FileManager.default.fileExists(atPath: dbURL.path)

        // Close any active read session pointing at this DB before opening writer transactions
        if activeIndexDatabaseURL?.path == dbURL.path {
            activeIndexSession?.close()
            activeIndexSession = nil
        }

        isScanning = true
        errorMessage = nil
        scanProgress = NativeDiskScanProgress(
            rootPath: normRoot,
            scannedFiles: 0,
            scannedDirectories: 1,
            scannedAllocatedBytes: 0,
            scannedApparentBytes: 0,
            unreadableCount: 0,
            skippedCloudCount: 0,
            currentDirectory: normRoot,
            elapsed: 0,
            isHeartbeat: false,
            reusedDirectories: 0,
            isIncremental: isIncrementalAttempt,
            phaseLabel: isIncrementalAttempt
                ? "正在检查 FSEvents 变更记录…"
                : (isWholeVolume ? "正在索引整个启动卷…" : "正在建立持久化磁盘索引…")
        )

        let options = IndexedDiskScanOptions(
            compactionPolicy: compactionPolicy,
            useFSEvents: true,
            forceFullScan: forceFullScan
        )
        let handle = scanner.startScan(rootPath: normRoot, databaseURL: dbURL, options: options)
        activeIndexedScanHandle = handle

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
                let summary = try await handle.resultTask.value
                guard let store = self else { return }
                await store.scanProgressTask?.value
                store.scanProgressTask = nil
                store.activeIndexedScanHandle = nil
                guard !Task.isCancelled else { return }

                // Auto-prune stale/oversized indexes in background (excluding the newly written DB)
                let dbURLToKeep = summary.databaseURL
                Task.detached(priority: .utility) {
                    _ = manager.pruneIfNeeded(excluding: [dbURLToKeep])
                }

                let resolvedDisplay = store.openAndProjectIndex(
                    databaseURL: summary.databaseURL,
                    displayPath: normDisplay,
                    markAsCached: false,
                    sizeBytes: summary.databaseSizeBytes
                )
                    ? normDisplay
                    : normRoot

                if resolvedDisplay != normDisplay {
                    _ = store.openAndProjectIndex(
                        databaseURL: summary.databaseURL,
                        displayPath: normRoot,
                        markAsCached: false,
                        sizeBytes: summary.databaseSizeBytes
                    )
                    store.pathStack = AnalyzeBreadcrumbBuilder
                        .buildTrail(for: normRoot, homeDirectory: store.pathValidator.homeDirectory)
                        .map(\.path)
                }

                store.lastScanSummary = summary
                store.lastNativeScanDuration = summary.metadata.scanDuration
                store.listPageIndex = 0
                store.camera.reset()
                store.selectedEntry = nil
                store.scanProgress = nil
                store.isScanning = false
                if store.persistsLastDirectory {
                    store.lastDirectoryStore.save(resolvedDisplay)
                }
                store.onIndexStorageChanged?()
            } catch is CancellationError {
                guard let store = self else { return }
                store.scanProgressTask?.cancel()
                store.scanProgressTask = nil
                store.activeIndexedScanHandle = nil
                store.scanProgress = nil
                store.isScanning = false
            } catch {
                guard let store = self else { return }
                store.scanProgressTask?.cancel()
                store.scanProgressTask = nil
                store.activeIndexedScanHandle = nil
                store.scanProgress = nil
                store.errorMessage = error.localizedDescription
                store.isScanning = false
            }
        }
    }

    @discardableResult
    func openAndProjectIndex(
        databaseURL: URL,
        displayPath: String,
        markAsCached: Bool,
        sizeBytes: Int64? = nil
    ) -> Bool {
        let normDisplay = NativeDiskScanTree.normalizePath(displayPath)
        guard let session = try? DiskIndexQuerySession(databaseURL: databaseURL, lruCapacity: 16) else {
            return false
        }
        guard let projected = try? session.snapshotAndBreakdowns(at: normDisplay, mode: measureMode) else {
            session.close()
            return false
        }
        let page = try? session.listPage(
            at: normDisplay,
            mode: measureMode,
            filterQuery: listFilterQuery,
            categoryFilter: selectedCategoryFilter,
            pageIndex: listPageIndex,
            pageSize: AnalyzeListPagination.defaultPageSize
        )

        activeIndexSession?.close()
        activeIndexSession = session
        isViewingCachedIndex = markAsCached
        activeIndexLastScanAt = session.metadata.lastScanAt
        activeIndexRootPath = session.metadata.rootPath
        activeIndexDatabaseURL = databaseURL
        activeIndexDatabaseSizeBytes = sizeBytes ?? DiskIndexDatabase.totalDiskBytes(at: databaseURL)
        activeIndexHasFSEventsCursor = (session.metadata.fsEventsUUID != nil && session.metadata.fsEventsLastEventID > 0)
        lastNativeScanDuration = session.metadata.scanDuration

        snapshot = projected.snapshot
        cache[normDisplay] = projected.snapshot
        allCurrentEntries = []
        indexedCategoryBreakdowns = projected.breakdowns
        indexedListPage = page
        return true
    }

    @discardableResult
    private func projectFromActiveIndexSession(path normPath: String, mode: DiskMeasureMode) -> Bool {
        guard let session = activeIndexSession else { return false }
        guard let projected = try? session.snapshotAndBreakdowns(at: normPath, mode: mode) else {
            return false
        }
        snapshot = projected.snapshot
        cache[normPath] = projected.snapshot
        allCurrentEntries = []
        indexedCategoryBreakdowns = projected.breakdowns
        indexedListPage = try? session.listPage(
            at: normPath,
            mode: mode,
            filterQuery: listFilterQuery,
            categoryFilter: selectedCategoryFilter,
            pageIndex: listPageIndex,
            pageSize: AnalyzeListPagination.defaultPageSize
        )
        return true
    }

    func refreshIndexedListPage() {
        guard let currentPath, let session = activeIndexSession, session.contains(path: currentPath) else {
            return
        }
        indexedListPage = try? session.listPage(
            at: currentPath,
            mode: effectiveMeasureMode,
            filterQuery: listFilterQuery,
            categoryFilter: selectedCategoryFilter,
            pageIndex: listPageIndex,
            pageSize: AnalyzeListPagination.defaultPageSize
        )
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
