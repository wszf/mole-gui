import Foundation
import XCTest
@testable import MoleCore

// MARK: - Synthetic Temp-Trash Test Doubles (Never touches real ~/.Trash)

private actor TempDirTrashRemover: TrashRemoving {
    let fakeTrashDir: URL
    let failPaths: Set<String>

    init(fakeTrashDir: URL, failPaths: Set<String> = []) {
        self.fakeTrashDir = fakeTrashDir
        self.failPaths = failPaths
    }

    func moveToTrash(items: [RelatedFile], allowlist: UninstallPathAllowlist) async -> TrashRemovalResult {
        let fm = FileManager.default
        var trashedPaths: [String] = []
        var trashedRecords: [TrashedItemRecord] = []
        var skipped: [TrashSkippedItem] = []
        var itemResults: [TrashItemResult] = []
        var freed: Int64 = 0

        for item in items {
            if let refusal = LiveTrashRemover.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: refusal))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .skipped(refusal), sizeBytes: item.sizeBytes))
                continue
            }
            if failPaths.contains(item.path) {
                let reason = "模拟权限或占用失败"
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .failed(reason), sizeBytes: item.sizeBytes))
                continue
            }

            let dest = fakeTrashDir.appendingPathComponent("\(UUID().uuidString)-\(item.name)")
            do {
                try fm.moveItem(atPath: item.path, toPath: dest.path)
                trashedPaths.append(item.path)
                trashedRecords.append(
                    TrashedItemRecord(
                        originalPath: item.path,
                        trashPath: dest.path,
                        name: item.name,
                        sizeBytes: item.sizeBytes,
                        category: item.category,
                        needsAdmin: item.needsAdmin
                    )
                )
                freed += item.sizeBytes
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .trashed, sizeBytes: item.sizeBytes))
            } catch {
                let reason = error.localizedDescription
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .failed(reason), sizeBytes: item.sizeBytes))
            }
        }

        return TrashRemovalResult(
            trashedPaths: trashedPaths,
            trashedRecords: trashedRecords,
            skipped: skipped,
            itemResults: itemResults,
            freedBytes: freed
        )
    }
}

// MARK: - Stage p6 Post-Cleanup / Post-Trash Flow Tests

final class PostCleanupFlowTests: XCTestCase {
    private var tempRoot: URL!
    private var fakeHome: URL!
    private var fakeAppsDir: URL!
    private var fakeTrashDir: URL!
    private var allowlist: UninstallPathAllowlist!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoleCoreP6Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
        fakeHome = base.appendingPathComponent("Users/tester", isDirectory: true)
        fakeAppsDir = base.appendingPathComponent("Applications", isDirectory: true)
        fakeTrashDir = base.appendingPathComponent("SyntheticTrash", isDirectory: true)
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
    private func createFakeApp(name: String, bundleID: String) throws -> URL {
        let appURL = fakeAppsDir.appendingPathComponent("\(name).app", isDirectory: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dict: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": name,
            "CFBundleName": name,
            "CFBundleExecutable": name.replacingOccurrences(of: " ", with: ""),
            "CFBundleShortVersionString": "1.0.0",
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plistURL)
        return appURL
    }

    @discardableResult
    private func createLeftover(_ relPath: String, content: String = "dummy-p6") throws -> URL {
        let url = fakeHome.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    // MARK: - 1. Reported Example App Bug: Refresh on Missing Bundle Never Produces Blank 0 B Live Detail

    func testRescanOnMissingBundleEntersRemovedOrPreservesPostTrashStateNeverProducesBlankLiveReport() async throws {
        let appURL = try createFakeApp(name: "SwitchMock", bundleID: "com.mock.switchapp")
        let prefURL = try createLeftover("Library/Preferences/com.mock.switchapp.plist")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let inspected = await scanner.inspectBundle(at: appURL)
        let app = try XCTUnwrap(inspected)
        let initialReport = await scanner.scanRelatedFiles(for: app)
        XCTAssertEqual(initialReport.relatedFiles.count, 2)

        // Move both items into synthetic temp trash
        let remover = TempDirTrashRemover(fakeTrashDir: fakeTrashDir)
        let trashResult = await remover.moveToTrash(items: initialReport.relatedFiles, allowlist: allowlist)
        XCTAssertEqual(trashResult.trashedPaths.count, 2)
        XCTAssertFalse(UninstallPostActionHelper.isAppBundlePresent(app))

        // Case A: User clicks ↻ when a post-trash state exists -> must preserve result card, NOT reset to live 0 B report!
        let existingPostTrash = UninstallPostTrashState(app: app, result: trashResult, bundleWasRemoved: true)
        let decisionWithHistory = await UninstallPostActionHelper.evaluateRescan(
            for: app,
            previousPostTrash: existingPostTrash,
            scanner: scanner
        )
        switch decisionWithHistory {
        case .alreadyRemovedWithTrashResult(let preserved):
            XCTAssertEqual(preserved.result.trashedPaths.count, 2)
            XCTAssertTrue(preserved.bundleWasRemoved)
            XCTAssertEqual(preserved.app.id, app.id)
        case .activeReport:
            XCTFail("Rescanning a deleted app must NEVER return a live activeReport with 0 B!")
        case .missingBundle:
            XCTFail("Expected existing post-trash result to be preserved instead of discarded")
        }

        // Case B: User clicks ↻ when app was deleted externally (no prior post-trash state) -> enters `.missingBundle`
        let decisionExternalDelete = await UninstallPostActionHelper.evaluateRescan(
            for: app,
            previousPostTrash: nil,
            scanner: scanner
        )
        switch decisionExternalDelete {
        case .missingBundle(let notice):
            XCTAssertEqual(notice.app.id, app.id)
            XCTAssertFalse(FileManager.default.fileExists(atPath: prefURL.path))
        case .activeReport:
            XCTFail("Rescanning an externally deleted app must NEVER return a live activeReport!")
        case .alreadyRemovedWithTrashResult:
            XCTFail("No prior trash result existed")
        }
    }

    // MARK: - 2. Recorded Trash URLs, Inventory Removal, Next Selection, and Safe Undo

    func testMockTrashRecordsDestinationURLsRemovesFromInventorySelectsNextAndUndoRestoresOnlyRecordedItems() async throws {
        let appAURL = try createFakeApp(name: "AlphaTool", bundleID: "com.mock.alphatool")
        let appBURL = try createFakeApp(name: "BetaTool", bundleID: "com.mock.betatool")
        let appCURL = try createFakeApp(name: "GammaTool", bundleID: "com.mock.gammatool")

        let prefB = try createLeftover("Library/Preferences/com.mock.betatool.plist")
        let supportB = try createLeftover("Library/Application Support/BetaTool/data.txt")

        // Pre-existing unrelated file in synthetic Trash that MUST NEVER be touched by undo!
        let preexistingTrash = fakeTrashDir.appendingPathComponent("PreExistingUserTrash.txt")
        try Data("do-not-touch".utf8).write(to: preexistingTrash)

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let inspectedA = await scanner.inspectBundle(at: appAURL)
        let inspectedB = await scanner.inspectBundle(at: appBURL)
        let inspectedC = await scanner.inspectBundle(at: appCURL)
        let appA = try XCTUnwrap(inspectedA)
        let appB = try XCTUnwrap(inspectedB)
        let appC = try XCTUnwrap(inspectedC)
        let ordered = [appA, appB, appC]

        // Removing middle item selects the item after it (GammaTool); removing last selects previous; single item selects nil
        XCTAssertEqual(UninstallPostActionHelper.nextAppAfterRemoving(removedID: appB.id, from: ordered)?.id, appC.id)
        XCTAssertEqual(UninstallPostActionHelper.nextAppAfterRemoving(removedID: appC.id, from: ordered)?.id, appB.id)
        XCTAssertNil(UninstallPostActionHelper.nextAppAfterRemoving(removedID: appA.id, from: [appA]))

        let reportB = await scanner.scanRelatedFiles(for: appB)
        let remover = TempDirTrashRemover(fakeTrashDir: fakeTrashDir)
        let trashResult = await remover.moveToTrash(items: reportB.relatedFiles, allowlist: allowlist)

        XCTAssertEqual(trashResult.trashedRecords.count, 3)
        XCTAssertTrue(trashResult.canUndo)
        XCTAssertTrue(trashResult.canRevealInTrash)
        XCTAssertFalse(FileManager.default.fileExists(atPath: appBURL.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prefB.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: supportB.deletingLastPathComponent().path))

        // Inventory prune removes BetaTool immediately
        let pruned = UninstallPostActionHelper.pruneMissingApps(ordered)
        XCTAssertEqual(pruned.map(\.id), [appA.id, appC.id])

        // Undo restores ONLY BetaTool + its 2 leftovers from recorded trash URLs
        let restorer = LiveTrashRestorer()
        let restoreResult = await restorer.restore(records: trashResult.trashedRecords, allowlist: allowlist)
        XCTAssertTrue(restoreResult.isFullSuccess)
        XCTAssertEqual(restoreResult.restoredPaths.count, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: appBURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: prefB.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: supportB.path))

        // Pre-existing Trash item MUST remain completely untouched
        XCTAssertTrue(FileManager.default.fileExists(atPath: preexistingTrash.path))
    }

    // MARK: - 3. Partial Failure: Bundle Kept in Inventory If Bundle Failed; Remaining Files Preserved

    func testPartialFailureKeepsBundleInInventoryAndFreshRescanDropsAlreadyTrashedLeftover() async throws {
        let appURL = try createFakeApp(name: "PartialMock", bundleID: "com.mock.partialmock")
        let prefURL = try createLeftover("Library/Preferences/com.mock.partialmock.plist")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let inspectedPartial = await scanner.inspectBundle(at: appURL)
        let app = try XCTUnwrap(inspectedPartial)
        let report = await scanner.scanRelatedFiles(for: app)
        XCTAssertEqual(report.relatedFiles.count, 2)

        // Simulate bundle failing to move while preference succeeds
        let remover = TempDirTrashRemover(fakeTrashDir: fakeTrashDir, failPaths: [app.path])
        let result = await remover.moveToTrash(items: report.relatedFiles, allowlist: allowlist)

        XCTAssertTrue(result.hasPartialFailure)
        XCTAssertEqual(result.trashedPaths, [prefURL.path])
        XCTAssertEqual(result.failedCount, 1)
        XCTAssertTrue(UninstallPostActionHelper.isAppBundlePresent(app), "Bundle was not removed so app must remain in inventory")

        // Fresh disk rescan finds ONLY the remaining bundle (no stale pref entry)
        let decision = await UninstallPostActionHelper.evaluateRescan(for: app, previousPostTrash: nil, scanner: scanner)
        if case .activeReport(let fresh) = decision {
            XCTAssertEqual(fresh.relatedFiles.map(\.path), [app.path])
        } else {
            XCTFail("Expected activeReport for still-existing bundle")
        }
    }

    // MARK: - 4. Inventory Refresh Drops Missing Paths

    func testDiscoverApplicationsAndPruneDropsMissingPaths() async throws {
        let keepURL = try createFakeApp(name: "KeepEditor", bundleID: "com.mock.keepeditor")
        let goneURL = try createFakeApp(name: "GoneEditor", bundleID: "com.mock.goneeditor")
        try FileManager.default.removeItem(at: goneURL)

        let moleInventory = [
            UninstallAppItem(name: "KeepEditor", bundleId: "com.mock.keepeditor", source: "Applications", uninstallName: "KeepEditor", path: keepURL.path, sizeDisplay: "10 MB", sizeBytes: 10_000_000),
            UninstallAppItem(name: "GoneEditor", bundleId: "com.mock.goneeditor", source: "Applications", uninstallName: "GoneEditor", path: goneURL.path, sizeDisplay: "5 MB", sizeBytes: 5_000_000),
        ]

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let discovered = await scanner.discoverApplications(moleInventory: moleInventory)
        XCTAssertEqual(discovered.map { $0.name }, ["KeepEditor"])
    }

    // MARK: - 6. Regression Check: Protected Plugin Inspector Must Never Mutate Window Chrome

    func testProtectedPluginViewSourceHasNoToolbarOrNavigationTitleModifiersAndMainWindowSuppressesSidebarToggle() throws {
        // Locate repository root relative to this test file (`Tests/MoleCoreTests/PostCleanupFlowTests.swift`)
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let uninstallViewSrc = try String(contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/UninstallView.swift"), encoding: .utf8)
        let mainWindowSrc = try String(contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/MainWindowView.swift"), encoding: .utf8)

        // UninstallView (including protected banner, running banner, post-trash card, missing-app card) must remain pure in-content UI
        XCTAssertFalse(uninstallViewSrc.contains(".navigationTitle("), "UninstallView must not set .navigationTitle (causes hiddenTitleBar chrome shift)")
        XCTAssertFalse(uninstallViewSrc.contains(".toolbar("), "UninstallView must not declare .toolbar (causes NavigationSplitView toolbar/sidebar-toggle shift)")
        XCTAssertFalse(uninstallViewSrc.contains(".searchable("), "UninstallView must not use .searchable (materializes window toolbar)")

        // MainWindowView must suppress sidebarToggle and toolbar background WITHOUT hiding `.windowToolbar`
        // (hiding `.windowToolbar` sets NSTitlebarContainerView.isHidden = true and hides macOS traffic lights).
        XCTAssertTrue(mainWindowSrc.contains(".toolbar(removing: .sidebarToggle)"))
        XCTAssertTrue(mainWindowSrc.contains(".toolbarBackground(.hidden, for: .windowToolbar)"))
        XCTAssertFalse(
            mainWindowSrc.contains(".toolbar(.hidden, for: .windowToolbar)"),
            "MainWindowView must not use .toolbar(.hidden, for: .windowToolbar) because it hides NSTitlebarContainerView and traffic-light buttons"
        )
        XCTAssertTrue(mainWindowSrc.contains("WindowChromeStabilizer"))
    }

    // MARK: - 5. Clean / Purge Post-Run Result Parsing & Dummy P6 Auto-Confirm Safety Guard

    func testCleanAndPurgeExecutionResultParsingAndDummyP6Guard() {
        let cleanOutput = """
        ➤ User essentials
          ✓ User app cache · 50 items, 314.3MB
          ✗ System cache · permission denied
        Removed: 1.25GB (64 items)
        Free space: 48.9GB
        """
        let cleanResult = CleanDryRunTextParser.parseExecutionResult(cleanOutput, freeSpaceBefore: 47_650_000_000)
        XCTAssertEqual(cleanResult.removedBytes, 1_250_000_000)
        XCTAssertEqual(cleanResult.itemsRemoved, 64)
        XCTAssertEqual(cleanResult.freeSpaceAfterText, "48.9GB")
        XCTAssertEqual(cleanResult.failures.count, 1)

        let purgeOutput = """
        ✓ ~/Projects/demo/build, 450MB
        ✓ ~/Projects/demo/node_modules, 1.2GB
        ✗ ~/Projects/locked/target · permission denied
        Space freed: 1.65GB
        Free space: 50.5GB
        """
        let purgeResult = PurgeDryRunTextParser.parseExecutionResult(purgeOutput, freeSpaceBefore: 48_850_000_000)
        XCTAssertEqual(purgeResult.removedCount, 2)
        XCTAssertEqual(purgeResult.removedBytes, 1_650_000_000)
        XCTAssertEqual(purgeResult.failures.count, 1)
        XCTAssertEqual(purgeResult.freeSpaceAfterText, "50.5GB")

        // Verify Dummy P6 guard accepts Dummy P6 paths and rejects real apps (like Example App)
        let dummyP6Paths = [
            fakeHome.appendingPathComponent("Scratch/MoleGUI-p6-fixtures/Dummy P6.app").path,
            fakeHome.appendingPathComponent("Library/Preferences/com.wszf.dummy.molegui-p6.plist").path,
            fakeHome.appendingPathComponent("Library/Application Support/Dummy P6").path,
        ]
        XCTAssertTrue(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: dummyP6Paths, homeDirectory: fakeHome.path))
        XCTAssertFalse(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(
            paths: dummyP6Paths + ["/Applications/Example App.app"],
            homeDirectory: fakeHome.path
        ))
    }
}
