import CoreGraphics
import Foundation
import MoleCore
import XCTest

final class AnalyzeNavigationTests: XCTestCase {
    // MARK: - 1. Breadcrumb Trail & Parent Target

    func testBreadcrumbTrailAndParentTarget() {
        let fakeHome = "/Users/tester"

        let overview = AnalyzeBreadcrumbBuilder.buildTrail(for: nil, homeDirectory: fakeHome)
        XCTAssertEqual(overview.map(\.title), ["全盘概览"])
        XCTAssertFalse(AnalyzeBreadcrumbBuilder.parentTarget(for: nil, homeDirectory: fakeHome).canAscend)

        let homeTrail = AnalyzeBreadcrumbBuilder.buildTrail(for: fakeHome, homeDirectory: fakeHome)
        XCTAssertEqual(homeTrail.map(\.title), ["全盘概览", "~"])
        XCTAssertEqual(homeTrail.map(\.path), [nil, fakeHome])
        let homeParent = AnalyzeBreadcrumbBuilder.parentTarget(for: fakeHome, homeDirectory: fakeHome)
        XCTAssertTrue(homeParent.canAscend)
        XCTAssertNil(homeParent.targetPath)

        let deepHome = "/Users/tester/Projects/mole-gui/Sources/MoleGUIApp/Views"
        let deepTrail = AnalyzeBreadcrumbBuilder.buildTrail(for: deepHome, homeDirectory: fakeHome)
        XCTAssertEqual(deepTrail.map(\.title), ["全盘概览", "~", "Projects", "mole-gui", "Sources", "MoleGUIApp", "Views"])
        XCTAssertEqual(deepTrail.last?.path, deepHome)
        let deepParent = AnalyzeBreadcrumbBuilder.parentTarget(for: deepHome, homeDirectory: fakeHome)
        XCTAssertTrue(deepParent.canAscend)
        XCTAssertEqual(deepParent.targetPath, "/Users/tester/Projects/mole-gui/Sources/MoleGUIApp")

        let external = "/Volumes/BackupSSD/Media/2026/Raw"
        let extTrail = AnalyzeBreadcrumbBuilder.buildTrail(for: external, homeDirectory: fakeHome)
        XCTAssertEqual(extTrail.map(\.title), ["全盘概览", "/", "Volumes", "BackupSSD", "Media", "2026", "Raw"])
        XCTAssertEqual(extTrail[1].path, "/")
        XCTAssertEqual(extTrail[2].path, "/Volumes")
    }

    // MARK: - 2. Breadcrumb Middle-Collapse

    func testBreadcrumbMiddleCollapse() {
        let fakeHome = "/Users/tester"
        let deep = "/Users/tester/Scratch/molegui-p15-fixture/alpha-workspace/beta-modules/gamma-assets/delta-builds/epsilon-final"
        let crumbs = AnalyzeBreadcrumbBuilder.buildTrail(for: deep, homeDirectory: fakeHome)
        XCTAssertEqual(crumbs.count, 9)

        // Wide enough -> nothing hidden
        let expanded = AnalyzeBreadcrumbBuilder.collapse(crumbs: crumbs, availableWidth: 1600)
        XCTAssertEqual(expanded.root, crumbs.first)
        XCTAssertTrue(expanded.hidden.isEmpty)
        XCTAssertEqual(expanded.tail.count, 8)

        // Medium width -> keeps root + hidden middle + nearest trailing ancestors
        let collapsed = AnalyzeBreadcrumbBuilder.collapse(crumbs: crumbs, availableWidth: 420)
        XCTAssertEqual(collapsed.root, crumbs.first)
        XCTAssertTrue(collapsed.hasHidden)
        XCTAssertEqual(collapsed.tail.last, crumbs.last)
        // Reconstructing [root] + hidden + tail must equal exact original crumbs in order
        let reconstructed = [collapsed.root].compactMap { $0 } + collapsed.hidden + collapsed.tail
        XCTAssertEqual(reconstructed, crumbs)

        // Very narrow / non-finite width -> still preserves root and active leaf safely
        let narrow = AnalyzeBreadcrumbBuilder.collapse(crumbs: crumbs, availableWidth: .nan)
        XCTAssertEqual(narrow.root, crumbs.first)
        XCTAssertEqual(narrow.tail.last, crumbs.last)
    }

    // MARK: - 3. Treemap Camera Zoom & Pan

    func testTreemapCameraZoomPanAndClamping() {
        let viewport = CGSize(width: 800, height: 360)
        var cam = TreemapCameraState()
        XCTAssertEqual(cam.scale, 1.0)
        XCTAssertFalse(cam.isZoomed)
        XCTAssertEqual(cam.percentageText, "100%")

        // Panning at 1.0x stays pinned at zero
        cam.pan(by: CGSize(width: 120, height: -80), in: viewport)
        XCTAssertEqual(cam.offset, .zero)

        // Cmd+= zooms in by 1.5x
        cam.zoomIn(in: viewport)
        XCTAssertEqual(cam.scale, 1.5, accuracy: 0.001)
        XCTAssertTrue(cam.isZoomed)
        XCTAssertEqual(cam.percentageText, "150%")

        // Panning clamps to maxOffset = (1.5 - 1) * width / 2 = (200, 90)
        cam.pan(by: CGSize(width: 999, height: -999), in: viewport)
        XCTAssertEqual(cam.offset.width, 200, accuracy: 0.01)
        XCTAssertEqual(cam.offset.height, -90, accuracy: 0.01)

        // Zoom clamped to maxScale (8.0)
        cam.zoom(to: 99.0, anchor: CGPoint(x: 600, y: 180), in: viewport)
        XCTAssertEqual(cam.scale, TreemapCameraState.maxScale, accuracy: 0.001)
        XCTAssertTrue(cam.offset.width.isFinite && cam.offset.height.isFinite)

        // Cmd+0 resets to 1.0x and zero offset
        cam.reset()
        XCTAssertEqual(cam.scale, 1.0)
        XCTAssertEqual(cam.offset, .zero)

        // Non-finite inputs never produce NaN/Inf
        cam.zoom(to: CGFloat.nan, anchor: CGPoint(x: CGFloat.infinity, y: CGFloat.nan), in: viewport)
        XCTAssertEqual(cam.scale, 1.0)
        XCTAssertEqual(cam.offset, .zero)
    }

    // MARK: - 4. Keyboard Selection Navigation (List & Treemap 2D)

    func testKeyboardSelectionNavigatorInListAndTreemap() {
        let entries = (0 ..< 4).map { idx in
            AnalyzeEntry(
                scanStatus: .complete,
                name: "item-\(idx)",
                path: "/tmp/item-\(idx)",
                size: Int64((4 - idx) * 1000),
                isDir: true
            )
        }

        // List: nil -> down picks first, up picks last
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInList(currentID: nil, direction: .down, entries: entries)?.name, "item-0")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInList(currentID: nil, direction: .up, entries: entries)?.name, "item-3")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInList(currentID: entries[0].id, direction: .down, entries: entries)?.name, "item-1")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInList(currentID: entries[0].id, direction: .up, entries: entries)?.name, "item-0")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInList(currentID: entries[3].id, direction: .down, entries: entries)?.name, "item-3")

        // Treemap 2x2 grid:
        // [0: top-left]    [1: top-right]
        // [2: bottom-left] [3: bottom-right]
        let tiles = [
            TreemapTile(entry: entries[0], rect: CGRect(x: 0, y: 0, width: 200, height: 100), colorIndex: 0, share: 0.25),
            TreemapTile(entry: entries[1], rect: CGRect(x: 200, y: 0, width: 200, height: 100), colorIndex: 1, share: 0.25),
            TreemapTile(entry: entries[2], rect: CGRect(x: 0, y: 100, width: 200, height: 100), colorIndex: 2, share: 0.25),
            TreemapTile(entry: entries[3], rect: CGRect(x: 200, y: 100, width: 200, height: 100), colorIndex: 3, share: 0.25),
        ]

        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInTreemap(currentID: entries[0].id, direction: .right, tiles: tiles)?.name, "item-1")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInTreemap(currentID: entries[0].id, direction: .down, tiles: tiles)?.name, "item-2")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInTreemap(currentID: entries[3].id, direction: .left, tiles: tiles)?.name, "item-2")
        XCTAssertEqual(AnalyzeKeyboardSelectionNavigator.moveInTreemap(currentID: entries[3].id, direction: .up, tiles: tiles)?.name, "item-1")
    }

    // MARK: - 5. 80-Item List Paging & Directory-Wide Filter

    func testList80ItemPagingAndDirectoryWideFilter() {
        var entries: [AnalyzeEntry] = (1 ... 205).map { idx in
            let name = idx == 195 ? "needle-special-archive.tar" : String(format: "file-%03d.dat", idx)
            return AnalyzeEntry(
                scanStatus: .complete,
                name: name,
                path: "/tmp/dir/\(name)",
                size: Int64(300 - idx) * 1024,
                isDir: false
            )
        }
        // Synthetic aggregate entry should be excluded when filtering
        entries.append(
            AnalyzeEntry(
                scanStatus: .complete,
                name: "其他 12 项",
                path: "",
                size: 512,
                isDir: false,
                isAggregate: true
            )
        )

        let page0 = AnalyzeListPagination.paginate(entries: entries, filterQuery: "", pageIndex: 0)
        XCTAssertEqual(page0.pageSize, 80)
        XCTAssertEqual(page0.totalPages, 3)
        XCTAssertEqual(page0.entries.count, 80)
        XCTAssertEqual(page0.displayRangeText, "1–80")
        XCTAssertFalse(page0.canGoPrevious)
        XCTAssertTrue(page0.canGoNext)

        let page1 = AnalyzeListPagination.paginate(entries: entries, filterQuery: "", pageIndex: 1)
        XCTAssertEqual(page1.entries.count, 80)
        XCTAssertEqual(page1.displayRangeText, "81–160")
        XCTAssertTrue(page1.canGoPrevious)
        XCTAssertTrue(page1.canGoNext)

        let page2 = AnalyzeListPagination.paginate(entries: entries, filterQuery: "", pageIndex: 2)
        XCTAssertEqual(page2.entries.count, 46) // 206 - 160
        XCTAssertEqual(page2.displayRangeText, "161–206")
        XCTAssertTrue(page2.canGoPrevious)
        XCTAssertFalse(page2.canGoNext)

        // Out-of-range page index clamps cleanly to last page
        let clamped = AnalyzeListPagination.paginate(entries: entries, filterQuery: "", pageIndex: 99)
        XCTAssertEqual(clamped.pageIndex, 2)

        // Filtering searches ALL 205 entries (reaches item #195 on page 3!) and excludes aggregate buckets
        let filtered = AnalyzeListPagination.paginate(entries: entries, filterQuery: "NEEDLE-SPECIAL", pageIndex: 2)
        XCTAssertTrue(filtered.isFiltered)
        XCTAssertEqual(filtered.pageIndex, 0)
        XCTAssertEqual(filtered.totalMatchingCount, 1)
        XCTAssertEqual(filtered.totalUnfilteredCount, 205)
        XCTAssertEqual(filtered.entries.first?.name, "needle-special-archive.tar")

        let aggFiltered = AnalyzeListPagination.paginate(entries: entries, filterQuery: "其他", pageIndex: 0)
        XCTAssertEqual(aggFiltered.totalMatchingCount, 0)
        XCTAssertEqual(aggFiltered.displayRangeText, "0")
    }

    // MARK: - 6. NativeDiskScanTree.allDirectEntries Uncapped Over 200 Children

    func testNativeScanTreeAllDirectEntriesReturnsAllOver200Items() async throws {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("molegui-p15-test-tree-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        let payload = Data(repeating: 0x41, count: 64)
        for i in 1 ... 215 {
            let fileURL = tempDir.appendingPathComponent(String(format: "entry-%03d.bin", i))
            try payload.write(to: fileURL)
        }

        let scanner = LiveNativeDiskScanner()
        let handle = scanner.startScan(rootPath: tempDir.path, options: NativeDiskScanOptions(workerCount: 2))
        let tree = try await handle.resultTask.value

        let all = try XCTUnwrap(tree.allDirectEntries(at: tempDir.path, mode: .allocated))
        XCTAssertEqual(all.count, 215)
        XCTAssertTrue(all.allSatisfy { !$0.isAggregate })

        // Verify page 3 (80-item paging) reaches entries 161..215
        let page2 = AnalyzeListPagination.paginate(entries: all, filterQuery: "", pageIndex: 2)
        XCTAssertEqual(page2.totalPages, 3)
        XCTAssertEqual(page2.entries.count, 55)
        XCTAssertEqual(page2.displayRangeText, "161–215")
    }

    // MARK: - 7. Last Directory Persistence (UserDefaults)

    func testLastDirectoryPersistenceAndStaleFallback() throws {
        let suiteName = "com.wszf.MoleCoreTests.p15.\(UUID().uuidString)"
        let store = AnalyzeLastDirectoryStore(suiteName: suiteName)
        defer {
            store.clear()
            UserDefaults(suiteName: suiteName)?.removePersistentDomain(forName: suiteName)
        }

        // Unset -> nil (overview)
        XCTAssertNil(store.loadValidDirectory(directoryExists: { _ in true }))

        // Save valid dir -> restored
        store.save("/Users/tester/Projects/")
        XCTAssertEqual(
            store.loadValidDirectory(directoryExists: { $0 == "/Users/tester/Projects" }),
            "/Users/tester/Projects"
        )

        // Missing on disk -> clears and falls back to nil
        XCTAssertNil(store.loadValidDirectory(directoryExists: { _ in false }))
        XCTAssertNil(store.loadValidDirectory(directoryExists: { _ in true }))

        // Saving nil records overview sentinel
        store.save("/Users/tester/Downloads")
        store.save(nil)
        XCTAssertNil(store.loadValidDirectory(directoryExists: { _ in true }))
    }
}
