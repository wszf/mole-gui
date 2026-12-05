import Foundation
import XCTest
@testable import MoleCore

// MARK: - Test Doubles

private struct MockUnreadableTrashFS: SmartDeleteFileSystem {
    let deniedDirectory: String

    func contentsOfDirectory(atPath path: String) throws -> [String] {
        if UninstallPathAllowlist.normalize(path) == UninstallPathAllowlist.normalize(deniedDirectory) {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(EPERM), userInfo: [
                NSLocalizedDescriptionKey: "Operation not permitted (simulated missing FDA)",
            ])
        }
        return try FileManager.default.contentsOfDirectory(atPath: path)
    }

    func fileExists(atPath path: String) -> Bool {
        FileManager.default.fileExists(atPath: path)
    }

    func isReadableDirectory(atPath path: String) -> Bool {
        if UninstallPathAllowlist.normalize(path) == UninstallPathAllowlist.normalize(deniedDirectory) {
            return false
        }
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
}

private actor RecordedEvents {
    private(set) var events: [(SmartDeleteCandidate, SmartDeleteDetectionSource)] = []

    func append(_ candidate: SmartDeleteCandidate, source: SmartDeleteDetectionSource) {
        events.append((candidate, source))
    }
}

private actor OrderLog {
    private(set) var steps: [String] = []
    func record(_ step: String) { steps.append(step) }
}

private actor MockOrderedUserTrashRemover: TrashRemoving {
    let log: OrderLog
    init(log: OrderLog) { self.log = log }

    func moveToTrash(items: [RelatedFile], allowlist: UninstallPathAllowlist) async -> TrashRemovalResult {
        await log.record("user:\(items.count)")
        var trashed: [String] = []
        var skipped: [TrashSkippedItem] = []
        var results: [TrashItemResult] = []
        var freed: Int64 = 0
        for item in items {
            if let reason = LiveTrashRemover.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                results.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: false, outcome: .skipped(reason), sizeBytes: item.sizeBytes))
            } else {
                trashed.append(item.path)
                freed += item.sizeBytes
                results.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: false, outcome: .trashed, sizeBytes: item.sizeBytes))
            }
        }
        return TrashRemovalResult(trashedPaths: trashed, skipped: skipped, itemResults: results, freedBytes: freed)
    }
}

private actor MockOrderedAdminTrashRemover: AdminTrashRemoving {
    let log: OrderLog
    let simulateUserCancel: Bool
    private(set) var invocationCount = 0

    init(log: OrderLog, simulateUserCancel: Bool = false) {
        self.log = log
        self.simulateUserCancel = simulateUserCancel
    }

    func moveToTrashWithAdminAuthorization(items: [RelatedFile], allowlist: UninstallPathAllowlist) async -> TrashRemovalResult {
        invocationCount += 1
        await log.record("admin:\(items.count)")
        var trashed: [String] = []
        var skipped: [TrashSkippedItem] = []
        var results: [TrashItemResult] = []
        var freed: Int64 = 0

        for item in items {
            if let reason = LiveAdminTrashRemover.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                results.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .skipped(reason), sizeBytes: item.sizeBytes))
                continue
            }
            if simulateUserCancel {
                skipped.append(TrashSkippedItem(path: item.path, reason: "已取消管理员授权"))
                results.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .cancelled, sizeBytes: item.sizeBytes))
            } else {
                trashed.append(item.path)
                freed += item.sizeBytes
                results.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: true, outcome: .trashed, sizeBytes: item.sizeBytes))
            }
        }

        return TrashRemovalResult(
            trashedPaths: trashed,
            skipped: skipped,
            itemResults: results,
            freedBytes: freed,
            wasAdminCancelled: simulateUserCancel
        )
    }
}

// MARK: - Stage p5 Unit Tests

final class SmartDeleteAndAdminTests: XCTestCase {
    private var tempRoot: URL!
    private var fakeHome: URL!
    private var fakeAppsDir: URL!
    private var fakeTrashDir: URL!
    private var allowlist: UninstallPathAllowlist!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoleCoreP5Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
        fakeHome = base.appendingPathComponent("Users/tester", isDirectory: true)
        fakeAppsDir = base.appendingPathComponent("Applications", isDirectory: true)
        fakeTrashDir = fakeHome.appendingPathComponent(".Trash", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeAppsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeTrashDir, withIntermediateDirectories: true)
        allowlist = UninstallPathAllowlist(homeDirectory: fakeHome.path, rootPrefix: tempRoot.path)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    @discardableResult
    private func createFakeApp(
        in directory: URL,
        folderName: String,
        bundleID: String,
        displayName: String,
        executable: String
    ) throws -> URL {
        let appURL = directory.appendingPathComponent(folderName, isDirectory: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dict: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": displayName,
            "CFBundleName": displayName,
            "CFBundleExecutable": executable,
            "CFBundleShortVersionString": "1.0.0",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plistURL)
        return appURL
    }

    @discardableResult
    private func createLeftover(_ relPath: String) throws -> URL {
        let url = fakeHome.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("leftover-data".utf8).write(to: url)
        return url
    }

    // MARK: - Part A: SmartDelete Watcher Tests (isolated temp dirs, never touching real ~/.Trash)

    func testSmartDeleteTrashUnreadableDegradesToSnapshotFallbackAndDetectsDisappearedApp() async throws {
        let appURL = try createFakeApp(
            in: fakeAppsDir,
            folderName: "VectorPad.app",
            bundleID: "com.acme.vectorpad",
            displayName: "VectorPad",
            executable: "VectorPad"
        )
        let pref = try createLeftover("Library/Preferences/com.acme.vectorpad.plist")
        let cache = try createLeftover("Library/Caches/com.acme.vectorpad/blob.dat")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let mockFS = MockUnreadableTrashFS(deniedDirectory: fakeTrashDir.path)
        let recorder = RecordedEvents()

        let engine = SmartDeleteWatcherEngine(
            trashDirectory: fakeTrashDir.path,
            watchedAppDirectories: [fakeAppsDir.path],
            scanner: scanner,
            fileSystem: mockFS,
            allowlist: allowlist,
            debounceInterval: 0.05
        )
        await engine.setHandlers { candidate, source in
            await recorder.append(candidate, source: source)
        }

        let status = await engine.start()
        XCTAssertEqual(status.mode, .snapshotFallbackNoFDA)
        XCTAssertTrue(status.trashAccessDenied)
        XCTAssertEqual(status.snapshottedAppCount, 1)

        // Simulate user removing VectorPad.app from watched dir
        try FileManager.default.removeItem(at: appURL)
        await engine.evaluateChangesNow()
        await engine.stop()

        let events = await recorder.events
        XCTAssertEqual(events.count, 1)
        let first = try XCTUnwrap(events.first)
        XCTAssertEqual(first.1, .appDisappeared)
        XCTAssertEqual(first.0.report.app.bundleIdentifier, "com.acme.vectorpad")
        let foundPaths = Set(first.0.report.relatedFiles.map(\.path))
        XCTAssertTrue(foundPaths.contains(pref.path))
        XCTAssertTrue(foundPaths.contains(cache.deletingLastPathComponent().path))
        XCTAssertFalse(foundPaths.contains(appURL.path))
    }

    func testSmartDeleteIgnoresOwnRemovalsAndPerBundleIgnoreListAndProtectedApps() async throws {
        let ownApp = try createFakeApp(in: fakeAppsDir, folderName: "OwnRemoved.app", bundleID: "com.acme.ownremoved", displayName: "OwnRemoved", executable: "OwnRemoved")
        _ = try createLeftover("Library/Preferences/com.acme.ownremoved.plist")

        let ignoredApp = try createFakeApp(in: fakeAppsDir, folderName: "IgnoredTool.app", bundleID: "com.acme.ignoredtool", displayName: "IgnoredTool", executable: "IgnoredTool")
        _ = try createLeftover("Library/Preferences/com.acme.ignoredtool.plist")

        let appleApp = try createFakeApp(in: fakeAppsDir, folderName: "AppleProtected.app", bundleID: "com.apple.ProtectedSample", displayName: "AppleProtected", executable: "AppleProtected")
        _ = try createLeftover("Library/Preferences/com.apple.ProtectedSample.plist")

        let normalApp = try createFakeApp(in: fakeAppsDir, folderName: "NormalEditor.app", bundleID: "com.acme.normaleditor", displayName: "NormalEditor", executable: "NormalEditor")
        _ = try createLeftover("Library/Preferences/com.acme.normaleditor.plist")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let mockFS = MockUnreadableTrashFS(deniedDirectory: fakeTrashDir.path)
        let recorder = RecordedEvents()

        let engine = SmartDeleteWatcherEngine(
            trashDirectory: fakeTrashDir.path,
            watchedAppDirectories: [fakeAppsDir.path],
            scanner: scanner,
            fileSystem: mockFS,
            allowlist: allowlist,
            debounceInterval: 0.05,
            ignoredBundleIDs: ["com.acme.ignoredtool"]
        )
        await engine.setHandlers { candidate, source in
            await recorder.append(candidate, source: source)
        }
        _ = await engine.start()

        await engine.recordOwnRemoval(path: ownApp.path, bundleID: "com.acme.ownremoved")

        try FileManager.default.removeItem(at: ownApp)
        try FileManager.default.removeItem(at: ignoredApp)
        try FileManager.default.removeItem(at: appleApp)
        try FileManager.default.removeItem(at: normalApp)

        await engine.evaluateChangesNow()
        await engine.stop()

        let events = await recorder.events
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(events.first?.0.report.app.bundleIdentifier, "com.acme.normaleditor")
    }

    func testSmartDeleteDebounceCoalescesRapidEvents() async throws {
        let appURL = try createFakeApp(
            in: fakeAppsDir,
            folderName: "BurstNotes.app",
            bundleID: "com.acme.burstnotes",
            displayName: "BurstNotes",
            executable: "BurstNotes"
        )
        _ = try createLeftover("Library/Preferences/com.acme.burstnotes.plist")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let mockFS = MockUnreadableTrashFS(deniedDirectory: fakeTrashDir.path)
        let recorder = RecordedEvents()

        let engine = SmartDeleteWatcherEngine(
            trashDirectory: fakeTrashDir.path,
            watchedAppDirectories: [fakeAppsDir.path],
            scanner: scanner,
            fileSystem: mockFS,
            allowlist: allowlist,
            debounceInterval: 0.08
        )
        await engine.setHandlers { candidate, source in
            await recorder.append(candidate, source: source)
        }
        _ = await engine.start()

        try FileManager.default.removeItem(at: appURL)
        for _ in 0..<5 {
            await engine.scheduleDebouncedScan()
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        await engine.stop()

        let events = await recorder.events
        XCTAssertEqual(events.count, 1, "Rapid debounced triggers must emit only one SmartDelete notification")
    }

    // MARK: - Part B: Admin-Authorized Trash & Coordinator Tests

    func testAdminTrashPreflightRefusesAppleSystemVolumesAndDisallowedPathsEvenIfForced() throws {
        let appleApp = try createFakeApp(
            in: fakeAppsDir,
            folderName: "Safari.app",
            bundleID: "com.apple.Safari",
            displayName: "Safari",
            executable: "Safari"
        )

        let forbiddenItems: [RelatedFile] = [
            RelatedFile(path: appleApp.path, category: .appBundle, sizeBytes: 100, isDirectory: true, matchReason: .primaryBundle, needsAdmin: true, isProtected: false),
            RelatedFile(path: tempRoot.appendingPathComponent("System/Applications/Calculator.app").path, category: .appBundle, sizeBytes: 100, isDirectory: true, matchReason: .primaryBundle, needsAdmin: true, isProtected: false),
            RelatedFile(path: "/Volumes/USB/ThirdParty.app", category: .appBundle, sizeBytes: 100, isDirectory: true, matchReason: .primaryBundle, needsAdmin: true, isProtected: false),
            RelatedFile(path: fakeHome.appendingPathComponent("Documents/Secret.pdf").path, category: .applicationSupport, sizeBytes: 100, isDirectory: false, matchReason: .appName("Secret"), needsAdmin: true, isProtected: false),
            RelatedFile(path: tempRoot.appendingPathComponent("Library/LaunchDaemons/com.apple.something.plist").path, category: .launchAgents, sizeBytes: 100, isDirectory: false, matchReason: .bundleIdentifier("com.apple.something"), needsAdmin: true, isProtected: false),
            RelatedFile(path: fakeAppsDir.appendingPathComponent("NotABundle.txt").path, category: .appBundle, sizeBytes: 100, isDirectory: false, matchReason: .primaryBundle, needsAdmin: true, isProtected: false),
        ]

        for item in forbiddenItems {
            XCTAssertNotNil(
                LiveAdminTrashRemover.preflightRefusalReason(for: item, allowlist: allowlist),
                "Expected admin preflight guard to reject: \(item.path)"
            )
        }

        // Valid third-party `.app` in `/Applications` and `/Library/LaunchDaemons` ARE allowed
        let validApp = try createFakeApp(
            in: fakeAppsDir,
            folderName: "ThirdPartyTool.app",
            bundleID: "com.acme.thirdpartytool",
            displayName: "ThirdPartyTool",
            executable: "ThirdPartyTool"
        )
        let validDaemon = tempRoot.appendingPathComponent("Library/LaunchDaemons/com.acme.thirdpartytool.plist")
        XCTAssertNil(LiveAdminTrashRemover.preflightRefusalReason(
            for: RelatedFile(path: validApp.path, category: .appBundle, sizeBytes: 100, isDirectory: true, matchReason: .primaryBundle, needsAdmin: true),
            allowlist: allowlist
        ))
        XCTAssertNil(LiveAdminTrashRemover.preflightRefusalReason(
            for: RelatedFile(path: validDaemon.path, category: .launchAgents, sizeBytes: 100, isDirectory: false, matchReason: .bundleIdentifier("com.acme.thirdpartytool"), needsAdmin: true),
            allowlist: allowlist
        ))
    }

    func testCompositeTrashCoordinatorExecutesUserFirstThenAdminAndMapsCancellation() async throws {
        let userPref = try createLeftover("Library/Preferences/com.acme.combo.plist")
        let adminDaemonPath = tempRoot.appendingPathComponent("Library/LaunchDaemons/com.acme.combo.plist").path

        let userFile = RelatedFile(path: userPref.path, category: .preferences, sizeBytes: 256, isDirectory: false, matchReason: .bundleIdentifier("com.acme.combo"), needsAdmin: false)
        let adminFile = RelatedFile(path: adminDaemonPath, category: .launchAgents, sizeBytes: 512, isDirectory: false, matchReason: .bundleIdentifier("com.acme.combo"), needsAdmin: true)

        // Admin items are selectable when user checks them, but NEVER checked by default
        XCTAssertTrue(adminFile.isSelectable)
        XCTAssertFalse(adminFile.isSelectedByDefault)
        XCTAssertTrue(userFile.isSelectedByDefault)

        // 1. Both succeed, verifying execution order: user first, then admin
        let orderLog = OrderLog()
        let userMock = MockOrderedUserTrashRemover(log: orderLog)
        let adminMock = MockOrderedAdminTrashRemover(log: orderLog, simulateUserCancel: false)
        let coordinator = CompositeTrashCoordinator(userRemover: userMock, adminRemover: adminMock)

        let okResult = await coordinator.moveToTrash(items: [adminFile, userFile], allowlist: allowlist)
        let steps = await orderLog.steps
        XCTAssertEqual(steps, ["user:1", "admin:1"])
        XCTAssertEqual(okResult.trashedPaths.count, 2)
        XCTAssertEqual(okResult.freedBytes, 768)
        XCTAssertFalse(okResult.wasAdminCancelled)

        // 2. User cancels admin authentication prompt -> mapped to .cancelled, NOT retried
        let cancelLog = OrderLog()
        let cancelUserMock = MockOrderedUserTrashRemover(log: cancelLog)
        let cancelAdminMock = MockOrderedAdminTrashRemover(log: cancelLog, simulateUserCancel: true)
        let cancelCoordinator = CompositeTrashCoordinator(userRemover: cancelUserMock, adminRemover: cancelAdminMock)

        let cancelResult = await cancelCoordinator.moveToTrash(items: [userFile, adminFile], allowlist: allowlist)
        let adminCalls = await cancelAdminMock.invocationCount
        XCTAssertEqual(adminCalls, 1, "Cancelled admin prompt must never be retried automatically")
        XCTAssertTrue(cancelResult.wasAdminCancelled)
        XCTAssertEqual(cancelResult.trashedPaths, [userPref.path])
        XCTAssertEqual(cancelResult.cancelledCount, 1)
    }

    func testConfirmationRequestAdminNoticeAppearsOnlyWhenAdminItemsSelected() {
        let userOnly = DestructiveConfirmationRequest(
            title: "确认移至废纸篓？",
            subtitle: "仅用户可写项",
            commandDisplay: "Trash",
            arguments: [],
            estimatedBytes: 1024,
            estimatedDisplay: "1 KB",
            categories: ["~/Library/Preferences/com.acme.demo.plist"],
            deletionBehavior: .trash,
            confirmButtonLabel: "移至废纸篓（1 项）",
            adminAuthorizedCount: 0
        )
        XCTAssertNil(userOnly.adminAuthorizationNotice)

        let withAdmin = DestructiveConfirmationRequest(
            title: "确认移至废纸篓？",
            subtitle: "含管理员授权项",
            commandDisplay: "Trash",
            arguments: [],
            estimatedBytes: 2048,
            estimatedDisplay: "2 KB",
            categories: ["/Applications/Demo.app", "/Library/LaunchDaemons/com.acme.demo.plist"],
            deletionBehavior: .trash,
            confirmButtonLabel: "移至废纸篓（2 项）",
            adminAuthorizedCount: 2
        )
        XCTAssertEqual(
            withAdmin.adminAuthorizationNotice,
            "其中 2 项需要管理员授权，确认后系统会弹出密码输入框（MoleGUI 不会读取或保存你的密码）。"
        )
    }

    // MARK: - Part C: Confirm-Hook Timeout & DEBUG Guards

    func testDebugConfirmTimeoutConstantOverrideAndDummyGuards() {
        XCTAssertEqual(DebugHookConfig.defaultConfirmTimeoutSeconds, 900.0)
        XCTAssertEqual(DebugHookConfig.parseConfirmTimeout(arguments: ["MoleGUI"]), 900.0)
        XCTAssertEqual(DebugHookConfig.parseConfirmTimeout(arguments: ["MoleGUI", "-MoleGUIConfirmTimeout", "420"]), 420.0)
        XCTAssertEqual(DebugHookConfig.parseConfirmTimeout(arguments: ["MoleGUI", "-MoleGUIConfirmTimeout", "invalid"]), 900.0)

        // Extra watch dir must be strictly under ~/Scratch/
        let scratchDir = fakeHome.appendingPathComponent("Scratch/MoleGUI-p5-fixtures").path
        XCTAssertEqual(
            DebugHookConfig.validatedExtraWatchDirectory(scratchDir, homeDirectory: fakeHome.path),
            scratchDir
        )
        XCTAssertNil(DebugHookConfig.validatedExtraWatchDirectory("/Applications", homeDirectory: fakeHome.path))
        XCTAssertNil(DebugHookConfig.validatedExtraWatchDirectory(fakeHome.appendingPathComponent("Scratch/../Desktop").path, homeDirectory: fakeHome.path))

        // Auto-confirm guard accepts ONLY dummy p5 fixture paths
        let dummyPaths = [
            fakeHome.appendingPathComponent("Library/Preferences/com.wszf.dummy.molegui-p5.plist").path,
            fakeHome.appendingPathComponent("Library/Application Support/Dummy P5").path,
            fakeHome.appendingPathComponent("Library/Caches/com.wszf.dummy.molegui-p5").path,
        ]
        XCTAssertTrue(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: dummyPaths, homeDirectory: fakeHome.path))
        XCTAssertFalse(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: [], homeDirectory: fakeHome.path))
        XCTAssertFalse(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(
            paths: dummyPaths + [fakeHome.appendingPathComponent("Library/Preferences/com.real.app.plist").path],
            homeDirectory: fakeHome.path
        ))

        // AppleScript escaping safety
        XCTAssertEqual(
            LiveAdminTrashRemover.escapeForAppleScriptString(#"/Applications/My "Quoted" \App.app"#),
            #"/Applications/My \"Quoted\" \\App.app"#
        )
    }
}
