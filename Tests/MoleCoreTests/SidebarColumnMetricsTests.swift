import XCTest
@testable import MoleCore

final class SidebarColumnMetricsTests: XCTestCase {
    func testClampedWidthRaisesNarrowAndCapsWideValues() {
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(148), 212)
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(0), 212)
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(-10), 212)
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(.nan), 226)
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(234), 234)
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(226), 226)
        XCTAssertEqual(SidebarColumnMetrics.clampedWidth(400), 256)
    }

    func testSanitizedSplitViewFramesRewritesTooNarrowSidebarOnly() {
        let frames = [
            "0.000000, 0.000000, 148.000000, 760.000000, NO, NO",
            "0.000000, 0.000000, 1180.000000, 760.000000, NO, NO",
        ]
        let rewritten = SidebarColumnMetrics.sanitizedSplitViewFrames(frames)
        XCTAssertEqual(rewritten?[0], "0.000000, 0.000000, 212.000000, 760.000000, NO, NO")
        XCTAssertEqual(rewritten?[1], frames[1])
    }

    func testSanitizedSplitViewFramesLeavesValidSidebarUnchanged() {
        let frames = [
            "0.000000, 0.000000, 234.000000, 760.000000, NO, NO",
            "0.000000, 0.000000, 1180.000000, 760.000000, NO, NO",
        ]
        XCTAssertNil(SidebarColumnMetrics.sanitizedSplitViewFrames(frames))
    }

    func testSanitizePersistedFramesInIsolatedDomain() {
        let suite = "com.wszf.MoleGUI.sidebar-metrics-test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer {
            defaults.removePersistentDomain(forName: suite)
            UserDefaults.standard.removePersistentDomain(forName: suite)
        }

        let narrowKey = "NSSplitView Subview Frames SwiftUI.ModifiedContent<MoleGUI.MainWindowView>-1-AppWindow-1, SidebarNavigationSplitView"
        let validKey = "NSSplitView Subview Frames OtherView, SidebarNavigationSplitView"
        let unrelatedKey = "NSWindow Frame something"

        defaults.set([
            "0.000000, 0.000000, 148.000000, 760.000000, NO, NO",
            "0.000000, 0.000000, 1180.000000, 760.000000, NO, NO",
        ], forKey: narrowKey)
        defaults.set([
            "0.000000, 0.000000, 234.000000, 760.000000, NO, NO",
        ], forKey: validKey)
        defaults.set("keep-me", forKey: unrelatedKey)
        defaults.synchronize()

        let changed = SidebarColumnMetrics.sanitizePersistedFrames(in: defaults, persistentDomain: suite)
        XCTAssertEqual(changed, 1)

        let rewritten = defaults.stringArray(forKey: narrowKey)
        XCTAssertEqual(rewritten?.first, "0.000000, 0.000000, 212.000000, 760.000000, NO, NO")
        XCTAssertEqual(defaults.stringArray(forKey: validKey)?.first, "0.000000, 0.000000, 234.000000, 760.000000, NO, NO")
        XCTAssertEqual(defaults.string(forKey: unrelatedKey), "keep-me")
        XCTAssertTrue(SidebarColumnMetrics.isSidebarSplitViewDefaultsKey(narrowKey))
        XCTAssertFalse(SidebarColumnMetrics.isSidebarSplitViewDefaultsKey(unrelatedKey))
    }

    func testSidebarHeaderTopPaddingRespectsTitlebarHeightAndSafeArea() {
        // When SwiftUI already applied the full 32pt titlebar safe area, only the breathing gap (10pt) is added.
        XCTAssertEqual(
            SidebarColumnMetrics.sidebarHeaderTopPadding(windowTitlebarHeight: 32, appliedTopSafeArea: 32),
            10,
            accuracy: 0.01
        )
        // When SwiftUI applied 0 safe area, full titlebar clearance + gap is reserved so logo stays below traffic lights.
        XCTAssertEqual(
            SidebarColumnMetrics.sidebarHeaderTopPadding(windowTitlebarHeight: 32, appliedTopSafeArea: 0),
            42,
            accuracy: 0.01
        )
        // When titlebar is 28pt (macOS 14/15) and applied safe area is partial (12pt), reserve the remainder + gap.
        XCTAssertEqual(
            SidebarColumnMetrics.sidebarHeaderTopPadding(windowTitlebarHeight: 28, appliedTopSafeArea: 12),
            26,
            accuracy: 0.01
        )
        // Non-finite or zero windowTitlebarHeight falls back safely to defaultTitlebarHeight.
        XCTAssertEqual(
            SidebarColumnMetrics.sidebarHeaderTopPadding(windowTitlebarHeight: .nan, appliedTopSafeArea: 0),
            SidebarColumnMetrics.defaultTitlebarHeight + SidebarColumnMetrics.headerGapBelowTitlebar,
            accuracy: 0.01
        )
    }
}
