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
        paths: [(section: String, groupKey: String, groupTitle: String, relPath: String, bytes: Int64, risk: CleanItemRisk, targetKind: FastCleanTargetKind)],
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
                riskReason: entry.risk == .safe ? "安全缓存" : (entry.risk == .blocked ? "已保护" : "谨慎项目"),
                targetKind: entry.targetKind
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

    private func makeSampleSnapshot(
        home: String,
        paths: [(section: String, groupKey: String, groupTitle: String, relPath: String, bytes: Int64, risk: CleanItemRisk)],
        scannedAt: Date = Date(timeIntervalSince1970: 1_750_000_000)
    ) -> CleanSnapshot {
        makeSampleSnapshot(
            home: home,
            paths: paths.map { ($0.section, $0.groupKey, $0.groupTitle, $0.relPath, $0.bytes, $0.risk, .unclassified) },
            scannedAt: scannedAt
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

        // Stale cache is NEVER executable; scanning is NEVER executable;
        // unclassified/FUZZY items during verification are NEVER executable; verified items ARE executable.
        let unclassifiedPending = CleanMoleVerificationGate.applyPreVerificationTrust(fastSnap)
        let pendingModel = CleanSelectionModel(snapshot: unclassifiedPending)
        XCTAssertEqual(pendingModel.selectedCount, 0, "Unclassified (default FUZZY) items must stay locked before verification")

        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: true,
                isScanning: false,
                isExecuting: false,
                verificationState: .staleCache(scannedAt: Date()),
                selectionModel: model
            )
        )
        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: false,
                isExecuting: false,
                verificationState: .verifyingWithMole(startedAt: Date()),
                selectionModel: pendingModel
            )
        )
        XCTAssertTrue(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: false,
                isExecuting: false,
                verificationState: .verified(summary),
                selectionModel: model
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
                selectionModel: coordinator.state.selectionModel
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

    // MARK: - 5. Stage p24: Safe-Before-Verify Classification, Policy, and Delete-Time Rechecks

    func testSafeBeforeVerifyAllowsSafeItemsPreVerificationLocksFuzzyAndMoleWinsOnDisagreement() {
        let rawSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.cleanable", 10_000_000, .safe, .userAppCache),
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.safeDisagreed", 4_000_000, .safe, .userAppCache),
                ("Developer tools", "project:artifacts", "项目产物", "Projects/demo/__pycache__", 8_000_000, .safe, .projectCacheWalk),
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.foo", 1_000_000, .safe, .ambiguousReverseDNSCache),
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.whitelisted", 2_000_000, .blocked, .userAppCache),
            ]
        )

        let safeOkPath = fakeHome.appendingPathComponent("Library/Caches/com.example.cleanable").path
        let safeDisagreedPath = fakeHome.appendingPathComponent("Library/Caches/com.example.safeDisagreed").path
        let projectPath = fakeHome.appendingPathComponent("Projects/demo/__pycache__").path
        let ambiguousPath = fakeHome.appendingPathComponent("Library/Caches/com.foo").path
        let blockedPath = fakeHome.appendingPathComponent("Library/Caches/com.example.whitelisted").path

        // Step A: Apply pre-verification trust classification
        let preVerifySnap = CleanMoleVerificationGate.applyPreVerificationTrust(rawSnap)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[safeOkPath]?.verificationStatus, .readyBeforeVerification)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[safeOkPath]?.isSelectable, true)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[safeOkPath]?.isExecutable, true)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[safeDisagreedPath]?.verificationStatus, .readyBeforeVerification)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[projectPath]?.verificationStatus, .pendingVerification)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[projectPath]?.isSelectable, false)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[projectPath]?.isExecutable, false)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[ambiguousPath]?.verificationStatus, .pendingVerification)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[ambiguousPath]?.isSelectable, false)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[blockedPath]?.risk, .blocked)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[blockedPath]?.isSelectable, false)
        XCTAssertEqual(preVerifySnap.allPrimaryItemsByID[blockedPath]?.isExecutable, false)

        // Default selection selects ONLY SAFE non-blocked items; FUZZY items cannot be selected even via selectAll()
        var model = CleanSelectionModel(snapshot: preVerifySnap)
        XCTAssertEqual(Set(model.selectedItems.map(\.path)), [safeOkPath, safeDisagreedPath])
        model.setItem(projectPath, selected: true)
        model.setItem(ambiguousPath, selected: true)
        model.setItem(blockedPath, selected: true)
        XCTAssertEqual(Set(model.selectedItems.map(\.path)), [safeOkPath, safeDisagreedPath])

        // During fast scan in progress: NEVER cleanable
        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: true,
                isExecuting: false,
                verificationState: .scanningFastPreview,
                selectionModel: model
            )
        )
        XCTAssertTrue(
            CleanMoleVerificationGate.executableSnapshotPathSet(
                fastSnapshot: preVerifySnap,
                verificationState: .verifyingWithMole(startedAt: Date()),
                isShowingStaleCache: false,
                isScanning: true
            ).isEmpty
        )

        // While showing stale cache: NEVER cleanable (even for SAFE targetKinds!)
        let staleMarked = CleanMoleVerificationGate.markPendingVerification(rawSnap)
        XCTAssertEqual(CleanSelectionModel(snapshot: staleMarked).selectedCount, 0)
        XCTAssertFalse(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: true,
                isScanning: false,
                isExecuting: false,
                verificationState: .staleCache(scannedAt: Date()),
                selectionModel: model
            )
        )
        XCTAssertTrue(
            CleanMoleVerificationGate.executableSnapshotPathSet(
                fastSnapshot: preVerifySnap,
                verificationState: .verifyingWithMole(startedAt: Date()),
                isShowingStaleCache: true,
                isScanning: false
            ).isEmpty
        )

        // After fast scan completes, BEFORE Mole finishes (`.verifyingWithMole`):
        // - SAFE selected items ARE executable!
        // - FUZZY & blocked items are NOT in executableSnapshotPathSet!
        // - Full `mo clean` shortcut is STRICTLY forbidden pre-verification!
        let verifyingState = CleanMoleVerificationState.verifyingWithMole(startedAt: Date())
        XCTAssertTrue(
            CleanMoleVerificationGate.canExecuteSelection(
                isShowingStaleCache: false,
                isScanning: false,
                isExecuting: false,
                verificationState: verifyingState,
                selectionModel: model
            )
        )
        let preExecSet = CleanMoleVerificationGate.executableSnapshotPathSet(
            fastSnapshot: preVerifySnap,
            verificationState: verifyingState
        )
        XCTAssertEqual(preExecSet, [safeOkPath, safeDisagreedPath])
        XCTAssertFalse(
            CleanMoleVerificationGate.canUseFullMoleCleanShortcut(
                selectionModel: model,
                verificationState: verifyingState,
                isShowingStaleCache: false,
                isFixtureMode: false
            ),
            "mo clean shortcut must NEVER run before Mole verification finishes"
        )

        // Even when a snapshot has ONLY SAFE items and all are selected, shortcut is STILL forbidden pre-verification
        let allSafeOnly = CleanMoleVerificationGate.applyPreVerificationTrust(
            makeSampleSnapshot(
                home: fakeHome.path,
                paths: [
                    ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.cleanable", 10_000_000, .safe, .userAppCache),
                ]
            )
        )
        var allSafeModel = CleanSelectionModel(snapshot: allSafeOnly)
        allSafeModel.selectAll()
        XCTAssertFalse(
            CleanMoleVerificationGate.canUseFullMoleCleanShortcut(
                selectionModel: allSafeModel,
                verificationState: verifyingState,
                isShowingStaleCache: false,
                isFixtureMode: false
            )
        )

        // Step B: Mole finishes and lists safeOkPath + projectPath, but DOES NOT list safeDisagreedPath or ambiguousPath.
        // Mole ALWAYS wins:
        // - projectPath unlocks (`.verified`) and becomes selectable + default-selected!
        // - safeDisagreedPath becomes `.unverifiedByMole` (LOCKED, deselected) AND recorded in `safeDisagreedPaths`!
        let moleSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", "Library/Caches/com.example.cleanable", 10_000_000, .safe, .unclassified),
                ("Developer tools", "project:artifacts", "项目产物", "Projects/demo/__pycache__", 8_000_000, .safe, .unclassified),
            ]
        )
        let (reconciled, summary) = CleanMoleVerificationGate.reconcile(
            fastSnapshot: preVerifySnap,
            moleSnapshot: moleSnap,
            moleOutput: "",
            homeDirectory: fakeHome.path,
            duration: 9.0
        )

        XCTAssertEqual(summary.verifiedItemCount, 2)
        XCTAssertEqual(summary.lockedItemCount, 2)
        XCTAssertEqual(summary.safeDisagreedPaths, [safeDisagreedPath], "SAFE disagreement must be recorded for diagnostics")
        XCTAssertEqual(reconciled.allPrimaryItemsByID[safeOkPath]?.verificationStatus, .verified)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[projectPath]?.verificationStatus, .verified)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[projectPath]?.isSelectable, true)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[safeDisagreedPath]?.verificationStatus, .unverifiedByMole)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[safeDisagreedPath]?.isSelectable, false)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[safeDisagreedPath]?.isExecutable, false)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[safeDisagreedPath]?.verificationNote, CleanMoleVerificationGate.safeDisagreementNote)
        XCTAssertEqual(reconciled.allPrimaryItemsByID[ambiguousPath]?.verificationStatus, .unverifiedByMole)

        // Updating selection model strips safeDisagreedPath and unlocks newly-verified projectPath
        model.applyUpdatedSnapshot(reconciled)
        XCTAssertEqual(Set(model.selectedItems.map(\.path)), [safeOkPath, projectPath])

        let postExecSet = CleanMoleVerificationGate.executableSnapshotPathSet(
            fastSnapshot: reconciled,
            verificationState: .verified(summary)
        )
        XCTAssertEqual(postExecSet, [safeOkPath, projectPath])
    }

    @MainActor
    func testCoordinatorEnablesCleanSelectionPreVerificationAndLogsSafeDisagreementDiagnostic() async throws {
        let timingLogURL = tempRoot.appendingPathComponent("p24-timing.jsonl")
        let timingLogger = CleanScanTimingLogger(logFilePath: timingLogURL.path)

        let safeOkRel = "Library/Caches/com.example.safeok"
        let safeBugRel = "Library/Caches/com.example.safedisagreed"
        let projectRel = "Projects/app/__pycache__"

        let fastSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", safeOkRel, 6_000_000, .safe, .userAppCache),
                ("User essentials", "library:caches", "用户应用缓存", safeBugRel, 2_000_000, .safe, .userAppCache),
                ("Developer tools", "project:artifacts", "项目产物", projectRel, 9_000_000, .safe, .projectCacheWalk),
            ]
        )
        let metrics = FastCleanScanMetrics(
            totalDuration: 0.05,
            rulesLoadDuration: 0.001,
            processSnapshotDuration: 0.01,
            sectionTimings: [],
            rulesLoadedFromRuntime: true,
            activeWhitelistCount: 10,
            processCount: 40,
            sizeMode: .apfsPrivateSize
        )
        let fakeScanner = ControlledFakeFastScanner(
            events: [.completed(FastCleanScanResult(snapshot: fastSnap, metrics: metrics))],
            delayMillisecondsPerEvent: 10
        )

        let moleSnap = makeSampleSnapshot(
            home: fakeHome.path,
            paths: [
                ("User essentials", "library:caches", "用户应用缓存", safeOkRel, 6_000_000, .safe, .unclassified),
                ("Developer tools", "project:artifacts", "项目产物", projectRel, 9_000_000, .safe, .unclassified),
            ]
        )
        let fakeRunner = FakeVerificationMoleRunner { _, _ in
            try? await Task.sleep(for: .milliseconds(80))
            return MoleCommandResult(exitCode: 0, stdout: "", stderr: "")
        }

        let coordinator = CleanPreviewCoordinator(
            scannerFactory: { fakeScanner },
            runner: fakeRunner,
            cacheStore: CleanPreviewCacheStore(cacheFileURL: cacheFileURL),
            cleanListLoader: { _, _ in moleSnap },
            runtimeVersionProvider: { "1.75.0" },
            homeDirectory: fakeHome.path,
            whitelistURL: whitelistURL,
            timingLogger: timingLogger,
            totalExpectedSections: 2
        )

        final class PreVerifyObservation: @unchecked Sendable {
            private let lock = NSLock()
            private var _sawEnabledPreVerify = false
            private var _selectedCountPreVerify = 0
            private var _pendingCountPreVerify = 0

            func record(enabled: Bool, selectedCount: Int, pendingCount: Int) {
                lock.withLock {
                    if enabled && !_sawEnabledPreVerify {
                        _sawEnabledPreVerify = true
                        _selectedCountPreVerify = selectedCount
                        _pendingCountPreVerify = pendingCount
                    }
                }
            }

            var snapshot: (enabled: Bool, selectedCount: Int, pendingCount: Int) {
                lock.withLock { (_sawEnabledPreVerify, _selectedCountPreVerify, _pendingCountPreVerify) }
            }
        }
        let obs = PreVerifyObservation()

        coordinator.onStateChanged = { st in
            if st.verificationState.isVerifying && !st.isScanningFastPreview {
                let enabled = CleanMoleVerificationGate.canExecuteSelection(
                    isShowingStaleCache: st.isShowingStaleCache,
                    isScanning: st.isScanningFastPreview,
                    isExecuting: false,
                    verificationState: st.verificationState,
                    selectionModel: st.selectionModel
                )
                obs.record(
                    enabled: enabled,
                    selectedCount: st.selectionModel?.selectedCount ?? 0,
                    pendingCount: st.snapshot?.totalPendingVerificationCount ?? 0
                )
            }
        }

        coordinator.startPreviewScan(loadCacheFirst: false, runBackgroundMoleVerification: true)

        let deadline = Date().addingTimeInterval(5.0)
        while !coordinator.state.verificationState.isVerified && Date() < deadline {
            try? await Task.sleep(for: .milliseconds(20))
        }

        let pre = obs.snapshot
        XCTAssertTrue(pre.enabled, "Clean button must be enabled immediately after fast scan for SAFE items")
        XCTAssertEqual(pre.selectedCount, 2, "Only the 2 SAFE items should be selected before Mole verification")
        XCTAssertEqual(pre.pendingCount, 1, "The 1 project cache item must be pending verification")

        guard case .verified(let summary) = coordinator.state.verificationState else {
            XCTFail("Expected verified state")
            return
        }
        XCTAssertEqual(summary.verifiedItemCount, 2)
        XCTAssertEqual(summary.lockedItemCount, 1)
        XCTAssertEqual(summary.safeDisagreedPaths.count, 1)

        // Verify JSONL timing log contains `clean_selection_enabled` (pre_verification) AND `safe_classification_disagreement`
        let logText = try String(contentsOf: timingLogURL, encoding: .utf8)
        XCTAssertTrue(logText.contains("\"event\":\"clean_selection_enabled\""))
        XCTAssertTrue(logText.contains("\"stage\":\"pre_verification\""))
        XCTAssertTrue(logText.contains("\"event\":\"safe_classification_disagreement\""))
        XCTAssertTrue(logText.contains("\"event\":\"mole_verify_complete\""))
    }

    func testFastCleanScannerClassifiesSafeVsFuzzyAndExcludesRunningAndWhitelisted() async throws {
        let fm = FileManager.default
        let home = tempRoot.appendingPathComponent("ScanHome", isDirectory: true)
        let varCache = tempRoot.appendingPathComponent("VarCache", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
        try fm.createDirectory(at: varCache, withIntermediateDirectories: true)

        // 1. SAFE: ~/Library/Caches/com.example.CleanApp (not running, not whitelisted)
        let safeAppCache = home.appendingPathComponent("Library/Caches/com.example.CleanApp", isDirectory: true)
        try fm.createDirectory(at: safeAppCache, withIntermediateDirectories: true)
        try Data(repeating: 0x11, count: 4096).write(to: safeAppCache.appendingPathComponent("cache.bin"))

        // 2. RUNNING APP (must NEVER be listed / cleanable): ~/Library/Caches/com.example.RunningApp
        let runningAppCache = home.appendingPathComponent("Library/Caches/com.example.RunningApp", isDirectory: true)
        try fm.createDirectory(at: runningAppCache, withIntermediateDirectories: true)
        try Data(repeating: 0x22, count: 4096).write(to: runningAppCache.appendingPathComponent("live.bin"))

        // 3. WHITELISTED (must NEVER be listed / cleanable): ~/Library/Caches/com.example.WhitelistedApp
        let whitelistedCache = home.appendingPathComponent("Library/Caches/com.example.WhitelistedApp", isDirectory: true)
        try fm.createDirectory(at: whitelistedCache, withIntermediateDirectories: true)
        try Data(repeating: 0x33, count: 4096).write(to: whitelistedCache.appendingPathComponent("keep.bin"))

        // 4. FUZZY (ambiguous reverse-DNS): ~/Library/Caches/com.foo
        let ambiguousCache = home.appendingPathComponent("Library/Caches/com.foo", isDirectory: true)
        try fm.createDirectory(at: ambiguousCache, withIntermediateDirectories: true)
        try Data(repeating: 0x44, count: 4096).write(to: ambiguousCache.appendingPathComponent("data.bin"))

        // 5. SAFE: ~/Library/Logs/demo.log
        let logFile = home.appendingPathComponent("Library/Logs/demo.log")
        try fm.createDirectory(at: logFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x55, count: 2048).write(to: logFile)

        // 6. SAFE: ~/.npm/_cacache/item
        let npmCache = home.appendingPathComponent(".npm/_cacache/item")
        try fm.createDirectory(at: npmCache.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x66, count: 2048).write(to: npmCache)

        // 7. FUZZY (project cache walk): ~/Projects/sample/__pycache__/mod.pyc
        let pyCache = home.appendingPathComponent("Projects/sample/__pycache__", isDirectory: true)
        try fm.createDirectory(at: pyCache, withIntermediateDirectories: true)
        try Data(repeating: 0x77, count: 2048).write(to: pyCache.appendingPathComponent("mod.pyc"))

        // 8. FUZZY (generic Application Support heuristic walk): ~/Library/Application Support/SomeElectron/Cache/data_0
        let heuristicApp = home.appendingPathComponent("Library/Application Support/SomeElectron", isDirectory: true)
        try fm.createDirectory(at: heuristicApp.appendingPathComponent("GPUCache"), withIntermediateDirectories: true)
        try fm.createDirectory(at: heuristicApp.appendingPathComponent("Cache"), withIntermediateDirectories: true)
        let heuristicCacheFile = heuristicApp.appendingPathComponent("Cache/data_0")
        try Data(repeating: 0x88, count: 2048).write(to: heuristicCacheFile)

        // Write whitelist protecting WhitelistedApp
        let wl = home.appendingPathComponent(".config/mole/whitelist")
        try fm.createDirectory(at: wl.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("~/Library/Caches/com.example.WhitelistedApp\n".utf8).write(to: wl)

        let runningSnapshot = CleanProcessSnapshot(
            entries: [
                CleanProcessEntry(
                    pid: 99999,
                    processName: "RunningApp",
                    executablePath: "/Applications/RunningApp.app/Contents/MacOS/RunningApp",
                    bundleIdentifier: "com.example.RunningApp"
                ),
            ],
            runningBundleIdentifiers: ["com.example.RunningApp"],
            hasCompleteOpenHandleVisibility: false,
            hasBootedSimulatorOverride: false
        )

        let scanner = FastCleanScanner(
            configuration: FastCleanScanConfiguration(
                homeDirectory: home.path,
                rootPrefix: tempRoot.path,
                darwinUserCacheDirectory: varCache.path,
                currentUID: geteuid(),
                whitelistURL: wl,
                processSnapshotProvider: StaticCleanProcessSnapshotProvider(snapshot: runningSnapshot),
                appNameResolver: StaticAppBundleNameResolver(),
                sections: [.userEssentials, .developerTools, .applicationSupport]
            )
        )
        let result = try await scanner.scan()
        let items = result.snapshot.allPrimaryItemsByID

        // Running & whitelisted must be completely excluded
        XCTAssertNil(items[runningAppCache.path], "Running app cache must never be listed")
        XCTAssertNil(items[whitelistedCache.path], "Whitelisted app cache must never be listed")

        // SAFE items -> .safe trustLevel + .readyBeforeVerification (cleanable immediately!)
        let safeCacheItem = try XCTUnwrap(items[safeAppCache.path])
        XCTAssertEqual(safeCacheItem.targetKind, .userAppCache)
        XCTAssertEqual(safeCacheItem.trustLevel, .safe)
        XCTAssertEqual(safeCacheItem.verificationStatus, .readyBeforeVerification)
        XCTAssertTrue(safeCacheItem.isExecutable)

        let logItem = try XCTUnwrap(items[logFile.path])
        XCTAssertEqual(logItem.targetKind, .userAppLog)
        XCTAssertEqual(logItem.trustLevel, .safe)
        XCTAssertEqual(logItem.verificationStatus, .readyBeforeVerification)

        let npmItem = try XCTUnwrap(items[npmCache.path])
        XCTAssertEqual(npmItem.targetKind, .developerToolFixedCache)
        XCTAssertEqual(npmItem.trustLevel, .safe)
        XCTAssertEqual(npmItem.verificationStatus, .readyBeforeVerification)

        // FUZZY items -> .fuzzy trustLevel + .pendingVerification (locked until Mole lists them!)
        let ambItem = try XCTUnwrap(items[ambiguousCache.path])
        XCTAssertEqual(ambItem.targetKind, .ambiguousReverseDNSCache)
        XCTAssertEqual(ambItem.trustLevel, .fuzzy)
        XCTAssertEqual(ambItem.verificationStatus, .pendingVerification)
        XCTAssertFalse(ambItem.isSelectable)
        XCTAssertFalse(ambItem.isExecutable)

        let pyItem = try XCTUnwrap(items[pyCache.path])
        XCTAssertEqual(pyItem.targetKind, .projectCacheWalk)
        XCTAssertEqual(pyItem.trustLevel, .fuzzy)
        XCTAssertEqual(pyItem.verificationStatus, .pendingVerification)
        XCTAssertFalse(pyItem.isSelectable)
        XCTAssertFalse(pyItem.isExecutable)

        let heurItem = try XCTUnwrap(items[heuristicCacheFile.path])
        XCTAssertEqual(heurItem.targetKind, .appSupportHeuristicWalk)
        XCTAssertEqual(heurItem.trustLevel, .fuzzy)
        XCTAssertEqual(heurItem.verificationStatus, .pendingVerification)
        XCTAssertFalse(heurItem.isSelectable)
        XCTAssertFalse(heurItem.isExecutable)
    }

    func testDeleteTimeRecheckAppliesValidatorAndPerItemRunningAppRecheckBeforeEachDelete() async throws {
        let fm = FileManager.default
        let home = tempRoot.appendingPathComponent("ExecHome", isDirectory: true)
        let cache1 = home.appendingPathComponent("Library/Caches/com.example.first/a.dat")
        let cache2 = home.appendingPathComponent("Library/Caches/com.example.second/b.dat")
        let whitelistedFile = home.appendingPathComponent("Library/Caches/com.example.protected/c.dat")
        try fm.createDirectory(at: cache1.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: cache2.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: whitelistedFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("one".utf8).write(to: cache1)
        try Data("two".utf8).write(to: cache2)
        try Data("three".utf8).write(to: whitelistedFile)

        // Dynamic running-apps provider: on call 1 (item 1) nothing is running;
        // on call 2 (item 2) `com.example.second` just launched!
        final class DynamicRunningAppsBox: RunningAppsProviding, @unchecked Sendable {
            private let lock = NSLock()
            private var callCount = 0
            func runningBundleIdentifiers() -> Set<String> {
                lock.withLock {
                    callCount += 1
                    return callCount >= 2 ? ["com.example.second"] : []
                }
            }
        }

        let item1 = CleanPathItem(
            path: cache1.path,
            displayPath: "~/Library/Caches/com.example.first/a.dat",
            sizeBytes: 3,
            section: "User essentials",
            groupKey: "library:caches",
            groupTitle: "用户应用缓存",
            risk: .safe,
            riskReason: "安全缓存",
            targetKind: .userAppCache,
            verificationStatus: .readyBeforeVerification
        )
        let item2 = CleanPathItem(
            path: cache2.path,
            displayPath: "~/Library/Caches/com.example.second/b.dat",
            sizeBytes: 3,
            section: "User essentials",
            groupKey: "library:caches",
            groupTitle: "用户应用缓存",
            risk: .safe,
            riskReason: "安全缓存",
            targetKind: .userAppCache,
            verificationStatus: .readyBeforeVerification
        )
        let item3 = CleanPathItem(
            path: whitelistedFile.path,
            displayPath: "~/Library/Caches/com.example.protected/c.dat",
            sizeBytes: 5,
            section: "User essentials",
            groupKey: "library:caches",
            groupTitle: "用户应用缓存",
            risk: .safe,
            riskReason: "安全缓存",
            targetKind: .userAppCache,
            verificationStatus: .readyBeforeVerification
        )

        let validator = CleanPathValidator(
            homeDirectory: home.path,
            rootPrefix: tempRoot.path,
            userCacheVarFolderPrefix: nil,
            whitelistPatterns: ["~/Library/Caches/com.example.protected"]
        )

        let executor = LiveCleanSelectionExecutor()
        let result = await executor.execute(
            items: [item1, item2, item3],
            mode: .permanentDelete,
            snapshotPaths: [cache1.path, cache2.path, whitelistedFile.path],
            validator: validator,
            runningApps: DynamicRunningAppsBox(),
            onProgress: nil
        )

        // Item 1 deleted; Item 2 skipped because app launched mid-batch; Item 3 skipped because whitelisted at delete-time!
        XCTAssertEqual(result.movedCount, 1)
        XCTAssertFalse(fm.fileExists(atPath: cache1.path), "Safe non-running item should be deleted")
        XCTAssertTrue(fm.fileExists(atPath: cache2.path), "App launched before item 2 delete must be skipped")
        XCTAssertTrue(fm.fileExists(atPath: whitelistedFile.path), "Whitelisted item must be rejected by validator at delete-time")
        XCTAssertEqual(result.skipped.count, 2)
        XCTAssertTrue(result.skipped.contains { $0.path == cache2.path && $0.reason.contains("正在运行") })
        XCTAssertTrue(result.skipped.contains { $0.path == whitelistedFile.path && $0.reason.contains("白名单") })
    }
}
