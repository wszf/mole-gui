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
}
