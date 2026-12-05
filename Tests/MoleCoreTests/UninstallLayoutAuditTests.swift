import Foundation
import XCTest
@testable import MoleCore

final class UninstallLayoutAuditTests: XCTestCase {
    func testUninstallInspectorModeTransitionsHighlightAndScrollResetTokens() {
        let appID = "/Applications/Demo.app"
        let nextAppID = "/Applications/Next.app"
        let t1 = Date(timeIntervalSince1970: 1_700_000_000)
        let t2 = Date(timeIntervalSince1970: 1_700_000_050)
        let resultID = UUID()
        let missingID = UUID()

        let empty = UninstallInspectorMode.resolve(
            showsProgressStage: false,
            showsFullPostTrashResultCard: false,
            postTrashStateID: nil,
            missingNoticeID: nil,
            inspectedAppID: nil,
            scanDate: nil
        )
        XCTAssertEqual(empty, .empty)
        XCTAssertNil(empty.highlightedInventoryAppID)

        let live1 = UninstallInspectorMode.resolve(
            showsProgressStage: false,
            showsFullPostTrashResultCard: false,
            postTrashStateID: nil,
            missingNoticeID: nil,
            inspectedAppID: appID,
            scanDate: t1
        )
        XCTAssertEqual(live1.highlightedInventoryAppID, appID)

        let liveRescan = UninstallInspectorMode.resolve(
            showsProgressStage: false,
            showsFullPostTrashResultCard: false,
            postTrashStateID: nil,
            missingNoticeID: nil,
            inspectedAppID: appID,
            scanDate: t2
        )
        XCTAssertNotEqual(live1.scrollResetToken, liveRescan.scrollResetToken, "Rescan must reset scroll token")

        let liveNext = UninstallInspectorMode.resolve(
            showsProgressStage: false,
            showsFullPostTrashResultCard: false,
            postTrashStateID: nil,
            missingNoticeID: nil,
            inspectedAppID: nextAppID,
            scanDate: t2
        )
        XCTAssertNotEqual(live1.branchIdentity, liveNext.branchIdentity)
        XCTAssertEqual(liveNext.highlightedInventoryAppID, nextAppID)

        let progress = UninstallInspectorMode.resolve(
            showsProgressStage: true,
            showsFullPostTrashResultCard: false,
            postTrashStateID: nil,
            missingNoticeID: nil,
            inspectedAppID: appID,
            scanDate: t1
        )
        XCTAssertEqual(progress.highlightedInventoryAppID, appID)
        XCTAssertNotEqual(progress.branchIdentity, live1.branchIdentity)

        let postTrash = UninstallInspectorMode.resolve(
            showsProgressStage: false,
            showsFullPostTrashResultCard: true,
            postTrashStateID: resultID,
            missingNoticeID: nil,
            inspectedAppID: appID,
            scanDate: nil
        )
        XCTAssertNil(postTrash.highlightedInventoryAppID, "Post-trash result card must not leave a misleading row highlight")
        XCTAssertNotEqual(postTrash.branchIdentity, progress.branchIdentity)
        XCTAssertNotEqual(postTrash.scrollResetToken, live1.scrollResetToken)

        let missing = UninstallInspectorMode.resolve(
            showsProgressStage: false,
            showsFullPostTrashResultCard: false,
            postTrashStateID: nil,
            missingNoticeID: missingID,
            inspectedAppID: appID,
            scanDate: nil
        )
        XCTAssertNil(missing.highlightedInventoryAppID, "Removed/missing app notice must not highlight a ghost row")
        XCTAssertNotEqual(missing.branchIdentity, postTrash.branchIdentity)
    }

    func testCleanAndPurgeScrollTokensDistinguishPreviewProgressAndResultStates() {
        let t1 = Date(timeIntervalSince1970: 1_700_000_100)
        let cleanPreview = OperationPageScrollToken.clean(
            showsProgress: false,
            selectionResultID: nil,
            executionResultID: nil,
            isScanning: false,
            snapshotDate: t1
        )
        let cleanProgress = OperationPageScrollToken.clean(
            showsProgress: true,
            selectionResultID: nil,
            executionResultID: nil,
            isScanning: false,
            snapshotDate: t1
        )
        let cleanSelResult = OperationPageScrollToken.clean(
            showsProgress: false,
            selectionResultID: "2-1024-false-trash",
            executionResultID: nil,
            isScanning: false,
            snapshotDate: t1
        )
        let cleanExecResult = OperationPageScrollToken.clean(
            showsProgress: false,
            selectionResultID: nil,
            executionResultID: "2680000000-248-false",
            isScanning: false,
            snapshotDate: nil
        )
        XCTAssertEqual(Set([cleanPreview, cleanProgress, cleanSelResult, cleanExecResult]).count, 4)

        let purgePreview = OperationPageScrollToken.purge(
            showsProgress: false,
            executionResultID: nil,
            isScanning: false,
            reportItemCount: 3
        )
        let purgeProgress = OperationPageScrollToken.purge(
            showsProgress: true,
            executionResultID: nil,
            isScanning: false,
            reportItemCount: 3
        )
        let purgeResult = OperationPageScrollToken.purge(
            showsProgress: false,
            executionResultID: "4850000000-5-false",
            isScanning: false,
            reportItemCount: 0
        )
        XCTAssertEqual(Set([purgePreview, purgeProgress, purgeResult]).count, 3)
    }

    func testP10DummyFixtureSafetyMarkerAndAutoConfirmGuard() {
        let fakeHome = "/Users/tester"
        let safePaths = [
            "/Users/tester/Scratch/molegui-p10-fixture/Dummy P10 molegui-p10-fixture.app",
            "/Users/tester/Library/Preferences/com.wszf.dummy.molegui-p10.plist",
            "/Users/tester/Library/Application Support/Dummy P10 molegui-p10-fixture",
        ]
        XCTAssertTrue(DebugHookConfig.hasFixtureSafetyMarker("Dummy P10 molegui-p10-fixture.app"))
        XCTAssertTrue(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: safePaths, homeDirectory: fakeHome))

        // Must strictly refuse any real user app (such as Sample App or Example App)
        XCTAssertFalse(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(
            paths: safePaths + ["/Applications/Sample App.app"],
            homeDirectory: fakeHome
        ))
        XCTAssertFalse(DebugHookConfig.isAutoConfirmSafeForDummyFixtures(
            paths: ["/Applications/Sample App.app"],
            homeDirectory: fakeHome
        ))
    }

    func testLayoutAndScrollResetStructuralInvariantsInViewSources() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()

        let mainWindowSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/MainWindowView.swift"),
            encoding: .utf8
        )
        let uninstallSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/UninstallView.swift"),
            encoding: .utf8
        )
        let componentsSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/DesignSystem/Components.swift"),
            encoding: .utf8
        )
        let cleanSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/CleanView.swift"),
            encoding: .utf8
        )
        let purgeSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/PurgeView.swift"),
            encoding: .utf8
        )

        // 1. MainWindowView must bound both split-view columns so no child min-height spike can shift the window
        XCTAssertTrue(mainWindowSrc.contains("GeometryReader"))
        XCTAssertTrue(mainWindowSrc.contains("minHeight: 0, maxHeight: .infinity"))
        XCTAssertTrue(mainWindowSrc.contains(".toolbar(removing: .sidebarToggle)"))
        XCTAssertTrue(mainWindowSrc.contains("WindowChromeStabilizer"))

        // 2. UninstallView must never use `.fixedSize(horizontal: false, vertical: true)` (zero-width minHeight explosion trigger)
        XCTAssertFalse(
            uninstallSrc.contains(".fixedSize(horizontal: false, vertical: true)"),
            "UninstallView must not use .fixedSize(horizontal: false, vertical: true) outside ScrollViews"
        )
        XCTAssertTrue(uninstallSrc.contains("MoleScrollContainer(resetID:"))
        XCTAssertTrue(uninstallSrc.contains("UninstallInspectorMode.resolve("))

        // Verify UninstallView pins PageHeaderView before the first MoleScrollContainer (no outer page scroller)
        let uninstallHeaderIdx = try XCTUnwrap(uninstallSrc.range(of: "PageHeaderView(")?.lowerBound)
        let uninstallFirstScrollIdx = try XCTUnwrap(uninstallSrc.range(of: "MoleScrollContainer(")?.lowerBound)
        XCTAssertLessThan(uninstallHeaderIdx, uninstallFirstScrollIdx, "UninstallView PageHeaderView must stay pinned outside MoleScrollContainer")

        // 3. MoleScrollContainer must support ScrollViewReader reset while keeping static snapshot mode
        XCTAssertTrue(componentsSrc.contains("ScrollViewReader"))
        XCTAssertTrue(componentsSrc.contains("proxy.scrollTo("))
        XCTAssertTrue(componentsSrc.contains("moleStaticSnapshotMode"))

        // 4. CleanView and PurgeView must pin PageHeaderView outside MoleScrollContainer and pass resetID
        let cleanHeaderIdx = try XCTUnwrap(cleanSrc.range(of: "PageHeaderView(")?.lowerBound)
        let cleanScrollIdx = try XCTUnwrap(cleanSrc.range(of: "MoleScrollContainer(resetID:")?.lowerBound)
        XCTAssertLessThan(cleanHeaderIdx, cleanScrollIdx, "CleanView PageHeaderView must stay pinned outside MoleScrollContainer")

        let purgeHeaderIdx = try XCTUnwrap(purgeSrc.range(of: "PageHeaderView(")?.lowerBound)
        let purgeScrollIdx = try XCTUnwrap(purgeSrc.range(of: "MoleScrollContainer(resetID:")?.lowerBound)
        XCTAssertLessThan(purgeHeaderIdx, purgeScrollIdx, "PurgeView PageHeaderView must stay pinned outside MoleScrollContainer")

        // 5. Stage p11: Traffic-light buttons must never be hidden by `.toolbar(.hidden, for: .windowToolbar)`
        //    and live layout invariants must assert standardWindowButton visibility + hitTest non-occlusion.
        XCTAssertFalse(
            mainWindowSrc.contains(".toolbar(.hidden, for: .windowToolbar)"),
            "Hiding .windowToolbar hides NSTitlebarContainerView and breaks window close/minimize/zoom buttons"
        )
        XCTAssertTrue(mainWindowSrc.contains("standardWindowButton("))
        XCTAssertTrue(mainWindowSrc.contains("sidebarHeaderTopPadding("))
        let appSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/App/MoleGUIApp.swift"),
            encoding: .utf8
        )
        XCTAssertTrue(appSrc.contains("standardWindowButton(btnType)"))
        XCTAssertTrue(appSrc.contains("isHiddenOrHasHiddenAncestor"))
        XCTAssertTrue(appSrc.contains("tf.hitTest("))
    }
}
