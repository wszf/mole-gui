import Foundation
import XCTest
@testable import MoleCore

final class CleanSelectionTests: XCTestCase {
    private var createdTempDirectories: [URL] = []
    private var createdTrashPathsToCleanup: [String] = []

    override func tearDown() {
        let fm = FileManager.default
        let expectedTrashDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".Trash")
            .standardizedFileURL
            .path
        for trashPath in createdTrashPathsToCleanup {
            let url = URL(fileURLWithPath: trashPath).standardizedFileURL
            let parent = url.deletingLastPathComponent().path
            let name = url.lastPathComponent
            let hasMarker = name.contains("molegui-clean-fixture") || name.contains("molegui-clean-test")
            guard parent == expectedTrashDir, hasMarker else {
                continue
            }
            if fm.fileExists(atPath: url.path) {
                try? fm.removeItem(at: url)
            }
        }
        createdTrashPathsToCleanup.removeAll()

        let expectedScratchDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Scratch")
            .standardizedFileURL
            .path
        for dir in createdTempDirectories {
            let std = dir.standardizedFileURL
            let parent = std.deletingLastPathComponent().path
            let name = std.lastPathComponent
            guard parent == expectedScratchDir,
                  (name.contains("molegui-clean-fixture") || name.contains("molegui-clean-test") || name.contains("molegui-validator") || name.contains("molegui-loader"))
            else {
                continue
            }
            if fm.fileExists(atPath: std.path) {
                try? fm.removeItem(at: std)
            }
        }
        createdTempDirectories.removeAll()
        super.tearDown()
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeFixtureHome(prefix: String = "molegui-clean-test") throws -> URL {
        let scratchRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Scratch")
        let dir = scratchRoot.appendingPathComponent("\(prefix)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        createdTempDirectories.append(dir)
        return dir
    }

    // MARK: - Parser Tests (Real Trimmed Sample + Edge Cases)

    func testCleanListParserOnRealSampleFixture() throws {
        let fixtureURL = repoRootURL().appendingPathComponent("Tests/Fixtures/clean-list-sample.txt")
        let raw = try String(contentsOf: fixtureURL, encoding: .utf8)

        let validator = CleanPathValidator(
            homeDirectory: "/Users/tester",
            userCacheVarFolderPrefix: "/var/folders/kq/gj9lwhc56h3gt1b899jcmll00000gn/C"
        )
        let resolver = StaticAppBundleNameResolver([
            "com.microsoft.Word": "Microsoft Word",
            "com.tencent.WeWorkMac": "企业微信",
        ])

        let snapshot = CleanListParser.parse(
            raw,
            homeDirectory: "/Users/tester",
            validator: validator,
            appNameResolver: resolver
        )

        XCTAssertGreaterThanOrEqual(snapshot.sections.count, 5)
        XCTAssertGreaterThan(snapshot.coveredItemCount, 0, "Sample contains GeoServices `counted under` lines")

        // Covered children must NOT appear as primary selectable items (no double-counting).
        XCTAssertNil(snapshot.allPrimaryItemsByID["/Users/tester/Library/Caches/GeoServices/ResourceManifest.pbd"])
        XCTAssertTrue(snapshot.snapshotPathSet.contains("/Users/tester/Library/Caches/GeoServices/ResourceManifest.pbd"))

        // Primary GeoServices entry should exist and be safe.
        let geo = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/Library/Caches/GeoServices"])
        XCTAssertEqual(geo.sizeBytes, 52_000_000)
        XCTAssertEqual(geo.risk, .safe)
        XCTAssertTrue(geo.isDefaultSelected)

        // CJK + spaces path parsed cleanly and classified as caution.
        let zcomp = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/.zcompdump-demo-mac-5.0.5"])
        XCTAssertEqual(zcomp.sizeBytes, 37_000)
        XCTAssertEqual(zcomp.risk, .caution)
        XCTAssertFalse(zcomp.isDefaultSelected)

        // Project build folder with spaces classified as caution & grouped under 项目产物.
        let projBuild = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/Documents/projects/sample/build"])
        XCTAssertEqual(projBuild.sizeBytes, 2_920_000_000)
        XCTAssertEqual(projBuild.risk, .caution)
        XCTAssertEqual(projBuild.groupTitle, "项目产物")

        // Application Support entries classified as caution.
        let appSupport = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/Library/Application Support/ExampleApp/GPUCache/data_1"])
        XCTAssertEqual(appSupport.risk, .caution)

        // /var/folders clang ModuleCache parsed and classified as safe.
        let clang = try XCTUnwrap(snapshot.allPrimaryItemsByID["/var/folders/kq/gj9lwhc56h3gt1b899jcmll00000gn/C/clang/ModuleCache"])
        XCTAssertEqual(clang.sizeBytes, 1_110_000_000)
        XCTAssertEqual(clang.risk, .safe)

        // Friendly app name resolved for sandbox containers.
        let cloudSection = try XCTUnwrap(snapshot.sections.first(where: { $0.title == "Cloud & Office" }))
        let wordGroup = try XCTUnwrap(cloudSection.groups.first(where: { $0.groupKey == "container:com.microsoft.Word" }))
        XCTAssertEqual(wordGroup.title, "Microsoft Word")
        XCTAssertEqual(wordGroup.subtitle, "com.microsoft.Word")
    }

    func testCleanListParserHandlesQuirksDedupeCRLFUnknownSizeItemsANSI() throws {
        let raw = "\u{001B}[32m/Users/tester/Library/Caches/BeforeHeader\u{001B}[0m  # 1.5MB, 3 items\r\n" +
            "\r\n" +
            "=== Empty Section ===\r\n" +
            "\r\n" +
            "=== User essentials ===\r\n" +
            "/Users/tester/Library/Caches/Space Folder 中文  # 3.1MB, 12 items\r\n" +
            "/Users/tester/Library/Caches/Space Folder 中文  # 3.1MB, 12 items\r\n" +
            "/Users/tester/Library/Caches/UnknownSize  # size unknown\r\n" +
            "/Users/tester/Library/Caches/DupPath  # 500KB, counted under /Users/tester/Library/Caches\r\n" +
            "/Users/tester/Library/Caches/DupPath  # 500KB\r\n" +
            "/Volumes/ExternalUSB/secret.dat  # 9.9GB\r\n"

        let validator = CleanPathValidator(homeDirectory: "/Users/tester", userCacheVarFolderPrefix: nil)
        let snapshot = CleanListParser.parse(raw, homeDirectory: "/Users/tester", validator: validator)

        // Empty section omitted; pre-header item placed in "Other".
        XCTAssertFalse(snapshot.sections.contains(where: { $0.title == "Empty Section" }))
        XCTAssertTrue(snapshot.sections.contains(where: { $0.title == "Other" }))

        // Deduplicated CJK + space path with item count.
        let spaced = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/Library/Caches/Space Folder 中文"])
        XCTAssertEqual(spaced.sizeBytes, 3_100_000)
        XCTAssertEqual(spaced.itemCount, 12)
        XCTAssertEqual(spaced.risk, .safe)

        // Unknown size parsed with nil bytes and default OFF (caution).
        let unknown = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/Library/Caches/UnknownSize"])
        XCTAssertNil(unknown.sizeBytes)
        XCTAssertEqual(unknown.sizeText, "大小未知")
        XCTAssertFalse(unknown.isDefaultSelected)

        // Duplicate preferring non-covered over covered.
        let dup = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Users/tester/Library/Caches/DupPath"])
        XCTAssertNil(dup.coveredBy)
        XCTAssertEqual(dup.sizeBytes, 500_000)

        // /Volumes item marked blocked and not selectable.
        let ext = try XCTUnwrap(snapshot.allPrimaryItemsByID["/Volumes/ExternalUSB/secret.dat"])
        XCTAssertEqual(ext.risk, .blocked)
        XCTAssertFalse(ext.isSelectable)
    }

    // MARK: - Selection Model & Tri-State Tests

    func testSelectionModelDefaultsTriStateAndTotals() throws {
        let raw = """
        === User essentials ===
        /Users/tester/Library/Caches/AppA  # 10MB
        /Users/tester/Library/Caches/AppB  # 20MB
        /Users/tester/Library/Caches/AppUnknown  # size unknown
        /Users/tester/Library/Caches/AppA/child  # 5MB, counted under /Users/tester/Library/Caches/AppA

        === Developer tools ===
        /Users/tester/.npm/_cacache/v2  # 50MB
        /Users/tester/Documents/myproj/build  # 100MB
        /Volumes/Backup/bad  # 500MB
        """
        let validator = CleanPathValidator(homeDirectory: "/Users/tester", userCacheVarFolderPrefix: nil)
        let snapshot = CleanListParser.parse(raw, homeDirectory: "/Users/tester", validator: validator)
        var model = CleanSelectionModel(snapshot: snapshot)

        // Default selection: AppA (10MB), AppB (20MB), .npm (50MB) = 3 items, 80MB.
        // AppUnknown (unmeasured), build (caution), /Volumes (blocked), AppA/child (covered) are NOT selected.
        XCTAssertEqual(model.selectedCount, 3)
        XCTAssertEqual(model.selectedBytes, 80_000_000)
        XCTAssertEqual(model.selectedCautionCount, 0)
        XCTAssertEqual(model.unselectedSelectableCount, 2) // AppUnknown + build
        XCTAssertEqual(model.globalState, .partial)
        XCTAssertEqual(model.sectionState(sectionID: "User essentials"), .partial)
        XCTAssertEqual(model.sectionState(sectionID: "Developer tools"), .partial)

        // Trying to toggle a blocked item or covered child must have no effect.
        model.toggleItem("/Volumes/Backup/bad")
        model.toggleItem("/Users/tester/Library/Caches/AppA/child")
        XCTAssertEqual(model.selectedCount, 3)

        // Toggle section User essentials (.partial -> .all)
        model.toggleSection("User essentials")
        XCTAssertEqual(model.sectionState(sectionID: "User essentials"), .all)
        XCTAssertTrue(model.isSelected(itemID: "/Users/tester/Library/Caches/AppUnknown"))
        XCTAssertTrue(model.selectedHasUnmeasured)
        // Selected bytes ignores unmeasured nil size!
        XCTAssertEqual(model.selectedBytes, 80_000_000)

        // Toggle section User essentials again (.all -> .none)
        model.toggleSection("User essentials")
        XCTAssertEqual(model.sectionState(sectionID: "User essentials"), .none)
        XCTAssertEqual(model.selectedCount, 1) // only .npm
        XCTAssertEqual(model.selectedBytes, 50_000_000)

        // Toggle caution project build group
        let projGroupID = "Developer tools|project:artifacts"
        XCTAssertEqual(model.groupState(groupID: projGroupID), .none)
        model.toggleGroup(projGroupID)
        XCTAssertEqual(model.groupState(groupID: projGroupID), .all)
        XCTAssertEqual(model.sectionState(sectionID: "Developer tools"), .all)
        XCTAssertEqual(model.selectedCautionCount, 1)
        XCTAssertEqual(model.selectedBytes, 150_000_000)

        // Global selectAll / selectNone
        model.selectAll()
        XCTAssertEqual(model.globalState, .all)
        XCTAssertEqual(model.selectedCount, 5) // 5 selectable items (blocked excluded)
        XCTAssertEqual(model.selectedBytes, 180_000_000)
        // Because a blocked item exists in snapshot, isEntireSnapshotSelected must be false!
        XCTAssertFalse(model.isEntireSnapshotSelected)

        // Largest items ordered descending
        let top = model.largestSelectedItems(limit: 2)
        XCTAssertEqual(top.map(\.path), [
            "/Users/tester/Documents/myproj/build",
            "/Users/tester/.npm/_cacache/v2",
        ])

        // Removing processed paths updates snapshot & selection immediately
        model.removeProcessed(paths: ["/Users/tester/.npm/_cacache/v2"])
        XCTAssertEqual(model.selectedCount, 4)
        XCTAssertEqual(model.selectedBytes, 130_000_000)

        model.selectNone()
        XCTAssertEqual(model.globalState, .none)
        XCTAssertEqual(model.selectedCount, 0)
        XCTAssertEqual(model.selectedBytes, 0)
    }

    // MARK: - Path Validator Accept / Reject Matrix (incl. Symlink Escape & Whitelist)

    func testCleanPathValidatorAcceptRejectMatrixAndSymlinkEscape() throws {
        let fixtureHome = try makeFixtureHome(prefix: "molegui-validator")
        let fm = FileManager.default

        let cachesDir = fixtureHome.appendingPathComponent("Library/Caches")
        let outsideDir = fixtureHome.appendingPathComponent("Documents/Secret")
        try fm.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let secretFile = outsideDir.appendingPathComponent("passwords.txt")
        try "secret".write(to: secretFile, atomically: true, encoding: .utf8)

        // Parent directory symlink escape: ~/Library/Caches/escape_dir -> ~/Documents/Secret
        let escapeDirLink = cachesDir.appendingPathComponent("escape_dir")
        try fm.createSymbolicLink(at: escapeDirLink, withDestinationURL: outsideDir)

        // Leaf symlink pointing outside: ~/Library/Caches/leaf_link -> ~/Documents/Secret/passwords.txt
        let leafLink = cachesDir.appendingPathComponent("leaf_link")
        try fm.createSymbolicLink(at: leafLink, withDestinationURL: secretFile)

        let homePath = fixtureHome.path
        let validator = CleanPathValidator(
            homeDirectory: homePath,
            userCacheVarFolderPrefix: "/var/folders/ab/123456/C",
            whitelistPatterns: [
                "\(homePath)/Library/Caches/com.protected.whitelisted",
                "~/Library/Logs/keep-*.log",
            ]
        )

        // Allowed paths
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/Library/Caches/com.fake.app"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/Library/Logs/app.log"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/Library/Containers/com.fake.app/Data/tmp/file"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/Library/Group Containers/grp.id/Library/Logs/x"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/.npm/_cacache/content-v2"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/.cargo/registry/cache/idx"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/.zcompdump-mac"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/.lesshst"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/Documents/mygame/build"))
        XCTAssertNil(validator.validationFailureReason(for: "\(homePath)/Documents/mygame/__pycache__"))
        XCTAssertNil(validator.validationFailureReason(for: "/var/folders/ab/123456/C/clang/ModuleCache"))
        // Leaf symlink is allowed (executor removes the symlink itself without following)
        XCTAssertNil(validator.validationFailureReason(for: leafLink.path))

        // Rejected paths
        XCTAssertNotNil(validator.validationFailureReason(for: ""))
        XCTAssertNotNil(validator.validationFailureReason(for: "Library/Caches/relative"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/"))
        XCTAssertNotNil(validator.validationFailureReason(for: homePath))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Documents"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Desktop"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Library"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Library/Caches"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/build"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Library/Containers/com.fake.app"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Library/Caches/../Documents/file"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Library/Caches/./foo"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/.config/mole/whitelist"))
        XCTAssertNotNil(validator.validationFailureReason(for: "\(homePath)/Documents/Secret/passwords.txt"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/Volumes/External/cache"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/System/Library/Caches/foo"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/usr/local/foo"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/Library/Caches/system"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/Applications/Safari.app"))
        XCTAssertNotNil(validator.validationFailureReason(for: "/Users/anotheruser/Library/Caches/foo"))

        // Parent directory symlink escape MUST be rejected!
        let escapedTarget = escapeDirLink.appendingPathComponent("passwords.txt").path
        XCTAssertNotNil(validator.validationFailureReason(for: escapedTarget))

        // Whitelist matches must be blocked with Mole whitelist reason
        let wlReason1 = validator.validationFailureReason(for: "\(homePath)/Library/Caches/com.protected.whitelisted/file")
        XCTAssertEqual(wlReason1, "在 Mole 白名单中")
        let wlReason2 = validator.validationFailureReason(for: "\(homePath)/Library/Logs/keep-important.log")
        XCTAssertEqual(wlReason2, "在 Mole 白名单中")

        // Snapshot membership check rejects unlisted paths
        let snapSet: Set<String> = ["\(homePath)/Library/Caches/in-snapshot"]
        XCTAssertNil(validator.validateForExecution(path: "\(homePath)/Library/Caches/in-snapshot", snapshotPaths: snapSet))
        XCTAssertNotNil(validator.validateForExecution(path: "\(homePath)/Library/Caches/not-in-snapshot", snapshotPaths: snapSet))
    }

    // MARK: - Executor & Restorer Integration Test on Isolated Fixture Directory

    func testExecutorMoveToTrashPermanentDeleteRunningAppSkipSymlinkSafetyAndUndo() async throws {
        let fixtureHome = try makeFixtureHome(prefix: "molegui-clean-fixture")
        let fm = FileManager.default

        let fakeAppCache = fixtureHome.appendingPathComponent("Library/Caches/com.fake.app")
        let runningAppCache = fixtureHome.appendingPathComponent("Library/Caches/com.running.app")
        let pycacheDir = fixtureHome.appendingPathComponent("Documents/demo/__pycache__")
        let outsideDir = fixtureHome.appendingPathComponent("Documents/OutsideTarget")
        try fm.createDirectory(at: fakeAppCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: runningAppCache, withIntermediateDirectories: true)
        try fm.createDirectory(at: pycacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let runTag = UUID().uuidString.prefix(8)
        let checkedFileA = fakeAppCache.appendingPathComponent("molegui-clean-test-\(runTag)-checked-a.cache")
        let uncheckedFileB = fakeAppCache.appendingPathComponent("molegui-clean-test-\(runTag)-unchecked-b.cache")
        let runningFile = runningAppCache.appendingPathComponent("molegui-clean-test-\(runTag)-active.db")
        let pycFile = pycacheDir.appendingPathComponent("mod.pyc")
        let outsideSecret = outsideDir.appendingPathComponent("untouched.txt")
        let unlistedFile = fakeAppCache.appendingPathComponent("molegui-clean-test-\(runTag)-not-in-snapshot.cache")

        try Data(repeating: 0x41, count: 4096).write(to: checkedFileA)
        try Data(repeating: 0x42, count: 2048).write(to: uncheckedFileB)
        try Data(repeating: 0x43, count: 1024).write(to: runningFile)
        try Data(repeating: 0x44, count: 1024).write(to: pycFile)
        try "DO NOT TOUCH".write(to: outsideSecret, atomically: true, encoding: .utf8)
        try Data(repeating: 0x45, count: 512).write(to: unlistedFile)

        // Leaf symlink pointing to outsideSecret
        let leafLink = fakeAppCache.appendingPathComponent("molegui-clean-test-\(runTag)-leaf-symlink")
        try fm.createSymbolicLink(at: leafLink, withDestinationURL: outsideSecret)

        // Parent symlink escape pointing to outsideDir
        let parentEscapeLink = fixtureHome.appendingPathComponent("Library/Caches/escape-parent")
        try fm.createSymbolicLink(at: parentEscapeLink, withDestinationURL: outsideDir)
        let escapedChildPath = parentEscapeLink.appendingPathComponent("untouched.txt").path

        let vanishedPath = fakeAppCache.appendingPathComponent("already-gone.cache").path

        let validator = CleanPathValidator(homeDirectory: fixtureHome.path, userCacheVarFolderPrefix: nil)
        let rawList = """
        === User essentials ===
        \(checkedFileA.path)  # 4KB
        \(uncheckedFileB.path)  # 2KB
        \(runningFile.path)  # 1KB
        \(leafLink.path)  # 1KB
        \(escapedChildPath)  # 1KB
        \(vanishedPath)  # 1KB

        === Developer tools ===
        \(pycacheDir.path)  # 4KB
        """

        let snapshot = CleanListParser.parse(rawList, homeDirectory: fixtureHome.path, validator: validator)
        let executor = LiveCleanSelectionExecutor()
        let runningApps = StaticRunningAppsProvider(["com.running.app"])

        // Craft batch: checkedFileA, runningFile, leafLink, escapedChild (manual bypass test), unlistedFile (manual bypass test), vanishedPath
        let itemsToRun: [CleanPathItem] = [
            try XCTUnwrap(snapshot.allPrimaryItemsByID[checkedFileA.path]),
            try XCTUnwrap(snapshot.allPrimaryItemsByID[runningFile.path]),
            try XCTUnwrap(snapshot.allPrimaryItemsByID[leafLink.path]),
            try XCTUnwrap(snapshot.allPrimaryItemsByID[vanishedPath]),
            // Explicitly force-inject escapedChild and unlistedFile to verify executor re-validates them!
            CleanPathItem(path: escapedChildPath, displayPath: "~/Library/Caches/escape-parent/untouched.txt", sizeBytes: 1000, section: "Test", groupKey: "t", groupTitle: "t", risk: .safe, riskReason: ""),
            CleanPathItem(path: unlistedFile.path, displayPath: "~/Library/Caches/com.fake.app/not-in-snapshot.cache", sizeBytes: 512, section: "Test", groupKey: "t", groupTitle: "t", risk: .safe, riskReason: ""),
        ]

        // 1. Test Move to Trash
        let trashResult = await executor.execute(
            items: itemsToRun,
            mode: .moveToTrash,
            snapshotPaths: snapshot.snapshotPathSet,
            validator: validator,
            runningApps: runningApps,
            onProgress: nil
        )

        // Track trashed fixture paths (strictly asserted under ~/.Trash with marker name) for guaranteed cleanup in tearDown
        let expectedTrashDir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash").standardizedFileURL.path
        for rec in trashResult.trashRecords {
            if let tp = rec.trashPath {
                let url = URL(fileURLWithPath: tp).standardizedFileURL
                XCTAssertEqual(url.deletingLastPathComponent().path, expectedTrashDir)
                XCTAssertTrue(
                    url.lastPathComponent.contains("molegui-clean-test") || url.lastPathComponent.contains("molegui-clean-fixture"),
                    "Trashed fixture name must carry safety marker: \(url.lastPathComponent)"
                )
                createdTrashPathsToCleanup.append(url.path)
            }
        }

        // checkedFileA + leafLink + vanishedPath = 3 moved
        XCTAssertEqual(trashResult.movedCount, 3)
        XCTAssertEqual(trashResult.failed.count, 0)
        // runningFile + escapedChild + unlistedFile = 3 skipped
        XCTAssertEqual(trashResult.skipped.count, 3)
        XCTAssertTrue(trashResult.skipped.contains(where: { $0.path == runningFile.path && $0.reason.contains("应用正在运行") }))
        XCTAssertTrue(trashResult.skipped.contains(where: { $0.path == escapedChildPath }))
        XCTAssertTrue(trashResult.skipped.contains(where: { $0.path == unlistedFile.path && $0.reason.contains("预览快照") }))

        // Verify disk state
        XCTAssertFalse(fm.fileExists(atPath: checkedFileA.path))
        var leafStat = stat()
        XCTAssertNotEqual(lstat(leafLink.path, &leafStat), 0, "Leaf symlink itself should have been trashed")
        XCTAssertTrue(fm.fileExists(atPath: outsideSecret.path), "External symlink target MUST remain untouched!")
        XCTAssertEqual(try String(contentsOf: outsideSecret, encoding: .utf8), "DO NOT TOUCH")
        XCTAssertTrue(fm.fileExists(atPath: uncheckedFileB.path), "Unchecked file MUST remain untouched!")
        XCTAssertTrue(fm.fileExists(atPath: runningFile.path), "Running app cache MUST remain untouched!")
        XCTAssertTrue(fm.fileExists(atPath: unlistedFile.path), "Unlisted file MUST remain untouched!")

        // 2. Test Undo Restore from Trash
        let restorer = CleanTrashRestorer()
        let restoreRes = await restorer.restore(records: trashResult.trashRecords, validator: validator)
        XCTAssertTrue(restoreRes.isFullSuccess)
        XCTAssertTrue(fm.fileExists(atPath: checkedFileA.path))
        XCTAssertEqual(lstat(leafLink.path, &leafStat), 0)

        // 3. Test Permanent Delete on __pycache__ (caution item explicitly selected)
        let pyItem = try XCTUnwrap(snapshot.allPrimaryItemsByID[pycacheDir.path])
        let permResult = await executor.execute(
            items: [pyItem],
            mode: .permanentDelete,
            snapshotPaths: snapshot.snapshotPathSet,
            validator: validator,
            runningApps: runningApps,
            onProgress: nil
        )
        XCTAssertEqual(permResult.movedCount, 1)
        XCTAssertEqual(permResult.movedBytes, 4_000)
        XCTAssertTrue(permResult.trashRecords.isEmpty)
        XCTAssertFalse(fm.fileExists(atPath: pycacheDir.path))
        XCTAssertTrue(fm.fileExists(atPath: outsideSecret.path))
    }

    // MARK: - Snapshot Loader Freshness Tests

    func testSnapshotLoaderRejectsStaleFileAndLoadsFreshFile() throws {
        let fixtureHome = try makeFixtureHome(prefix: "molegui-loader")
        let moleConfig = fixtureHome.appendingPathComponent(".config/mole")
        try FileManager.default.createDirectory(at: moleConfig, withIntermediateDirectories: true)

        let listURL = moleConfig.appendingPathComponent("clean-list.txt")
        let content = """
        === User essentials ===
        \(fixtureHome.path)/Library/Caches/FreshItem  # 12MB
        """
        try content.write(to: listURL, atomically: true, encoding: .utf8)

        // Set mtime to 10 minutes in the past -> must be rejected as stale!
        let staleDate = Date().addingTimeInterval(-600)
        try FileManager.default.setAttributes([.modificationDate: staleDate], ofItemAtPath: listURL.path)

        let staleLoaded = CleanSnapshotLoader.loadSnapshotIfFresh(
            after: Date(),
            fileURL: listURL,
            homeDirectory: fixtureHome.path,
            userCacheVarFolderPrefix: nil,
            appNameResolver: StaticAppBundleNameResolver()
        )
        XCTAssertNil(staleLoaded)

        // Set mtime to now -> must load cleanly!
        let now = Date()
        try FileManager.default.setAttributes([.modificationDate: now], ofItemAtPath: listURL.path)
        let freshLoaded = CleanSnapshotLoader.loadSnapshotIfFresh(
            after: now.addingTimeInterval(-1),
            fileURL: listURL,
            homeDirectory: fixtureHome.path,
            userCacheVarFolderPrefix: nil,
            appNameResolver: StaticAppBundleNameResolver()
        )
        XCTAssertNotNil(freshLoaded)
        XCTAssertEqual(freshLoaded?.totalPrimaryItemCount, 1)
        XCTAssertEqual(freshLoaded?.totalMeasuredBytes, 12_000_000)
    }
}
