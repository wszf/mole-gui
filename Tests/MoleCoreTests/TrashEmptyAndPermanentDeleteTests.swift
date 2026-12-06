import Darwin
import Foundation
import XCTest
@testable import MoleCore

final class TrashEmptyAndPermanentDeleteTests: XCTestCase {

    // MARK: - 1. LiveTrashEmptier on Isolated Temp "Trash" Directory

    func testLiveTrashEmptierInspectsAndEmptiesIsolatedTempTrashDirectoryWithoutFollowingSymlinks() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p13-trash-unit-\(UUID().uuidString)", isDirectory: true)
        let fakeTrash = tempRoot.appendingPathComponent("fake-trash", isDirectory: true)
        let externalTargetDir = tempRoot.appendingPathComponent("outside-keep", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalTargetDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let fileA = fakeTrash.appendingPathComponent("old-log.txt")
        let folderB = fakeTrash.appendingPathComponent("old-cache", isDirectory: true)
        let nestedInB = folderB.appendingPathComponent("payload.bin")
        let dsStore = fakeTrash.appendingPathComponent(".DS_Store")
        let outsideFile = externalTargetDir.appendingPathComponent("important.txt")
        let linkInsideTrash = fakeTrash.appendingPathComponent("link-to-outside")

        try Data(repeating: 0x41, count: 8_192).write(to: fileA)
        try FileManager.default.createDirectory(at: folderB, withIntermediateDirectories: true)
        try Data(repeating: 0x42, count: 16_384).write(to: nestedInB)
        try Data(repeating: 0x00, count: 128).write(to: dsStore)
        try "do not delete".data(using: .utf8)!.write(to: outsideFile)
        try FileManager.default.createSymbolicLink(atPath: linkInsideTrash.path, withDestinationPath: outsideFile.path)

        // Custom temp dir must automatically disable Finder AppleScript so real ~/.Trash is NEVER touched.
        let emptier = LiveTrashEmptier(trashDirectory: fakeTrash)
        XCTAssertFalse(emptier.useFinderAppleScript, "Temp directory emptier must never use Finder AppleScript")

        let summary = await emptier.inspectTrash()
        XCTAssertFalse(summary.accessDenied)
        XCTAssertFalse(summary.isEmptyKnown)
        XCTAssertEqual(summary.itemCount, 3, "Expected 3 visible items (.DS_Store excluded)")
        XCTAssertGreaterThanOrEqual(summary.totalBytes ?? 0, 24_576)

        let result = await emptier.emptyTrash()
        XCTAssertTrue(result.isFullSuccess)
        XCTAssertFalse(result.usedFinderAppleScript)
        XCTAssertFalse(result.accessDenied)
        XCTAssertFalse(result.wasCancelled)
        XCTAssertEqual(result.removedCount, 3)
        XCTAssertGreaterThanOrEqual(result.freedBytes ?? 0, 24_576)
        XCTAssertTrue(result.failures.isEmpty)

        // Verify fake trash entries are gone while symlink target outside trash is completely untouched!
        XCTAssertFalse(FileManager.default.fileExists(atPath: fileA.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: folderB.path))
        var linkStat = stat()
        XCTAssertNotEqual(lstat(linkInsideTrash.path, &linkStat), 0, "Symlink itself should be removed")
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path), "External symlink target must stay untouched")
        XCTAssertEqual(try String(contentsOf: outsideFile, encoding: .utf8), "do not delete")

        // Second inspect confirms known empty
        let afterSummary = await emptier.inspectTrash()
        XCTAssertTrue(afterSummary.isEmptyKnown)
        XCTAssertEqual(afterSummary.itemCount, 0)
        XCTAssertEqual(afterSummary.totalBytes, 0)
    }

    // MARK: - 2. Partial Failure Reporting

    func testLiveTrashEmptierReportsPartialFailuresWhenLockedItemCannotBeRemoved() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p13-partial-\(UUID().uuidString)", isDirectory: true)
        let fakeTrash = tempRoot.appendingPathComponent("fake-trash", isDirectory: true)
        let lockedDir = fakeTrash.appendingPathComponent("locked-dir", isDirectory: true)
        let lockedChild = lockedDir.appendingPathComponent("stuck.txt")
        let removableFile = fakeTrash.appendingPathComponent("removable.bin")

        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)
        try "stuck".data(using: .utf8)!.write(to: lockedChild)
        try Data(repeating: 0xCC, count: 4_096).write(to: removableFile)

        // Make lockedDir read+execute only so removing its child fails with EACCES (restored in defer).
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: lockedDir.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: lockedDir.path)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let emptier = LiveTrashEmptier(trashDirectory: fakeTrash, useFinderAppleScript: false)
        let result = await emptier.emptyTrash()

        XCTAssertFalse(result.isFullSuccess)
        XCTAssertTrue(result.isPartialSuccess)
        XCTAssertEqual(result.removedCount, 1, "Removable sibling should succeed even when another entry fails")
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.failures.first?.name, "locked-dir")
        XCTAssertFalse(FileManager.default.fileExists(atPath: removableFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: lockedDir.path))
        XCTAssertTrue(result.summaryToastMessage.contains("部分清空"))
    }

    // MARK: - 3. FDA-Unreadable Trash Graceful Degradation

    func testLiveTrashEmptierHandlesUnreadableTrashGracefullyWithoutCrashing() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p13-fda-\(UUID().uuidString)", isDirectory: true)
        let unreadableTrash = tempRoot.appendingPathComponent("unreadable-trash", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadableTrash, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadableTrash.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadableTrash.path)
            try? FileManager.default.removeItem(at: tempRoot)
        }

        let emptier = LiveTrashEmptier(trashDirectory: unreadableTrash, useFinderAppleScript: false)
        let summary = await emptier.inspectTrash(fallbackStatusBytes: 1_500_000_000, fallbackIsApprox: true)
        XCTAssertTrue(summary.accessDenied)
        XCTAssertNil(summary.itemCount)
        XCTAssertEqual(summary.totalBytes, 1_500_000_000)
        XCTAssertTrue(summary.isApproximate)
        XCTAssertTrue(summary.sizeDisplay.contains("1.5"))

        let result = await emptier.emptyTrash()
        XCTAssertTrue(result.accessDenied)
        XCTAssertFalse(result.isFullSuccess)
        XCTAssertNotNil(result.errorMessage)
        XCTAssertTrue(result.summaryToastMessage.contains("完全磁盘访问权限"))
    }

    // MARK: - 4. Target Directory Safety Guard & MockTrashEmptier

    func testLiveTrashEmptierRefusesSystemExternalAndHomeRootTargets() async {
        let fakeHome = "/Users/tester"
        let unsafeTargets = [
            URL(fileURLWithPath: "/"),
            URL(fileURLWithPath: fakeHome),
            URL(fileURLWithPath: "/System"),
            URL(fileURLWithPath: "/Volumes/ExternalSSD/.Trashes"),
            URL(fileURLWithPath: "/Library/Caches"),
            URL(fileURLWithPath: "/Applications"),
        ]
        for target in unsafeTargets {
            XCTAssertNotNil(
                LiveTrashEmptier.validateTrashDirectoryTarget(target, homeDirectory: fakeHome),
                "Expected target \(target.path) to be refused"
            )
            let emptier = LiveTrashEmptier(trashDirectory: target, useFinderAppleScript: false, homeDirectory: fakeHome)
            let result = await emptier.emptyTrash()
            XCTAssertFalse(result.isFullSuccess)
            XCTAssertNotNil(result.errorMessage)
        }
    }

    func testMockTrashEmptierTracksCallsAndFallbackBytes() async {
        let mock = MockTrashEmptier(
            summary: TrashSummary(itemCount: nil, totalBytes: nil, isApproximate: true, accessDenied: true),
            emptyResult: TrashEmptyResult(removedCount: 5, freedBytes: 500_000_000)
        )
        let summary = await mock.inspectTrash(fallbackStatusBytes: 500_000_000, fallbackIsApprox: true)
        XCTAssertEqual(mock.inspectCallCount, 1)
        XCTAssertTrue(summary.accessDenied)
        XCTAssertEqual(summary.totalBytes, 500_000_000)

        let res = await mock.emptyTrash()
        XCTAssertEqual(mock.emptyCallCount, 1)
        XCTAssertTrue(res.isFullSuccess)
        XCTAssertEqual(res.removedCount, 5)
        XCTAssertEqual(res.freedBytes, 500_000_000)
    }

    // MARK: - 5. Permanent Delete Executor (Isolated Temp Files + Same Validator as p12)

    func testLivePermanentDeleteRemovesValidatedTempTargetsAndRefusesProtectedAndTrashPaths() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p13-perm-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let fixtureDir = fakeHome.appendingPathComponent("Scratch/molegui-p13-fixture", isDirectory: true)
        let fakeTrash = fakeHome.appendingPathComponent(".Trash", isDirectory: true)
        let keepDir = fakeHome.appendingPathComponent("Documents", isDirectory: true)
        let whitelistKeep = fixtureDir.appendingPathComponent("protected-whitelist.dat")

        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeTrash, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: keepDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let targetFile = fixtureDir.appendingPathComponent("delete-me.bin")
        let targetDir = fixtureDir.appendingPathComponent("delete-folder", isDirectory: true)
        let targetNested = targetDir.appendingPathComponent("nested.txt")
        let unmarkedSibling = fixtureDir.appendingPathComponent("keep-sibling.txt")
        let trashItem = fakeTrash.appendingPathComponent("must-not-touch.txt")
        let externalFile = keepDir.appendingPathComponent("precious.txt")
        let leafSymlink = fixtureDir.appendingPathComponent("leaf-link")
        let escapeSymlink = fixtureDir.appendingPathComponent("sys-escape")

        try Data(repeating: 0xAA, count: 12_288).write(to: targetFile)
        try FileManager.default.createDirectory(at: targetDir, withIntermediateDirectories: true)
        try "nested".data(using: .utf8)!.write(to: targetNested)
        try "stay".data(using: .utf8)!.write(to: unmarkedSibling)
        try "in-trash".data(using: .utf8)!.write(to: trashItem)
        try "precious".data(using: .utf8)!.write(to: externalFile)
        try "whitelisted".data(using: .utf8)!.write(to: whitelistKeep)
        try FileManager.default.createSymbolicLink(atPath: leafSymlink.path, withDestinationPath: externalFile.path)
        try FileManager.default.createSymbolicLink(atPath: escapeSymlink.path, withDestinationPath: "/System")

        let validator = AnalyzePathValidator(
            homeDirectory: fakeHome.path,
            protectedSelfPaths: [],
            whitelistPatterns: ["~/Scratch/molegui-p13-fixture/protected-whitelist.dat"]
        )

        let items: [MarkedDiskItem] = [
            MarkedDiskItem(path: targetFile.path, name: targetFile.lastPathComponent, sizeBytes: 12_288, isDir: false),
            MarkedDiskItem(path: targetDir.path, name: targetDir.lastPathComponent, sizeBytes: 4_096, isDir: true),
            MarkedDiskItem(path: leafSymlink.path, name: leafSymlink.lastPathComponent, sizeBytes: 64, isDir: false),
            // Forbidden targets that MUST be refused and remain untouched:
            MarkedDiskItem(path: trashItem.path, name: trashItem.lastPathComponent, sizeBytes: 128, isDir: false),
            MarkedDiskItem(path: "/Volumes/External/movie.mkv", name: "movie.mkv", sizeBytes: 1_000, isDir: false),
            MarkedDiskItem(path: "/System/Library/CoreServices", name: "CoreServices", sizeBytes: 1_000, isDir: true),
            MarkedDiskItem(path: escapeSymlink.appendingPathComponent("Library").path, name: "Library", sizeBytes: 1_000, isDir: true),
            MarkedDiskItem(path: whitelistKeep.path, name: whitelistKeep.lastPathComponent, sizeBytes: 64, isDir: false),
        ]

        let executor = LiveAnalyzeTrashExecutor()
        let handle = executor.startPermanentDelete(
            items: items,
            validator: validator,
            itemDelayMilliseconds: 0,
            heartbeatIntervalMilliseconds: 0
        )

        var progressCount = 0
        for await event in handle.progressStream {
            progressCount += 1
            XCTAssertTrue((event.phaseLabel ?? "").contains("永久删除"))
        }
        let result = await handle.resultTask.value

        XCTAssertGreaterThan(progressCount, 0)
        XCTAssertEqual(result.mode, .permanentDelete)
        XCTAssertTrue(result.isPermanentDelete)
        XCTAssertFalse(result.canUndo)
        XCTAssertFalse(result.canRevealInTrash)
        XCTAssertTrue(result.trashRecords.isEmpty)
        XCTAssertEqual(result.movedCount, 3)
        XCTAssertEqual(result.movedBytes, 12_288 + 4_096 + 64)
        XCTAssertEqual(result.deletedItems.count, 3)
        XCTAssertEqual(result.skipped.count, 5)
        XCTAssertTrue(result.failed.isEmpty)

        // Also verify attempting to permanently delete ~/.Trash directory itself is refused.
        let trashDirHandle = executor.startPermanentDelete(
            items: [MarkedDiskItem(path: fakeTrash.path, name: ".Trash", sizeBytes: 128, isDir: true)],
            validator: validator,
            itemDelayMilliseconds: 0,
            heartbeatIntervalMilliseconds: 0
        )
        let trashDirResult = await trashDirHandle.resultTask.value
        XCTAssertEqual(trashDirResult.movedCount, 0)
        XCTAssertEqual(trashDirResult.skipped.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fakeTrash.path))

        // Validated targets removed permanently
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetFile.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: targetDir.path))
        var st = stat()
        XCTAssertNotEqual(lstat(leafSymlink.path, &st), 0, "Leaf symlink itself should be removed")

        // Unmarked sibling, symlink external target, Trash item, and whitelisted file MUST stay untouched
        XCTAssertTrue(FileManager.default.fileExists(atPath: unmarkedSibling.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: externalFile.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: trashItem.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: whitelistKeep.path))
    }

    func testLivePermanentDeleteSupportsCooperativeCancellationAndPreservesRemainingFiles() async throws {
        let tempRoot = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p13-cancel-\(UUID().uuidString)", isDirectory: true)
        let fakeHome = tempRoot.appendingPathComponent("home", isDirectory: true)
        let fixtureDir = fakeHome.appendingPathComponent("Scratch/molegui-p13-fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        var items: [MarkedDiskItem] = []
        for i in 0..<8 {
            let fileURL = fixtureDir.appendingPathComponent("chunk-\(i).bin")
            try Data(repeating: UInt8(i), count: 2_048).write(to: fileURL)
            items.append(MarkedDiskItem(path: fileURL.path, name: fileURL.lastPathComponent, sizeBytes: 2_048, isDir: false))
        }

        let validator = AnalyzePathValidator(homeDirectory: fakeHome.path, protectedSelfPaths: [])
        let executor = LiveAnalyzeTrashExecutor()
        let handle = executor.startPermanentDelete(
            items: items,
            validator: validator,
            itemDelayMilliseconds: 60,
            heartbeatIntervalMilliseconds: 50
        )

        var seenCompleted = 0
        for await event in handle.progressStream {
            if event.completed >= 2 && seenCompleted < 2 {
                seenCompleted = event.completed
                handle.cancel()
            }
        }
        let result = await handle.resultTask.value

        XCTAssertTrue(result.wasCancelled)
        XCTAssertEqual(result.mode, .permanentDelete)
        XCTAssertGreaterThanOrEqual(result.movedCount, 2)
        XCTAssertLessThan(result.movedCount, items.count)

        let remainingOnDisk = items.filter { FileManager.default.fileExists(atPath: $0.path) }
        XCTAssertEqual(remainingOnDisk.count, items.count - result.movedCount)
    }

    func testPermanentDeleteResultNeverEnablesUndoOrRevealInTrash() {
        let bogusRecord = TrashedItemRecord(originalPath: "/tmp/a", trashPath: "/tmp/trash/a", name: "a")
        let result = AnalyzeRemovalResult(
            mode: .permanentDelete,
            movedCount: 1,
            movedBytes: 1_024,
            trashRecords: [bogusRecord],
            deletedItems: [AnalyzeDeletedItemRecord(originalPath: "/tmp/a", name: "a", sizeBytes: 1_024, isDir: false)]
        )
        XCTAssertTrue(result.isPermanentDelete)
        XCTAssertTrue(result.trashRecords.isEmpty)
        XCTAssertTrue(result.trashURLs.isEmpty)
        XCTAssertFalse(result.canUndo)
        XCTAssertFalse(result.canRevealInTrash)
    }
}
