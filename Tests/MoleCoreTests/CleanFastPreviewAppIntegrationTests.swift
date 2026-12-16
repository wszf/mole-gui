import Foundation
import XCTest
@testable import MoleCore

// MARK: - Test Doubles (Fake Streaming Fast Scanner & Fake Mole Runner)

private final class ControlledFakeFastScanner: FastCleanScanning, @unchecked Sendable {
    private let events: [FastCleanScanEvent]
    private let delayMillisecondsPerEvent: Int
    private let errorToThrow: Error?

    init(
        events: [FastCleanScanEvent],
        delayMillisecondsPerEvent: Int = 10,
        errorToThrow: Error? = nil
    ) {
        self.events = events
        self.delayMillisecondsPerEvent = delayMillisecondsPerEvent
        self.errorToThrow = errorToThrow
    }

    func scanStream() -> AsyncThrowingStream<FastCleanScanEvent, Error> {
        let events = self.events
        let delayMs = self.delayMillisecondsPerEvent
        let errorToThrow = self.errorToThrow
        return AsyncThrowingStream { continuation in
            let task = Task.detached {
                for event in events {
                    if Task.isCancelled {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    if delayMs > 0 {
                        try? await Task.sleep(for: .milliseconds(delayMs))
                    }
                    if Task.isCancelled {
                        continuation.finish(throwing: CancellationError())
                        return
                    }
                    continuation.yield(event)
                }
                if let errorToThrow {
                    continuation.finish(throwing: errorToThrow)
                } else {
                    continuation.finish()
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }
}

private final class FakeVerificationMoleRunner: MoleRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var nextHandler: @Sendable ([String], (@Sendable (String) -> Void)?) async throws -> MoleCommandResult
    private(set) var recordedCalls: [[String]] = []

    init(handler: @escaping @Sendable ([String], (@Sendable (String) -> Void)?) async throws -> MoleCommandResult) {
        self.nextHandler = handler
    }

    func setHandler(_ handler: @escaping @Sendable ([String], (@Sendable (String) -> Void)?) async throws -> MoleCommandResult) {
        lock.withLock { nextHandler = handler }
    }

    func binaryPath() -> String? { "/fake/mo" }

    func run(arguments: [String], onOutput: (@Sendable (String) -> Void)?) async throws -> MoleCommandResult {
        let handler = lock.withLock { () -> @Sendable ([String], (@Sendable (String) -> Void)?) async throws -> MoleCommandResult in
            recordedCalls.append(arguments)
            return nextHandler
        }
        return try await handler(arguments, onOutput)
    }
}

// MARK: - Stage p23b Unit Tests

final class CleanFastPreviewAppIntegrationTests: XCTestCase {
    private var tempRoot: URL!
    private var fakeHome: URL!
    private var cacheFileURL: URL!
    private var whitelistURL: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoleCoreP23bTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
        fakeHome = base.appendingPathComponent("Users/tester", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        cacheFileURL = base.appendingPathComponent("AppSupport/clean-preview-cache-v1.json")
        whitelistURL = fakeHome.appendingPathComponent(".config/mole/whitelist")
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private func makeSampleSnapshot(
        home: String,
        paths: [(section: String, groupKey: String, groupTitle: String, relPath: String, bytes: Int64, risk: CleanItemRisk)],
        scannedAt: Date = Date(timeIntervalSince1970: 1_750_000_000)
    ) -> CleanSnapshot {
        var recordsBySection: [String: [CleanPathItem]] = [:]
        var sectionOrder: [String] = []
        for entry in paths {
            let fullPath = (home as NSString).appendingPathComponent(entry.relPath)
            let item = CleanPathItem(
                path: fullPath,
                displayPath: "~/\(entry.relPath)",
                sizeBytes: entry.bytes,
                section: entry.section,
                groupKey: entry.groupKey,
                groupTitle: entry.groupTitle,
                risk: entry.risk,
                riskReason: entry.risk == .safe ? "安全缓存" : "谨慎项目"
            )
            if recordsBySection[entry.section] == nil {
                sectionOrder.append(entry.section)
            }
            recordsBySection[entry.section, default: []].append(item)
        }

        let sections: [CleanSnapshotSection] = sectionOrder.map { secTitle in
            let items = recordsBySection[secTitle] ?? []
            var groupOrder: [String] = []
            var byGroup: [String: [CleanPathItem]] = [:]
            for item in items {
                if byGroup[item.groupKey] == nil { groupOrder.append(item.groupKey) }
                byGroup[item.groupKey, default: []].append(item)
            }
            let groups = groupOrder.map { gKey in
                let gItems = byGroup[gKey] ?? []
                return CleanSnapshotGroup(
                    section: secTitle,
                    groupKey: gKey,
                    title: gItems.first?.groupTitle ?? gKey,
                    items: gItems
                )
            }
            return CleanSnapshotSection(
                title: secTitle,
                localizedTitle: CleanListParser.localizeSectionTitle(secTitle),
                groups: groups
            )
        }

        return CleanSnapshot(
            scannedAt: scannedAt,
            sourceFileMtime: scannedAt,
            sections: sections
        )
    }

    // MARK: - 1. Cache Round-Trip, Staleness, and Invalidation Tests

    func testCacheRoundTripAndInvalidationOnVersionWhitelistAndBrokenSymlink() throws {
        let store = CleanPreviewCacheStore(cacheFileURL: cacheFileURL)
        let snap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.a", 12_000_000, .safe),
                ("Developer tools", "project:artifacts", "项目产物", "Projects/demo/__pycache__", 4_000_000, .caution),
            ]
        )

        // Missing whitelist produces deterministic "missing" fingerprint
        let fpMissing = try XCTUnwrap(CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL))
        XCTAssertEqual(fpMissing, CleanPreviewCacheStore.missingWhitelistFingerprint)

        // Save and reload cleanly
        try store.save(
            snapshot: snap,
            moleRuntimeVersion: "1.75.0",
            whitelistHash: fpMissing,
            homeDirectory: fakeHome.path
        )

        let hitResult = store.loadIfValid(
            expectedRuntimeVersion: "1.75.0",
            expectedWhitelistHash: fpMissing,
            expectedHomeDirectory: fakeHome.path
        )
        guard case .hit(let loadedEntry) = hitResult else {
            XCTFail("Expected cache hit, got \(hitResult)")
            return
        }
        XCTAssertEqual(loadedEntry.schemaVersion, CleanPreviewCacheStore.currentSchemaVersion)
        XCTAssertEqual(loadedEntry.moleRuntimeVersion, "1.75.0")
        XCTAssertEqual(loadedEntry.snapshot.totalPrimaryItemCount, 2)
        XCTAssertEqual(loadedEntry.snapshot.totalMeasuredBytes, 16_000_000)

        // Invalidate on runtime version upgrade
        let versionMismatch = store.loadIfValid(
            expectedRuntimeVersion: "1.76.0",
            expectedWhitelistHash: fpMissing,
            expectedHomeDirectory: fakeHome.path
        )
        guard case .invalidated = versionMismatch else {
            XCTFail("Expected invalidation on runtime version change")
            return
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: cacheFileURL.path), "Invalidated cache file should be cleaned up")

        // Save again with an actual whitelist file, then modify whitelist -> invalidates
        try FileManager.default.createDirectory(at: whitelistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("~/Library/Caches/keep-me\n".utf8).write(to: whitelistURL)
        let fp1 = try XCTUnwrap(CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL))
        XCTAssertTrue(fp1.hasPrefix("sha256:"))

        try store.save(
            snapshot: snap,
            moleRuntimeVersion: "1.75.0",
            whitelistHash: fp1,
            homeDirectory: fakeHome.path
        )

        try Data("~/Library/Caches/keep-me\n~/Library/Caches/keep-more\n".utf8).write(to: whitelistURL)
        let fp2 = try XCTUnwrap(CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL))
        XCTAssertNotEqual(fp1, fp2)

        let wlMismatch = store.loadIfValid(
            expectedRuntimeVersion: "1.75.0",
            expectedWhitelistHash: fp2,
            expectedHomeDirectory: fakeHome.path
        )
        guard case .invalidated = wlMismatch else {
            XCTFail("Expected invalidation on whitelist hash change")
            return
        }

        // Fail-closed: broken symlink at whitelistURL produces nil fingerprint and invalidates cache
        try FileManager.default.removeItem(at: whitelistURL)
        try FileManager.default.createSymbolicLink(atPath: whitelistURL.path, withDestinationPath: "/nonexistent/dangling/wl")
        XCTAssertNil(CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL))

        try store.save(
            snapshot: snap,
            moleRuntimeVersion: "1.75.0",
            whitelistHash: fp2,
            homeDirectory: fakeHome.path
        )
        let unreadableResult = store.loadIfValid(
            expectedRuntimeVersion: "1.75.0",
            expectedWhitelistHash: CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL),
            expectedHomeDirectory: fakeHome.path
        )
        guard case .invalidated = unreadableResult else {
            XCTFail("Expected fail-closed invalidation on broken whitelist symlink")
            return
        }
    }

    // MARK: - 2. Safety Gate: Mole Disagreement, Timeout, Parent-vs-Child, and Exact-Match Shortcut

    func testSafetyGateRemovesDisagreedAndTimeoutItemsAndEnforcesExactShortcut() {
        let fastSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.ok", 5_000_000, .safe),
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.disagreed", 3_000_000, .safe),
                ("Developer tools", "project:artifacts", "项目产物", "Scratch/proj/__pycache__", 2_000_000, .caution),
            ]
        )

        // Mole only listed com.example.ok AND reported skipping slow roots
        let moleSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.ok", 5_000_000, .safe),
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.running.bettbox", 0, .safe),
            ]
        )

        let (reconciled, summary) = CleanMoleVerificationGate.reconcile(
            fastSnapshot: fastSnap,
            moleSnapshot: moleSnap,
            moleOutput: "Project caches · skipped 2 slow/incomplete root scans",
            homeDirectory: fakeHome.path,
            duration: 12.5
        )

        XCTAssertEqual(summary.verifiedItemCount, 1)
        XCTAssertEqual(summary.lockedItemCount, 2)
        XCTAssertEqual(summary.moleOnlyItemCount, 1)
        XCTAssertTrue(summary.moleSkippedSlowRoots)

        let okPath = fakeHome.appendingPathComponent("Library/Caches/com.example.ok").path
        let disagreedPath = fakeHome.appendingPathComponent("Library/Caches/com.example.disagreed").path
        let scratchPyCache = fakeHome.appendingPathComponent("Scratch/proj/__pycache__").path

        XCTAssertEqual(reconciled.allPrimaryItemsByID[okPath]?.verificationStatus, .verified)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[okPath]?.isExecutable, true)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[disagreedPath]?.verificationStatus, .unverifiedByMole)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[disagreedPath]?.isSelectable, false)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[disagreedPath]?.isExecutable, false)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[scratchPyCache]?.verificationStatus, .unverifiedByMole)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[scratchPyCache]?.verificationNote, CleanMoleVerificationGate.timeoutRootDisagreementNote)

        // Selection model must automatically strip unverified items when updated
        var model = CleanSelectionModel(snapshot: fastSnap)
        model.selectAll()
        XCTAssertEqual(model.selectedCount, 3)
        model.applyUpdatedSnapshot(reconciled)
        XCTAssertEqual(model.selectedCount, 1)
        XCTAssertEqual(Set(model.selectedItems.map(\.path)), [okPath])

        // Executable path set contains ONLY the verified item
        let execSet = CleanMoleVerificationGate.executableSnapshotPathSet(
            fastSnapshot: reconciled,
            verificationState: .verified(summary)
        )
        XCTAssertEqual(execSet, [okPath])

        // Stale cache or pending verification is NEVER executable
        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: true,
                isScanning: false,
                isExecuting: false,
                verificationState: .staleCache(scannedAt: Date()),
                selectedCount: 1
            )
        )
        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: false,
                isExecuting: false,
                verificationState: .verifyingWithMole(startedAt: Date()),
                selectedCount: 1
            )
        )
        XCTAssertTrue(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: false,
                isExecuting: false,
                verificationState: .verified(summary),
                selectedCount: 1
            )
        )

        // Full `mo clean` shortcut MUST be denied when Mole has extra items or locked items exist
        XCTAssertFalse(
            CleanMoleVerificationGate.canUseFullMoleCleanShortcut(
                selectionModel: model,
                verificationState: .verified(summary),
                isShowingStaleCache: false,
                isFixtureMode: false
            )
        )

        // Now test EXACT match: fastSnap == moleSnap, all selected -> shortcut allowed!
        let exactSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.ok", 5_000_000, .safe),
            ]
        )
        let (exactReconciled, exactSummary) = CleanMoleVerificationGate.reconcile(
            fastSnapshot: exactSnap,
            moleSnapshot: exactSnap,
            moleOutput: "",
            homeDirectory: fakeHome.path,
            duration: 8.0
        )
        var exactModel = CleanSelectionModel(snapshot: exactReconciled)
        exactModel.selectAll()
        XCTAssertTrue(
            CleanMoleVerificationGate.canUseFullMoleCleanShortcut(
                selectionModel: exactModel,
                verificationState: .verified(exactSummary),
                isShowingStaleCache: false,
                isFixtureMode: false
            )
        )
        // But if fastSnap omitted even 1 item that Mole listed (exactSnap vs moleSnap with bettbox), shortcut MUST be false!
        let (subsetReconciled, subsetSummary) = CleanMoleVerificationGate.reconcile(
            fastSnapshot: exactSnap,
            moleSnapshot: moleSnap,
            moleOutput: "",
            homeDirectory: fakeHome.path,
            duration: 8.0
        )
        var subsetModel = CleanSelectionModel(snapshot: subsetReconciled)
        subsetModel.selectAll()
        XCTAssertEqual(subsetSummary.moleOnlyItemCount, 1)
        XCTAssertFalse(
            CleanMoleVerificationGate.canUseFullMoleCleanShortcut(
                selectionModel: subsetModel,
                verificationState: .verified(subsetSummary),
                isShowingStaleCache: false,
                isFixtureMode: false
            ),
            "Full mo clean shortcut must NOT run when Mole would delete an extra item the fast scanner did not show"
        )
    }

    func testSafetyGateDoesNotVerifyBroaderParentFromNarrowerMoleChild() {
        let fastSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.app", 10_000_000, .safe),
            ]
        )
        let moleSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.app/subcache", 2_000_000, .safe),
            ]
        )
        let (reconciled, summary) = CleanMoleVerificationGate.reconcile(
            fastSnapshot: fastSnap,
            moleSnapshot: moleSnap,
            moleOutput: "",
            homeDirectory: fakeHome.path,
            duration: 3.0
        )
        XCTAssertEqual(summary.verifiedItemCount, 0)
        XCTAssertEqual(summary.lockedItemCount, 1)
        let parentPath = fakeHome.appendingPathComponent("Library/Caches/com.example.app").path
        XCTAssertEqual(reconciled.allPrimaryItemsByID[parentPath]?.verificationStatus, .unverifiedByMole)
    }

    // MARK: - 3. Streaming Coordinator Lifecycle (Warm Cache -> Streaming -> Mole Verification -> Disagreement)

    @MainActor
    func testStreamingCoordinatorWarmCacheReplacesWithStreamingAndReconcilesWithMole() async throws {
        let cacheStore = CleanPreviewCacheStore(cacheFileURL: cacheFileURL)
        let fp = try XCTUnwrap(CleanPreviewCacheStore.whitelistFingerprint(at: whitelistURL))

        // Seed a valid stale cache from 1 hour ago
        let staleDate = Date().addingTimeInterval(-3600)
        let cachedSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.old.cached", 1_000_000, .safe),
            ],
            scannedAt: staleDate
        )
        try cacheStore.save(
            snapshot: cachedSnap,
            moleRuntimeVersion: "1.75.0",
            whitelistHash: fp,
            homeDirectory: fakeHome.path
        )

        // Fresh fast scan streams 2 sections sequentially
        let sec1Snap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("Apps & utilities", "caches:fast", "快速应用缓存", "Library/Caches/com.fast.one", 4_000_000, .safe),
            ],
            scannedAt: Date()
        )
        let fullFastSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("Apps & utilities", "caches:fast", "快速应用缓存", "Library/Caches/com.fast.one", 4_000_000, .safe),
                ("Developer tools", "project:artifacts", "项目产物", "Scratch/unverified/__pycache__", 6_000_000, .caution),
            ],
            scannedAt: Date()
        )

        let timing1 = FastCleanSectionTiming(section: .appsAndUtilities, candidateCount: 1, enumerateDuration: 0.01, sizeDuration: 0.01, totalDuration: 0.02)
        let timing2 = FastCleanSectionTiming(section: .developerTools, candidateCount: 1, enumerateDuration: 0.02, sizeDuration: 0.02, totalDuration: 0.04)
        let metrics = FastCleanScanMetrics(
            totalDuration: 0.08,
            rulesLoadDuration: 0.002,
            processSnapshotDuration: 0.01,
            sectionTimings: [timing1, timing2],
            rulesLoadedFromRuntime: true,
            activeWhitelistCount: 12,
            processCount: 50,
            sizeMode: .apfsPrivateSize
        )

        let fakeScanner = ControlledFakeFastScanner(
            events: [
                .sectionCompleted(timing: timing1, partialSnapshot: sec1Snap),
                .sectionCompleted(timing: timing2, partialSnapshot: fullFastSnap),
                .completed(FastCleanScanResult(snapshot: fullFastSnap, metrics: metrics)),
            ],
            delayMillisecondsPerEvent: 30
        )

        // Fake Mole runner confirms ONLY com.fast.one (disagrees with Scratch/unverified/__pycache__)
        let moleVerifiedSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("Apps & utilities", "caches:fast", "快速应用缓存", "Library/Caches/com.fast.one", 4_000_000, .safe),
            ],
            scannedAt: Date()
        )
        let fakeRunner = FakeVerificationMoleRunner { args, onOutput in
            XCTAssertEqual(args, ["clean", "--dry-run"])
            onOutput?("➤ Apps & utilities\n  ○ Fast app cache · 1 item, 4.0MB dry\n")
            try? await Task.sleep(for: .milliseconds(40))
            return MoleCommandResult(
                exitCode: 0,
                stdout: "➤ Apps & utilities\n  ○ Fast app cache · 1 item, 4.0MB dry\nProject caches · skipped 1 slow/incomplete root scans\n",
                stderr: ""
            )
        }

        let coordinator = CleanPreviewCoordinator(
            scannerFactory: { fakeScanner },
            runner: fakeRunner,
            cacheStore: cacheStore,
            cleanListLoader: { _, _ in moleVerifiedSnap },
            runtimeVersionProvider: { "1.75.0" },
            homeDirectory: fakeHome.path,
            whitelistURL: whitelistURL,
            timingLogger: CleanScanTimingLogger(logFilePath: nil),
            totalExpectedSections: 2
        )

        var sawStale = false
        var sawStreamingFresh = false
        var sawVerifying = false
        var sawVerified = false

        coordinator.onStateChanged = { st in
            if st.isShowingStaleCache {
                sawStale = true
                XCTAssertFalse(
                    CleanMoleVerificationGate.canExecuteSelection(
                        isShowingStaleCache: st.isShowingStaleCache,
                        isScanning: st.isScanningFastPreview,
                        isExecuting: false,
                        verificationState: st.verificationState,
                        selectedCount: st.selectionModel?.selectedCount ?? 0
                    ),
                    "Stale cache must never be executable"
                )
            }
            if st.isScanningFastPreview && !st.isShowingStaleCache && st.completedSectionCount == 1 {
                sawStreamingFresh = true
            }
            if st.verificationState.isVerifying {
                sawVerifying = true
            }
            if st.verificationState.isVerified {
                sawVerified = true
            }
        }

        coordinator.startPreviewScan(useDebugFlag: false, loadCacheFirst: true, runBackgroundMoleVerification: true)

        // Immediately after start, stale cache must be loaded synchronously!
        XCTAssertTrue(coordinator.state.isShowingStaleCache)
        XCTAssertEqual(coordinator.state.snapshot?.totalPrimaryItemCount, 1)

        // Wait for streaming + background Mole verification to finish
        let deadline = Date().addingTimeInterval(5.0)
        while !coordinator.state.verificationState.isVerified && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(25))
        }

        XCTAssertTrue(sawStale)
        XCTAssertTrue(sawStreamingFresh)
        XCTAssertTrue(sawVerifying)
        XCTAssertTrue(sawVerified)
        XCTAssertFalse(coordinator.state.isShowingStaleCache)
        XCTAssertFalse(coordinator.state.isScanningFastPreview)

        guard case .verified(let summary) = coordinator.state.verificationState else {
            XCTFail("Expected verified state, got \(coordinator.state.verificationState)")
            return
        }
        XCTAssertEqual(summary.verifiedItemCount, 1)
        XCTAssertEqual(summary.lockedItemCount, 1)
        XCTAssertEqual(coordinator.state.selectionModel?.selectedCount, 1)

        // Verify fresh cache was saved to disk
        try? await Task.sleep(for: .milliseconds(100))
        let reloaded = cacheStore.loadIfValid(
            expectedRuntimeVersion: "1.75.0",
            expectedWhitelistHash: fp,
            expectedHomeDirectory: fakeHome.path
        )
        guard case .hit(let persisted) = reloaded else {
            XCTFail("Expected fresh snapshot to be persisted to cache")
            return
        }
        XCTAssertEqual(persisted.snapshot.totalPrimaryItemCount, 2)
    }

    @MainActor
    func testCoordinatorFailsClosedWhenMoleVerificationFailsAndRecoversOnRetry() async throws {
        let fastSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.a", 2_000_000, .safe),
            ]
        )
        let metrics = FastCleanScanMetrics(
            totalDuration: 0.05,
            rulesLoadDuration: 0.001,
            processSnapshotDuration: 0.01,
            sectionTimings: [],
            rulesLoadedFromRuntime: true,
            activeWhitelistCount: 5,
            processCount: 10,
            sizeMode: .apfsPrivateSize
        )
        let fakeScanner = ControlledFakeFastScanner(
            events: [.completed(FastCleanScanResult(snapshot: fastSnap, metrics: metrics))],
            delayMillisecondsPerEvent: 5
        )
        let fakeRunner = FakeVerificationMoleRunner { _, _ in
            MoleCommandResult(exitCode: 124, stdout: "", stderr: "timeout")
        }

        let coordinator = CleanPreviewCoordinator(
            scannerFactory: { fakeScanner },
            runner: fakeRunner,
            cacheStore: CleanPreviewCacheStore(cacheFileURL: cacheFileURL),
            cleanListLoader: { _, _ in nil },
            runtimeVersionProvider: { "1.75.0" },
            homeDirectory: fakeHome.path,
            whitelistURL: whitelistURL,
            timingLogger: CleanScanTimingLogger(logFilePath: nil),
            totalExpectedSections: 1
        )

        coordinator.startPreviewScan(loadCacheFirst: false, runBackgroundMoleVerification: true)

        let failDeadline = Date().addingTimeInterval(3.0)
        while Date() < failDeadline {
            if case .verificationFailed = coordinator.state.verificationState { break }
            try? await Task.sleep(for: .milliseconds(20))
        }

        guard case .verificationFailed = coordinator.state.verificationState else {
            XCTFail("Expected verificationFailed, got \(coordinator.state.verificationState)")
            return
        }
        XCTAssertEqual(coordinator.state.snapshot?.totalUnverifiedCount, 1)
        XCTAssertEqual(coordinator.state.selectionModel?.selectedCount, 0)
        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: false,
                isExecuting: false,
                verificationState: coordinator.state.verificationState,
                selectedCount: 1
            )
        )

        // Now Mole succeeds on retry
        fakeRunner.setHandler { _, _ in
            MoleCommandResult(exitCode: 0, stdout: "➤ User essentials\n  ○ User app cache · 1 item, 2.0MB dry\n", stderr: "")
        }
        let coordinator2 = CleanPreviewCoordinator(
            scannerFactory: { fakeScanner },
            runner: fakeRunner,
            cacheStore: CleanPreviewCacheStore(cacheFileURL: cacheFileURL),
            cleanListLoader: { _, _ in fastSnap },
            runtimeVersionProvider: { "1.75.0" },
            homeDirectory: fakeHome.path,
            whitelistURL: whitelistURL,
            timingLogger: CleanScanTimingLogger(logFilePath: nil),
            totalExpectedSections: 1
        )
        coordinator2.startPreviewScan(loadCacheFirst: false, runBackgroundMoleVerification: true)
        let okDeadline = Date().addingTimeInterval(3.0)
        while !coordinator2.state.verificationState.isVerified && Date() < okDeadline {
            try? await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(coordinator2.state.verificationState.isVerified)
        XCTAssertEqual(coordinator2.state.snapshot?.totalUnverifiedCount, 0)
    }

    // MARK: - 4. Incremental Text Parser Parity & CachedAppBundleNameResolver

    func testIncrementalCleanTextParserMatchesFullParseAcrossArbitraryChunkSplits() async {
        let sample = """
        ⚙ Apple Silicon | Free space: 184.20GB
        ⚙ Whitelist: 25 protected patterns
        ◎ Dry run mode — no files deleted
        [DEBUG] === User app cache ===
        [DEBUG] Risk Level: LOW - safe to remove
        [DEBUG] keep: ~/Library/Caches/com.apple.Safari
        ➤ User essentials
          ○ User app cache · 50 items, 314.3MB dry
          ○ User app logs · 12 items, 42.5MB dry
        ➤ Developer tools
          ✓ Xcode DerivedData · 4 items, 1.25GB
        Potential space: 1.61GB
        """

        let fullReport = CleanDryRunTextParser.parse(sample)
        let fullProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
            sample,
            estimatedTotalBytes: 2_000_000_000,
            estimatedTotalCategories: 3,
            elapsed: 5.0
        )

        // Feed in tiny 7-character chunks (splitting lines mid-token) through off-MainActor actor
        let processor = IncrementalCleanTextStreamProcessor()
        var idx = sample.startIndex
        while idx < sample.endIndex {
            let next = sample.index(idx, offsetBy: 7, limitedBy: sample.endIndex) ?? sample.endIndex
            await processor.append(String(sample[idx..<next]))
            idx = next
        }
        await processor.finish()

        let streamedReport = await processor.previewReport()
        let streamedProgress = await processor.executionProgress(
            estimatedTotalBytes: 2_000_000_000,
            estimatedTotalCategories: 3,
            elapsed: 5.0
        )

        XCTAssertEqual(streamedReport.sections.count, fullReport.sections.count)
        XCTAssertEqual(streamedReport.measuredTotalBytes, fullReport.measuredTotalBytes)
        XCTAssertEqual(streamedReport.whitelistSummary, fullReport.whitelistSummary)
        XCTAssertEqual(streamedReport.notes, fullReport.notes)
        XCTAssertEqual(streamedProgress.completed, fullProgress.completed)
        XCTAssertEqual(streamedProgress.processedBytes, fullProgress.processedBytes)
        XCTAssertEqual(streamedProgress.currentSection, fullProgress.currentSection)
    }

    func testCachedAppBundleNameResolverCachesWithinTTLAndInvalidates() {
        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() { lock.withLock { value += 1 } }
            var current: Int { lock.withLock { value } }
        }
        let counter = CounterBox()
        let resolver = CachedAppBundleNameResolver(ttl: 60.0) {
            counter.increment()
            return LiveAppBundleNameResolver(applicationDirectories: [])
        }

        _ = resolver.appName(forBundleID: "com.example.one")
        _ = resolver.appName(forBundleID: "com.example.two")
        _ = resolver.snapshotForScan()
        XCTAssertEqual(counter.current, 1, "Resolver must only scan once within TTL")

        resolver.invalidate()
        _ = resolver.appName(forBundleID: "com.example.three")
        XCTAssertEqual(counter.current, 2, "Resolver must reload after invalidate()")
    }

    @MainActor
    func testCoordinatorCancellationDuringStreamingStopsCleanlyWithoutStartingVerification() async throws {
        let sec1Snap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("Apps & utilities", "caches:fast", "快速应用缓存", "Library/Caches/com.fast.one", 4_000_000, .safe),
            ]
        )
        let timing1 = FastCleanSectionTiming(section: .appsAndUtilities, candidateCount: 1, enumerateDuration: 0.01, sizeDuration: 0.01, totalDuration: 0.02)
        let metrics = FastCleanScanMetrics(
            totalDuration: 0.5,
            rulesLoadDuration: 0.001,
            processSnapshotDuration: 0.01,
            sectionTimings: [timing1],
            rulesLoadedFromRuntime: true,
            activeWhitelistCount: 5,
            processCount: 10,
            sizeMode: .apfsPrivateSize
        )
        let slowScanner = ControlledFakeFastScanner(
            events: [
                .sectionCompleted(timing: timing1, partialSnapshot: sec1Snap),
                .completed(FastCleanScanResult(snapshot: sec1Snap, metrics: metrics)),
            ],
            delayMillisecondsPerEvent: 400
        )
        let fakeRunner = FakeVerificationMoleRunner { _, _ in
            MoleCommandResult(exitCode: 0, stdout: "", stderr: "")
        }
        let coordinator = CleanPreviewCoordinator(
            scannerFactory: { slowScanner },
            runner: fakeRunner,
            cacheStore: CleanPreviewCacheStore(cacheFileURL: cacheFileURL),
            cleanListLoader: { _, _ in sec1Snap },
            runtimeVersionProvider: { "1.75.0" },
            homeDirectory: fakeHome.path,
            whitelistURL: whitelistURL,
            timingLogger: CleanScanTimingLogger(logFilePath: nil),
            totalExpectedSections: 2
        )

        coordinator.startPreviewScan(loadCacheFirst: false, runBackgroundMoleVerification: true)
        XCTAssertTrue(coordinator.state.isScanningFastPreview)
        try? await Task.sleep(for: .milliseconds(50))
        coordinator.cancel()
        XCTAssertFalse(coordinator.state.isScanningFastPreview)
        try? await Task.sleep(for: .milliseconds(150))
        XCTAssertTrue(fakeRunner.recordedCalls.isEmpty, "Cancelled fast scan must never launch background Mole verification")
    }
}
