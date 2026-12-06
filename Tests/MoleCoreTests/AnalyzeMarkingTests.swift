import CoreGraphics
import Foundation
import XCTest
@testable import MoleCore

/// Injected mock Trash executor for Stage p12 unit tests.
/// Moves validated items into an isolated temporary "trash" directory (NEVER touches real `~/.Trash`).
private struct MockTempDirAnalyzeTrashExecutor: AnalyzeTrashExecuting {
    let tempTrashDirectory: URL

    func startMoveToTrash(
        items: [MarkedDiskItem],
        validator: AnalyzePathValidator,
        itemDelayMilliseconds: Int,
        heartbeatIntervalMilliseconds: Int
    ) -> AnalyzeRemovalHandle {
        let (stream, continuation) = AsyncStream<CleanExecutionProgress>.makeStream(bufferingPolicy: .unbounded)
        let trashDir = tempTrashDirectory

        let task = Task.detached(priority: .userInitiated) {
            let fm = FileManager()
            try? fm.createDirectory(at: trashDir, withIntermediateDirectories: true)

            let deduplicated = LiveAnalyzeTrashExecutor.pruneAncestorCovered(items: items)
            let total = deduplicated.count
            let totalBytes = deduplicated.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }

            var movedCount = 0
            var movedBytes: Int64 = 0
            var skipped: [CleanSkippedEntry] = []
            var failed: [CleanFailedEntry] = []
            var records: [TrashedItemRecord] = []
            var processed = Set<String>()
            var recent: [String] = []

            for (idx, item) in deduplicated.enumerated() {
                let display = item.displayPath(homeDirectory: validator.homeDirectory)
                continuation.yield(
                    CleanExecutionProgress(
                        completed: idx,
                        total: total,
                        processedBytes: movedBytes,
                        totalBytes: totalBytes,
                        currentPath: display,
                        currentDisplayName: item.name,
                        currentItemBytes: item.sizeBytes,
                        currentSection: "磁盘分析",
                        phaseLabel: "正在移至废纸篓（模拟）",
                        elapsed: Double(idx) * 0.05,
                        recentCompletedPaths: recent
                    )
                )

                if let denial = validator.validationFailureReason(for: item.path) {
                    skipped.append(CleanSkippedEntry(path: item.path, displayPath: display, reason: denial))
                    continue
                }

                guard fm.fileExists(atPath: item.path) else {
                    skipped.append(CleanSkippedEntry(path: item.path, displayPath: display, reason: "文件已不存在"))
                    continue
                }

                let destURL = trashDir.appendingPathComponent("\(UUID().uuidString)-\(item.name)")
                do {
                    try fm.moveItem(atPath: item.path, toPath: destURL.path)
                    movedCount += 1
                    movedBytes += item.sizeBytes
                    processed.insert(item.path)
                    recent.append(display)
                    records.append(
                        TrashedItemRecord(
                            originalPath: item.path,
                            trashPath: destURL.path,
                            name: item.name,
                            sizeBytes: item.sizeBytes,
                            category: .applicationSupport,
                            needsAdmin: false
                        )
                    )
                } catch {
                    failed.append(CleanFailedEntry(path: item.path, displayPath: display, error: error.localizedDescription))
                }

                continuation.yield(
                    CleanExecutionProgress(
                        completed: idx + 1,
                        total: total,
                        processedBytes: movedBytes,
                        totalBytes: totalBytes,
                        currentPath: display,
                        currentDisplayName: item.name,
                        currentItemBytes: item.sizeBytes,
                        currentSection: "磁盘分析",
                        phaseLabel: "正在移至废纸篓（模拟）",
                        elapsed: Double(idx + 1) * 0.05,
                        recentCompletedPaths: recent
                    )
                )
            }

            continuation.finish()
            return AnalyzeRemovalResult(
                movedCount: movedCount,
                movedBytes: movedBytes,
                skipped: skipped,
                failed: failed,
                trashRecords: records,
                processedPaths: processed,
                wasCancelled: false
            )
        }

        return AnalyzeRemovalHandle(
            progressStream: stream,
            resultTask: task,
            onCancel: { task.cancel() }
        )
    }
}

final class AnalyzeMarkingTests: XCTestCase {
    private let fakeHome = "/Users/tester"

    private func makeValidator(
        home: String? = nil,
        selfPaths: [String] = ["/Users/tester/Projects/mole-gui/build/Debug/MoleGUI.app", "/Users/tester/Projects/mole-gui"],
        whitelist: [String] = []
    ) -> AnalyzePathValidator {
        AnalyzePathValidator(
            homeDirectory: home ?? fakeHome,
            protectedSelfPaths: selfPaths,
            whitelistPatterns: whitelist
        )
    }

    // MARK: - 1. Validator Refusals

    func testValidatorRefusesSystemVolumesHomeLibraryRootAndAppAncestors() {
        let validator = makeValidator(whitelist: ["~/Downloads/keep-me"])

        let refusedPaths: [String] = [
            "",
            "relative/path",
            "/",
            "/Volumes",
            "/Volumes/ExternalSSD",
            "/Volumes/ExternalSSD/Movies/video.mkv",
            "/System",
            "/System/Library/CoreServices/Finder.app",
            "/usr",
            "/usr/local/bin/foo",
            "/bin/sh",
            "/sbin/mount",
            "/etc/hosts",
            "/private/etc/hosts",
            "/private/var/db/receipts",
            "/var/db/dslocal",
            "/Library",
            "/Library/Extensions/foo.kext",
            "/Library/Application Support/Apple",
            "/Applications",
            "/Applications/Utilities/Terminal.app",
            "/Applications/Mole.app",
            "/Applications/MoleGUI.app",
            "/Users",
            "/Users/otheruser/Downloads/file.zip",
            "/Users/tester",
            "/Users/tester/Library",
            "/Users/tester/Desktop",
            "/Users/tester/Documents",
            "/Users/tester/Downloads",
            "/Users/tester/.Trash",
            "/Users/tester/.Trash/old.txt",
            "/Users/tester/.config/mole",
            "/Users/tester/.config/mole/whitelist",
            "/Users/tester/Library/Caches/com.apple.Safari",
            "/Users/tester/Downloads/../Library/Caches",
            // Ancestors of running app bundle / repo
            "/Users/tester/Projects",
            "/Users/tester/Projects/mole-gui",
            "/Users/tester/Projects/mole-gui/build",
            "/Users/tester/Projects/mole-gui/build/Debug/MoleGUI.app",
            "/Users/tester/Projects/mole-gui/build/Debug/MoleGUI.app/Contents/MacOS/MoleGUI",
            // Whitelist match
            "/Users/tester/Downloads/keep-me",
            "/Users/tester/Downloads/keep-me/file.txt",
        ]

        for path in refusedPaths {
            let reason = validator.validationFailureReason(for: path)
            XCTAssertNotNil(reason, "Expected validator to refuse protected path: \(path)")
            XCTAssertFalse(reason?.isEmpty ?? true)
        }

        let allowedPaths: [String] = [
            "/Users/tester/Downloads/old-installer.dmg",
            "/Users/tester/Scratch/molegui-p12-fixture/cache-folder",
            "/Users/tester/Library/Caches/demo.thirdparty.app",
            "/Users/tester/Documents/old-archive.zip",
        ]
        for path in allowedPaths {
            let reason = validator.validationFailureReason(for: path)
            XCTAssertNil(reason, "Expected validator to allow user path \(path), got refusal: \(reason ?? "")")
        }
    }

    func testValidatorBlocksParentSymlinkEscapeIntoSystemDir() throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p12-symlink-test-\(UUID().uuidString)", isDirectory: true)
        let homeDir = tempRoot.appendingPathComponent("home", isDirectory: true)
        let scratchDir = homeDir.appendingPathComponent("Scratch", isDirectory: true)
        try FileManager.default.createDirectory(at: scratchDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let escapeLink = scratchDir.appendingPathComponent("syslink")
        try FileManager.default.createSymbolicLink(atPath: escapeLink.path, withDestinationPath: "/System")

        let validator = AnalyzePathValidator(homeDirectory: homeDir.path, protectedSelfPaths: [])
        let escapedChild = escapeLink.appendingPathComponent("Library").path
        XCTAssertNotNil(
            validator.validationFailureReason(for: escapedChild),
            "Parent symlink escaping into /System must be refused"
        )

        let leafLinkToSystem = scratchDir.appendingPathComponent("direct-sys")
        try FileManager.default.createSymbolicLink(atPath: leafLinkToSystem.path, withDestinationPath: "/System")
        XCTAssertNotNil(
            validator.validationFailureReason(for: leafLinkToSystem.path),
            "Leaf symlink pointing directly into /System must be refused"
        )
    }

    // MARK: - 2. Mark Toggle Rules (Aggregate / Root / Protected / Parent Subsumes Child)

    func testMarkToggleRefusesAggregateRootAndProtectedAndTogglesValidEntry() {
        let validator = makeValidator()
        var session = AnalyzeMarkSession()
        let currentRoot = "/Users/tester/Scratch/molegui-p12-fixture"

        // 1. Aggregate tile refused
        let aggregate = AnalyzeEntry(
            scanStatus: .complete,
            name: "其他 12 项",
            path: "",
            size: 50_000,
            isDir: false,
            isAggregate: true
        )
        if case .refused(let reason) = session.toggle(entry: aggregate, currentRootPath: currentRoot, validator: validator) {
            XCTAssertTrue(reason.contains("聚合项"))
        } else {
            XCTFail("Expected aggregate tile to be refused")
        }
        XCTAssertTrue(session.isEmpty)

        // 2. Current root refused
        let rootEntry = AnalyzeEntry(
            scanStatus: .complete,
            name: "molegui-p12-fixture",
            path: currentRoot,
            size: 1_000_000,
            isDir: true
        )
        if case .refused(let reason) = session.toggle(entry: rootEntry, currentRootPath: currentRoot, validator: validator) {
            XCTAssertTrue(reason.contains("当前分析根目录"))
        } else {
            XCTFail("Expected current root to be refused")
        }

        // 3. Protected path refused (/Volumes)
        let extEntry = AnalyzeEntry(
            scanStatus: .complete,
            name: "Backup",
            path: "/Volumes/External/Backup",
            size: 500_000,
            isDir: true
        )
        if case .refused(let reason) = session.toggle(entry: extEntry, currentRootPath: currentRoot, validator: validator) {
            XCTAssertTrue(reason.contains("/Volumes"))
        } else {
            XCTFail("Expected /Volumes path to be refused")
        }

        // 4. Valid item toggles ON then OFF
        let valid = AnalyzeEntry(
            scanStatus: .complete,
            name: "old-cache",
            path: "\(currentRoot)/old-cache",
            size: 250_000,
            isDir: true
        )
        if case .marked(let item, let subsumed) = session.toggle(entry: valid, currentRootPath: currentRoot, validator: validator) {
            XCTAssertEqual(item.path, valid.path)
            XCTAssertEqual(subsumed, 0)
        } else {
            XCTFail("Expected valid item to be marked")
        }
        XCTAssertEqual(session.count, 1)
        XCTAssertEqual(session.totalBytes, 250_000)
        XCTAssertEqual(session.markState(for: valid.path), .markedDirectly)

        if case .unmarked(let path) = session.toggle(entry: valid, currentRootPath: currentRoot, validator: validator) {
            XCTAssertEqual(path, valid.path)
        } else {
            XCTFail("Expected second toggle to unmark")
        }
        XCTAssertTrue(session.isEmpty)
        XCTAssertEqual(session.totalBytes, 0)
    }

    func testParentSubsumesMarkedChildrenWithNoDoubleCounting() {
        let validator = makeValidator()
        var session = AnalyzeMarkSession()
        let root = "/Users/tester/Downloads"

        let child1 = AnalyzeEntry(scanStatus: .complete, name: "build", path: "/Users/tester/Downloads/demo/build", size: 100_000_000, isDir: true)
        let child2 = AnalyzeEntry(scanStatus: .complete, name: "dist", path: "/Users/tester/Downloads/demo/dist", size: 200_000_000, isDir: true)
        let sibling = AnalyzeEntry(scanStatus: .complete, name: "iso.dmg", path: "/Users/tester/Downloads/iso.dmg", size: 50_000_000, isDir: false)
        let parent = AnalyzeEntry(scanStatus: .complete, name: "demo", path: "/Users/tester/Downloads/demo", size: 500_000_000, isDir: true)

        _ = session.toggle(entry: child1, currentRootPath: root, validator: validator)
        _ = session.toggle(entry: child2, currentRootPath: root, validator: validator)
        _ = session.toggle(entry: sibling, currentRootPath: root, validator: validator)
        XCTAssertEqual(session.count, 3)
        XCTAssertEqual(session.totalBytes, 350_000_000)

        // Marking parent subsumes child1 & child2; sibling remains untouched; total = 500 MB + 50 MB = 550 MB (no double count!)
        let outcome = session.toggle(entry: parent, currentRootPath: root, validator: validator)
        if case .marked(let item, let subsumed) = outcome {
            XCTAssertEqual(item.path, parent.path)
            XCTAssertEqual(subsumed, 2)
        } else {
            XCTFail("Expected parent mark to subsume 2 children, got \(outcome)")
        }

        XCTAssertEqual(session.count, 2)
        XCTAssertEqual(session.totalBytes, 550_000_000)
        XCTAssertEqual(session.markState(for: parent.path), .markedDirectly)
        XCTAssertEqual(session.markState(for: child1.path), .coveredByAncestor(ancestorPath: parent.path))
        XCTAssertEqual(session.markState(for: child2.path), .coveredByAncestor(ancestorPath: parent.path))

        // Attempting to toggle a child already covered by a marked parent is refused clearly (prevents double counting)
        if case .refused(let reason) = session.toggle(entry: child1, currentRootPath: root, validator: validator) {
            XCTAssertTrue(reason.contains("demo"))
        } else {
            XCTFail("Expected child covered by marked parent to be refused on direct toggle")
        }
        XCTAssertEqual(session.count, 2)
        XCTAssertEqual(session.totalBytes, 550_000_000)
    }

    func testTreemapGeneratesUnmarkableAggregateTileWhenEntriesExceedMaxTiles() {
        var entries: [AnalyzeEntry] = []
        for i in 1...12 {
            entries.append(
                AnalyzeEntry(
                    scanStatus: .complete,
                    name: "item-\(i)",
                    path: "/Users/tester/Scratch/item-\(i)",
                    size: Int64((13 - i) * 10_000),
                    isDir: false
                )
            )
        }
        let tiles = SquarifiedTreemap.layout(entries: entries, in: CGRect(x: 0, y: 0, width: 600, height: 300), maxTiles: 5)
        XCTAssertEqual(tiles.count, 5)
        let aggregateTile = tiles.first(where: { $0.entry.isAggregate })
        XCTAssertNotNil(aggregateTile, "Expected an aggregate tile when measured entries exceed maxTiles")
        XCTAssertEqual(aggregateTile?.entry.name, "其他 8 项")
        // Sum of items 5..12 = (8+7+6+5+4+3+2+1)*10_000 = 360_000
        XCTAssertEqual(aggregateTile?.entry.size, 360_000)

        let session = AnalyzeMarkSession()
        let reason = session.refusalReason(for: aggregateTile!.entry, currentRootPath: "/Users/tester/Scratch", validator: makeValidator())
        XCTAssertNotNil(reason)
    }

    // MARK: - 3. Cache Invalidation

    func testAffectedCacheKeysInvalidatesAncestorsDescendantsAndOverview() {
        let existing: Set<String> = [
            "__overview__",
            "/",
            "/Users/tester",
            "/Users/tester/Scratch",
            "/Users/tester/Scratch/molegui-p12-fixture",
            "/Users/tester/Scratch/molegui-p12-fixture/folderA",
            "/Users/tester/Scratch/molegui-p12-fixture/folderA/sub",
            "/Users/tester/Downloads",
        ]
        let invalidated = AnalyzeMarkSession.affectedCacheKeys(
            for: ["/Users/tester/Scratch/molegui-p12-fixture/folderA"],
            existingCacheKeys: existing
        )
        XCTAssertTrue(invalidated.contains("__overview__"))
        XCTAssertTrue(invalidated.contains("/Users/tester"))
        XCTAssertTrue(invalidated.contains("/Users/tester/Scratch"))
        XCTAssertTrue(invalidated.contains("/Users/tester/Scratch/molegui-p12-fixture"))
        XCTAssertTrue(invalidated.contains("/Users/tester/Scratch/molegui-p12-fixture/folderA"))
        XCTAssertTrue(invalidated.contains("/Users/tester/Scratch/molegui-p12-fixture/folderA/sub"))
        XCTAssertFalse(invalidated.contains("/Users/tester/Downloads"), "Unrelated sibling cache should remain valid")
    }

    // MARK: - 4. Removal via Injected Mock Remover + Undo Restore via Temp "Trash" Dir

    func testInjectedMockRemovalAndLiveUndoRestoreViaTempTrashDirectory() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p12-unit-\(UUID().uuidString)", isDirectory: true)
        let fakeHomeURL = tempRoot.appendingPathComponent("home", isDirectory: true)
        let fixtureDir = fakeHomeURL.appendingPathComponent("Scratch/molegui-p12-fixture", isDirectory: true)
        let tempTrashDir = tempRoot.appendingPathComponent("temp-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = fixtureDir.appendingPathComponent("alpha-molegui-p12-fixture.bin")
        let dirB = fixtureDir.appendingPathComponent("beta-molegui-p12-fixture", isDirectory: true)
        let nestedInB = dirB.appendingPathComponent("nested.txt")
        let keepFile = fixtureDir.appendingPathComponent("keep.txt")

        try Data(repeating: 0xAB, count: 16_384).write(to: fileA)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)
        try "hello p12".data(using: .utf8)!.write(to: nestedInB)
        try "keep me".data(using: .utf8)!.write(to: keepFile)

        let validator = AnalyzePathValidator(homeDirectory: fakeHomeURL.path, protectedSelfPaths: [])
        let mockExecutor = MockTempDirAnalyzeTrashExecutor(tempTrashDirectory: tempTrashDir)

        let itemsToTrash: [MarkedDiskItem] = [
            MarkedDiskItem(path: fileA.path, name: fileA.lastPathComponent, sizeBytes: 16_384, isDir: false),
            MarkedDiskItem(path: dirB.path, name: dirB.lastPathComponent, sizeBytes: 4_096, isDir: true),
            // Inject a forbidden /Volumes path to verify execution-time refusal
            MarkedDiskItem(path: "/Volumes/External/forbidden.bin", name: "forbidden.bin", sizeBytes: 1_024, isDir: false),
        ]

        let handle = mockExecutor.startMoveToTrash(items: itemsToTrash, validator: validator)
        var progressEvents: [CleanExecutionProgress] = []
        for await event in handle.progressStream {
            progressEvents.append(event)
        }
        let result = await handle.resultTask.value

        XCTAssertFalse(progressEvents.isEmpty)
        XCTAssertEqual(result.movedCount, 2)
        XCTAssertEqual(result.movedBytes, 20_480)
        XCTAssertEqual(result.skipped.count, 1)
        XCTAssertEqual(result.failed.count, 0)
        XCTAssertTrue(result.canUndo)
        XCTAssertEqual(result.trashRecords.count, 2)

        // Verify original items moved out of fixtureDir into tempTrashDir, while keepFile stays untouched
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirB.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: keepFile.path))
        for rec in result.trashRecords {
            let tp = try XCTUnwrap(rec.trashPath)
            XCTAssertTrue(tp.hasPrefix(tempTrashDir.path + "/"))
            XCTAssertTrue(FileManager.default.fileExists(atPath: tp))
        }

        // Undo restore using REAL LiveAnalyzeTrashRestorer (moves strictly from recorded tempTrash URLs back to original paths)
        let restorer = LiveAnalyzeTrashRestorer()
        let restoreResult = await restorer.restore(records: result.trashRecords, validator: validator)

        XCTAssertTrue(restoreResult.isFullSuccess)
        XCTAssertEqual(restoreResult.restoredPaths.count, 2)
        XCTAssertTrue(restoreResult.failures.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: nestedInB.path))
        XCTAssertEqual(try String(contentsOf: nestedInB, encoding: .utf8), "hello p12")

        // Verify non-overwrite protection if a file already exists at destination
        let conflictTrashFile = tempTrashDir.appendingPathComponent("conflict.txt")
        try "from-trash".data(using: .utf8)!.write(to: conflictTrashFile)
        let conflictRestore = await restorer.restore(
            records: [TrashedItemRecord(originalPath: keepFile.path, trashPath: conflictTrashFile.path, name: "keep.txt")],
            validator: validator
        )
        XCTAssertTrue(conflictRestore.restoredPaths.isEmpty)
        XCTAssertEqual(conflictRestore.failures.count, 1)
        XCTAssertEqual(try String(contentsOf: keepFile, encoding: .utf8), "keep me")
    }

    // MARK: - 5. AnalyzeView p10/p11 Layout Invariant Guard

    func testAnalyzeViewPinsPageHeaderAndAvoidsZeroWidthFixedSize() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let analyzeSrc = try String(
            contentsOf: repoRoot.appendingPathComponent("Sources/MoleGUIApp/Views/AnalyzeView.swift"),
            encoding: .utf8
        )
        let headerIdx = try XCTUnwrap(analyzeSrc.range(of: "PageHeaderView(")?.lowerBound)
        let scrollIdx = try XCTUnwrap(analyzeSrc.range(of: "MoleScrollContainer(resetID:")?.lowerBound)
        XCTAssertLessThan(headerIdx, scrollIdx, "AnalyzeView PageHeaderView must stay pinned outside MoleScrollContainer")
        XCTAssertFalse(
            analyzeSrc.contains(".fixedSize(horizontal: false, vertical: true)"),
            "AnalyzeView must not use .fixedSize(horizontal: false, vertical: true) outside ScrollViews"
        )
    }
}
