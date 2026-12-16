import Foundation

// MARK: - Clean Preview Coordinator State Snapshot

public struct CleanPreviewCoordinatorState: Sendable, Equatable {
    public var snapshot: CleanSnapshot?
    public var selectionModel: CleanSelectionModel?
    public var report: CleanPreviewReport?
    public var isShowingStaleCache: Bool = false
    public var staleCacheScannedAt: Date?
    public var isScanningFastPreview: Bool = false
    public var completedSectionCount: Int = 0
    public var totalExpectedSectionCount: Int = FastCleanSectionKind.canonicalOrder.count
    public var completedSectionTitles: [String] = []
    public var lastFastMetrics: FastCleanScanMetrics?
    public var verificationState: CleanMoleVerificationState = .idle
    public var lastScanDate: Date?
    public var errorMessage: String?
    public var liveLog: String = ""

    public init() {}
}

// MARK: - Clean Preview Coordinator (Streaming Fast Scan + Cache + Authoritative Mole Gate)

/// Orchestrates the complete Clean preview lifecycle inside `MoleCore` so both `CleanStore` and
/// unit tests execute the exact same state machine:
/// 1. Warm launch: immediately displays validated cached snapshot marked stale & non-executable.
/// 2. Fast preview: streams `FastCleanScanning` sections live as each finishes (fast core first).
/// 3. Persistence: saves the completed fast snapshot to `CleanPreviewCacheStore`.
/// 4. Safety gate: runs bundled `mo clean --dry-run` in the background (low priority, cancellable,
///    incremental off-MainActor text parsing) and reconciles via `CleanMoleVerificationGate`.
@MainActor
public final class CleanPreviewCoordinator {
    public typealias ScannerFactory = @Sendable () -> any FastCleanScanning
    public typealias CleanListLoader = @Sendable (Date, CleanPreviewReport?) -> CleanSnapshot?

    public private(set) var state = CleanPreviewCoordinatorState()

    private let scannerFactory: ScannerFactory
    private let runner: any MoleRunning
    private let cacheStore: CleanPreviewCacheStore
    private let cleanListLoader: CleanListLoader
    private let runtimeVersionProvider: @Sendable () -> String
    private let homeDirectory: String
    private let whitelistURL: URL
    private let timingLogger: CleanScanTimingLogger
    private let totalExpectedSections: Int

    private var fastScanTask: Task<Void, Never>?
    private var moleVerifyTask: Task<Void, Never>?
    private var lastCompletedFastSnapshot: CleanSnapshot?
    private var scanGeneration: UInt64 = 0

    public var onStateChanged: ((CleanPreviewCoordinatorState) -> Void)?

    public init(
        scannerFactory: @escaping ScannerFactory,
        runner: any MoleRunning,
        cacheStore: CleanPreviewCacheStore = CleanPreviewCacheStore(),
        cleanListLoader: CleanListLoader? = nil,
        runtimeVersionProvider: @escaping @Sendable () -> String = { "1.75.0" },
        homeDirectory: String = NSHomeDirectory(),
        whitelistURL: URL? = nil,
        timingLogger: CleanScanTimingLogger = .shared,
        totalExpectedSections: Int = FastCleanSectionKind.canonicalOrder.count
    ) {
        self.scannerFactory = scannerFactory
        self.runner = runner
        self.cacheStore = cacheStore
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        self.homeDirectory = normHome
        let effectiveWL = whitelistURL ?? CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: normHome)
        self.whitelistURL = effectiveWL
        self.cleanListLoader = cleanListLoader ?? { startedAt, report in
            CleanSnapshotLoader.loadSnapshotIfFresh(
                after: startedAt,
                whitelistURL: effectiveWL,
                homeDirectory: normHome,
                report: report,
                appNameResolver: CachedAppBundleNameResolver.shared.snapshotForScan()
            )
        }
        self.runtimeVersionProvider = runtimeVersionProvider
        self.timingLogger = timingLogger
        self.totalExpectedSections = max(1, totalExpectedSections)
        self.state.totalExpectedSectionCount = self.totalExpectedSections
    }

    public func cancel() {
        scanGeneration &+= 1
        fastScanTask?.cancel()
        fastScanTask = nil
        moleVerifyTask?.cancel()
        moleVerifyTask = nil
        if state.isScanningFastPreview {
            state.isScanningFastPreview = false
            if state.isShowingStaleCache, let staleAt = state.staleCacheScannedAt {
                state.verificationState = .staleCache(scannedAt: staleAt)
            } else if case .scanningFastPreview = state.verificationState {
                state.verificationState = .idle
            }
            notifyChanged()
        } else if state.verificationState.isVerifying {
            if let snap = state.snapshot {
                let locked = CleanMoleVerificationGate.markAllUnverified(
                    snap,
                    reason: "后台 Mole 安全核验已取消，请重新扫描或重试核验"
                )
                state.snapshot = locked
                state.selectionModel?.applyUpdatedSnapshot(locked)
            }
            state.verificationState = .verificationFailed(reason: "已取消后台 Mole 安全核验")
            notifyChanged()
        }
    }

    /// Loads the persisted snapshot immediately if valid (runtime version + whitelist hash match).
    /// Always marks the loaded snapshot as stale and non-executable.
    @discardableResult
    public func loadCachedSnapshotIfAvailable() -> Bool {
        let expectedVersion = runtimeVersionProvider()
        let wlHash = CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL)
        let result = cacheStore.loadIfValid(
            expectedRuntimeVersion: expectedVersion,
            expectedWhitelistHash: wlHash,
            expectedHomeDirectory: homeDirectory
        )
        switch result {
        case .hit(let entry):
            let staleMarked = CleanMoleVerificationGate.markPendingVerification(entry.snapshot)
            state.snapshot = staleMarked
            state.selectionModel = CleanSelectionModel(snapshot: staleMarked)
            state.report = staleMarked.toPreviewReport()
            state.isShowingStaleCache = true
            state.staleCacheScannedAt = entry.scannedAt
            state.lastScanDate = entry.scannedAt
            state.verificationState = .staleCache(scannedAt: entry.scannedAt)
            timingLogger.record(
                event: "stale_cache_visible",
                metadata: [
                    "items": "\(staleMarked.totalPrimaryItemCount)",
                    "bytes": "\(staleMarked.totalMeasuredBytes)",
                ]
            )
            notifyChanged()
            return true
        case .miss:
            return false
        case .invalidated(let reason):
            timingLogger.record(event: "cache_invalidated", metadata: ["reason": reason])
            return false
        }
    }

    /// Starts a streaming fast preview scan, optionally displaying valid stale cache immediately,
    /// then triggers authoritative background Mole verification upon completion.
    public func startPreviewScan(
        useDebugFlag: Bool = false,
        loadCacheFirst: Bool = true,
        runBackgroundMoleVerification: Bool = true
    ) {
        fastScanTask?.cancel()
        fastScanTask = nil
        moleVerifyTask?.cancel()
        moleVerifyTask = nil
        scanGeneration &+= 1
        let generation = scanGeneration

        timingLogger.markScanStarted()

        var cacheHit = false
        if loadCacheFirst && state.snapshot == nil {
            cacheHit = loadCachedSnapshotIfAvailable()
        } else if state.isShowingStaleCache {
            cacheHit = true
        }

        timingLogger.record(
            event: "clean_scan_start",
            metadata: ["cache_hit": cacheHit ? "true" : "false"]
        )

        state.isScanningFastPreview = true
        state.errorMessage = nil
        state.completedSectionCount = 0
        state.totalExpectedSectionCount = totalExpectedSections
        state.completedSectionTitles = []
        state.lastFastMetrics = nil
        state.liveLog = "# 原生并行快速预览扫描（FastCleanScanner）\n"
        if !state.isShowingStaleCache {
            state.verificationState = .scanningFastPreview
        }
        notifyChanged()

        let scanner = scannerFactory()
        let cacheStore = self.cacheStore
        let runtimeVersionProvider = self.runtimeVersionProvider
        let whitelistURL = self.whitelistURL
        let homeDir = self.homeDirectory
        let timingLogger = self.timingLogger

        fastScanTask = Task { [weak self] in
            var didReceiveFirstVisibleCategory = false
            do {
                for try await event in scanner.scanStream() {
                    try Task.checkCancellation()
                    guard let self, self.scanGeneration == generation else { return }

                    switch event {
                    case .sectionCompleted(let timing, let partialSnapshot):
                        self.state.completedSectionCount += 1
                        let localized = CleanListParser.localizeSectionTitle(timing.section.title)
                        self.state.completedSectionTitles.append(localized)
                        let secMs = String(format: "%.0f", timing.totalDuration * 1000.0)
                        self.state.liveLog += "✓ \(localized)（\(timing.candidateCount) 项 · \(secMs) ms）\n"

                        timingLogger.record(
                            event: "section_completed",
                            metadata: [
                                "section": timing.section.title,
                                "candidates": "\(timing.candidateCount)",
                                "duration_ms": secMs,
                            ]
                        )

                        // Once the first non-empty section arrives, transition cleanly from stale cache
                        // (or empty state) into live streaming results.
                        if !partialSnapshot.isEmpty {
                            let pendingPartial = CleanMoleVerificationGate.markPendingVerification(partialSnapshot)
                            let wasStale = self.state.isShowingStaleCache
                            self.state.isShowingStaleCache = false
                            self.state.staleCacheScannedAt = nil
                            self.state.verificationState = .scanningFastPreview
                            self.state.snapshot = pendingPartial
                            if wasStale || self.state.selectionModel == nil {
                                self.state.selectionModel = CleanSelectionModel(snapshot: pendingPartial)
                            } else {
                                self.state.selectionModel?.applyUpdatedSnapshot(pendingPartial)
                            }
                            self.state.report = pendingPartial.toPreviewReport()

                            if !didReceiveFirstVisibleCategory {
                                didReceiveFirstVisibleCategory = true
                                timingLogger.record(
                                    event: "first_category_visible",
                                    metadata: [
                                        "section": timing.section.title,
                                        "items": "\(pendingPartial.totalPrimaryItemCount)",
                                        "bytes": "\(pendingPartial.totalMeasuredBytes)",
                                    ]
                                )
                            }
                        }
                        self.notifyChanged()

                    case .completed(let result):
                        let pendingFinal = CleanMoleVerificationGate.markPendingVerification(result.snapshot)
                        let wasStale = self.state.isShowingStaleCache
                        self.lastCompletedFastSnapshot = result.snapshot
                        self.state.isShowingStaleCache = false
                        self.state.staleCacheScannedAt = nil
                        self.state.isScanningFastPreview = false
                        self.state.lastFastMetrics = result.metrics
                        self.state.lastScanDate = result.snapshot.scannedAt
                        self.state.snapshot = pendingFinal
                        if wasStale || self.state.selectionModel == nil {
                            self.state.selectionModel = CleanSelectionModel(snapshot: pendingFinal)
                        } else {
                            self.state.selectionModel?.applyUpdatedSnapshot(pendingFinal)
                        }
                        let wlSummary = "Whitelist: \(result.metrics.activeWhitelistCount) patterns active"
                        self.state.report = pendingFinal.toPreviewReport(whitelistSummary: wlSummary)

                        let totalStr = String(format: "%.2f", result.metrics.totalDuration)
                        self.state.liveLog += "★ 快速预览完成：\(pendingFinal.totalPrimaryItemCount) 项 · \(ByteSizeParser.formatDecimal(pendingFinal.totalMeasuredBytes)) · 耗时 \(totalStr) s\n"

                        if !didReceiveFirstVisibleCategory {
                            didReceiveFirstVisibleCategory = true
                            timingLogger.record(
                                event: "first_category_visible",
                                metadata: [
                                    "section": "completed",
                                    "items": "\(pendingFinal.totalPrimaryItemCount)",
                                    "bytes": "\(pendingFinal.totalMeasuredBytes)",
                                ]
                            )
                        }

                        timingLogger.record(
                            event: "fast_preview_complete",
                            metadata: [
                                "items": "\(pendingFinal.totalPrimaryItemCount)",
                                "bytes": "\(pendingFinal.totalMeasuredBytes)",
                                "fast_total_ms": String(format: "%.1f", result.metrics.totalDuration * 1000.0),
                                "rules_from_runtime": result.metrics.rulesLoadedFromRuntime ? "true" : "false",
                            ]
                        )

                        // Persist fresh snapshot asynchronously so next launch shows warm cache immediately.
                        let snapshotToCache = result.snapshot
                        Task.detached(priority: .utility) {
                            let ver = runtimeVersionProvider()
                            if let wlHash = CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL) {
                                try? cacheStore.save(
                                    snapshot: snapshotToCache,
                                    moleRuntimeVersion: ver,
                                    whitelistHash: wlHash,
                                    homeDirectory: homeDir
                                )
                            }
                        }

                        if runBackgroundMoleVerification {
                            self.startBackgroundMoleVerification(
                                fastSnapshot: result.snapshot,
                                useDebugFlag: useDebugFlag,
                                generation: generation
                            )
                        } else {
                            self.notifyChanged()
                        }
                    }
                }
            } catch is CancellationError {
                guard let self, self.scanGeneration == generation else { return }
                self.state.isScanningFastPreview = false
                self.notifyChanged()
            } catch {
                guard let self, self.scanGeneration == generation else { return }
                self.state.isScanningFastPreview = false
                self.state.errorMessage = error.localizedDescription
                self.state.liveLog += "✗ 快速扫描失败：\(error.localizedDescription)\n"
                if !self.state.isShowingStaleCache {
                    self.state.verificationState = .verificationFailed(reason: error.localizedDescription)
                }
                self.notifyChanged()
            }
        }
    }

    /// Retries background Mole verification against the last completed fast snapshot without re-running the fast scan.
    public func retryMoleVerification(useDebugFlag: Bool = false) {
        guard !state.isScanningFastPreview,
              !state.isShowingStaleCache,
              let fastSnapshot = lastCompletedFastSnapshot
        else { return }
        moleVerifyTask?.cancel()
        moleVerifyTask = nil
        scanGeneration &+= 1
        let generation = scanGeneration
        let pending = CleanMoleVerificationGate.markPendingVerification(fastSnapshot)
        state.snapshot = pending
        state.selectionModel?.applyUpdatedSnapshot(pending)
        startBackgroundMoleVerification(
            fastSnapshot: fastSnapshot,
            useDebugFlag: useDebugFlag,
            generation: generation
        )
    }

    private func startBackgroundMoleVerification(
        fastSnapshot: CleanSnapshot,
        useDebugFlag: Bool,
        generation: UInt64
    ) {
        moleVerifyTask?.cancel()
        let verifyStartedAt = Date()
        let verifyStartNs = DispatchTime.now().uptimeNanoseconds
        state.verificationState = .verifyingWithMole(startedAt: verifyStartedAt)
        state.liveLog += "\n$ mo clean --dry-run\(useDebugFlag ? " --debug" : "")  # 后台权威安全核验\n"
        timingLogger.record(event: "mole_verify_start")
        notifyChanged()

        let args = useDebugFlag ? ["clean", "--dry-run", "--debug"] : ["clean", "--dry-run"]
        let runner = self.runner
        let cleanListLoader = self.cleanListLoader
        let homeDir = self.homeDirectory
        let timingLogger = self.timingLogger

        moleVerifyTask = Task.detached(priority: .utility) { [weak self] in
            let parser = IncrementalCleanTextStreamProcessor()
            let (chunkStream, chunkContinuation) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
            let parseTask = Task.detached(priority: .utility) {
                for await chunk in chunkStream {
                    await parser.append(chunk)
                }
                await parser.finish()
            }
            defer {
                chunkContinuation.finish()
                parseTask.cancel()
            }

            do {
                let res = try await runner.run(arguments: args) { chunk in
                    chunkContinuation.yield(chunk)
                }
                chunkContinuation.finish()
                await parseTask.value
                try Task.checkCancellation()

                // If the runner returned output without streaming chunks (e.g. a mock runner),
                // feed combinedOutput once incrementally off MainActor.
                var finalReport = await parser.previewReport()
                let streamedLog = await parser.cleanedLog()
                if streamedLog.isEmpty && !res.combinedOutput.isEmpty {
                    await parser.append(res.combinedOutput)
                    await parser.finish()
                    finalReport = await parser.previewReport()
                }

                let moleSnapshot = cleanListLoader(verifyStartedAt, finalReport)
                try Task.checkCancellation()

                let elapsedSec = Double(DispatchTime.now().uptimeNanoseconds - verifyStartNs) / 1_000_000_000.0

                // If Mole exited non-zero and produced no snapshot, fail closed.
                if res.exitCode != 0 && moleSnapshot == nil {
                    let reason = "后台 Mole 安全核验退出异常（code \(res.exitCode)），按安全策略暂禁止清理"
                    await MainActor.run { [weak self] in
                        guard let self, self.scanGeneration == generation else { return }
                        self.applyVerificationFailure(fastSnapshot: fastSnapshot, reason: reason, duration: elapsedSec)
                    }
                    return
                }

                // If fastSnapshot had items and Mole produced no clean-list.txt at all, distinguish
                // genuine empty Mole output ("Nothing to clean" / 0 bytes) vs missing/unreadable list.
                let (reconciled, summary) = CleanMoleVerificationGate.reconcile(
                    fastSnapshot: fastSnapshot,
                    moleSnapshot: moleSnapshot,
                    moleOutput: res.combinedOutput,
                    homeDirectory: homeDir,
                    duration: elapsedSec,
                    verifiedAt: Date()
                )

                await MainActor.run { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.state.snapshot = reconciled
                    self.state.selectionModel?.applyUpdatedSnapshot(reconciled)
                    self.state.report = reconciled.toPreviewReport(
                        notes: finalReport.notes,
                        whitelistSummary: finalReport.whitelistSummary
                    )
                    self.state.verificationState = .verified(summary)

                    let durText = String(format: "%.1f", summary.duration)
                    if summary.lockedItemCount > 0 {
                        self.state.liveLog += "✓ Mole 权威核验完成（\(durText) s）：已确认 \(summary.verifiedItemCount) 项；\(summary.lockedItemCount) 项未被本次 Mole 列出，已锁定保护\n"
                    } else {
                        self.state.liveLog += "✓ Mole 权威核验完成（\(durText) s）：全部 \(summary.verifiedItemCount) 项已确认可清理\n"
                    }

                    timingLogger.record(
                        event: "mole_verify_complete",
                        metadata: [
                            "duration_ms": String(format: "%.1f", summary.duration * 1000.0),
                            "verified_count": "\(summary.verifiedItemCount)",
                            "locked_count": "\(summary.lockedItemCount)",
                            "mole_only_count": "\(summary.moleOnlyItemCount)",
                            "skipped_slow_roots": summary.moleSkippedSlowRoots ? "true" : "false",
                        ]
                    )
                    self.notifyChanged()
                }
            } catch is CancellationError {
                // Handled by cancel()
            } catch MoleRunnerError.cancelled {
                // Handled by cancel()
            } catch {
                let elapsedSec = Double(DispatchTime.now().uptimeNanoseconds - verifyStartNs) / 1_000_000_000.0
                let reason = "后台 Mole 安全核验失败：\(error.localizedDescription)"
                await MainActor.run { [weak self] in
                    guard let self, self.scanGeneration == generation else { return }
                    self.applyVerificationFailure(fastSnapshot: fastSnapshot, reason: reason, duration: elapsedSec)
                }
            }
        }
    }

    private func applyVerificationFailure(
        fastSnapshot: CleanSnapshot,
        reason: String,
        duration: TimeInterval
    ) {
        let locked = CleanMoleVerificationGate.markAllUnverified(
            fastSnapshot,
            reason: CleanMoleVerificationGate.verificationFailedNote
        )
        state.snapshot = locked
        state.selectionModel?.applyUpdatedSnapshot(locked)
        state.report = locked.toPreviewReport()
        state.verificationState = .verificationFailed(reason: reason)
        state.liveLog += "✗ \(reason)\n"
        timingLogger.record(
            event: "mole_verify_failed",
            metadata: [
                "duration_ms": String(format: "%.1f", duration * 1000.0),
                "reason": reason,
            ]
        )
        notifyChanged()
    }

    private func notifyChanged() {
        onStateChanged?(state)
    }
}
