import CoreGraphics
import Darwin
import Foundation
import XCTest
@testable import MoleCore

private struct SyntheticDirectoryReader: NativeDirectoryReading {
    let rootEntry: RawDirEntry
    let listings: [String: Result<RawDirListing, PosixErrnoError>]

    func lstatEntry(at path: String) -> Result<RawDirEntry, PosixErrnoError> {
        .success(rootEntry)
    }

    func readDirectory(
        at path: String,
        useBulkAPI: Bool,
        buffer: BulkDirBuffer?,
        shouldCancel: () -> Bool
    ) -> Result<RawDirListing, PosixErrnoError> {
        listings[path] ?? .success(RawDirListing(entries: [], entryErrors: [], usedBulkAPI: useBulkAPI))
    }
}

final class NativeDiskScannerTests: XCTestCase {
    private func makeTempDir(tag: String) throws -> URL {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("molegui-p14-test-\(tag)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - 1. getattrlistbulk Parity vs lstat/fstatat Fallback

    func testBulkReaderMatchesFallbackStatReaderOnPlainHardLinkSparseSymlinkAndResourceFork() throws {
        let root = try makeTempDir(tag: "bulk-parity")
        defer { try? FileManager.default.removeItem(at: root) }

        let plain = root.appendingPathComponent("plain.bin")
        try Data(repeating: 0x2A, count: 12_345).write(to: plain)

        let hard = root.appendingPathComponent("hard.bin")
        try FileManager.default.linkItem(at: plain, to: hard)

        // Sparse file: 10 MiB apparent size, 0 allocated blocks
        let sparse = root.appendingPathComponent("sparse.bin")
        let sfd = sparse.path.withCString { Darwin.open($0, O_CREAT | O_WRONLY | O_TRUNC, 0o644) }
        XCTAssertGreaterThanOrEqual(sfd, 0)
        XCTAssertEqual(Darwin.ftruncate(sfd, 10 * 1024 * 1024), 0)
        Darwin.close(sfd)

        let link = root.appendingPathComponent("symlink-to-plain")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: plain.path)

        let sub = root.appendingPathComponent("子目录-café", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)

        // Resource fork file: st_blocks counts resource fork, st_size counts data fork only
        let forked = root.appendingPathComponent("forked.bin")
        try Data("data".utf8).write(to: forked)
        let rsrcBytes = [UInt8](repeating: 0x52, count: 24_000)
        let xrc = forked.path.withCString { cPath in
            rsrcBytes.withUnsafeBytes { rawBuf in
                Darwin.setxattr(cPath, "com.apple.ResourceFork", rawBuf.baseAddress, rawBuf.count, 0, 0)
            }
        }
        XCTAssertEqual(xrc, 0)

        let bulkResult = try MacOSBulkDirReader.readDirectory(at: root.path, useBulkAPI: true).get()
        let fallbackResult = try MacOSBulkDirReader.readDirectory(at: root.path, useBulkAPI: false).get()

        XCTAssertTrue(bulkResult.usedBulkAPI)
        XCTAssertFalse(fallbackResult.usedBulkAPI)
        XCTAssertTrue(bulkResult.entryErrors.isEmpty)
        XCTAssertTrue(fallbackResult.entryErrors.isEmpty)

        let bulkSorted = bulkResult.entries.sorted { $0.name < $1.name }
        let fallbackSorted = fallbackResult.entries.sorted { $0.name < $1.name }
        XCTAssertEqual(bulkSorted, fallbackSorted)

        let forkedEntry = try XCTUnwrap(bulkSorted.first { $0.name == "forked.bin" })
        XCTAssertEqual(forkedEntry.apparentBytes, 4)
        XCTAssertGreaterThanOrEqual(forkedEntry.allocatedBytes, 24_000)

        let sparseEntry = try XCTUnwrap(bulkSorted.first { $0.name == "sparse.bin" })
        XCTAssertEqual(sparseEntry.apparentBytes, 10 * 1024 * 1024)
        XCTAssertLessThan(sparseEntry.allocatedBytes, sparseEntry.apparentBytes)
    }

    func testBulkReaderHandlesDirectoryLargerThan64KBBuffer() throws {
        let root = try makeTempDir(tag: "multi-fill")
        defer { try? FileManager.default.removeItem(at: root) }

        // ~1,200 entries ensures multiple 64 KB getattrlistbulk fills
        let count = 1_200
        for i in 0..<count {
            let name = String(format: "entry-%04d-padding-filename.txt", i)
            let p = root.appendingPathComponent(name).path
            let fd = p.withCString { Darwin.open($0, O_CREAT | O_WRONLY | O_TRUNC, 0o644) }
            XCTAssertGreaterThanOrEqual(fd, 0)
            Darwin.close(fd)
        }

        let bulk = try MacOSBulkDirReader.readDirectory(at: root.path, useBulkAPI: true).get()
        XCTAssertTrue(bulk.usedBulkAPI)
        XCTAssertEqual(bulk.entries.count, count)
    }

    // MARK: - 2. Hard Links Counted Once

    func testHardLinksCountedOnceForBothBulkAndFallback() async throws {
        let root = try makeTempDir(tag: "hardlinks")
        defer { try? FileManager.default.removeItem(at: root) }

        let dirA = root.appendingPathComponent("dirA", isDirectory: true)
        let dirB = root.appendingPathComponent("dirB", isDirectory: true)
        try FileManager.default.createDirectory(at: dirA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirB, withIntermediateDirectories: true)

        let filePayload = Data(repeating: 0x7F, count: 65_536)
        let original = dirA.appendingPathComponent("shared.bin")
        try filePayload.write(to: original)

        let link1 = dirA.appendingPathComponent("shared-copy1.bin")
        let link2 = dirB.appendingPathComponent("shared-copy2.bin")
        try FileManager.default.linkItem(at: original, to: link1)
        try FileManager.default.linkItem(at: original, to: link2)

        var st = Darwin.stat()
        XCTAssertEqual(original.path.withCString { Darwin.lstat($0, &st) }, 0)
        let expectedAllocated = Int64(st.st_blocks) * 512

        let scanner = LiveNativeDiskScanner()
        for useBulk in [true, false] {
            let handle = scanner.startScan(
                rootPath: root.path,
                options: NativeDiskScanOptions(workerCount: 4, useBulkAPI: useBulk)
            )
            let tree = try await handle.resultTask.value
            XCTAssertEqual(tree.totalApparentBytes, 65_536, "useBulk=\(useBulk): hard links must count apparent bytes once")
            XCTAssertEqual(tree.totalAllocatedBytes, expectedAllocated, "useBulk=\(useBulk): hard links must count allocated blocks once")
            XCTAssertEqual(tree.hardLinkDuplicatesSkipped, 2, "useBulk=\(useBulk): expected 2 duplicate hard links deduplicated")
            XCTAssertEqual(tree.totalFiles, 3)
            XCTAssertFalse(tree.isIncomplete)
        }
    }

    // MARK: - 3. Symlinks Not Followed (No External Double Count & No Loop)

    func testSymlinksNotFollowedAndSymlinkRootRejected() async throws {
        let outer = try makeTempDir(tag: "symlink-outer")
        defer { try? FileManager.default.removeItem(at: outer) }

        let scanRoot = outer.appendingPathComponent("scan-root", isDirectory: true)
        let externalDir = outer.appendingPathComponent("external-target", isDirectory: true)
        try FileManager.default.createDirectory(at: scanRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: externalDir, withIntermediateDirectories: true)

        // Large file outside scanRoot
        try Data(repeating: 0xAA, count: 500_000).write(to: externalDir.appendingPathComponent("huge.bin"))
        // Small file inside scanRoot
        try Data(repeating: 0xBB, count: 4_096).write(to: scanRoot.appendingPathComponent("local.bin"))

        // Symlink to external directory + cyclic symlink back to scanRoot
        try FileManager.default.createSymbolicLink(
            atPath: scanRoot.appendingPathComponent("link-external").path,
            withDestinationPath: externalDir.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: scanRoot.appendingPathComponent("link-loop").path,
            withDestinationPath: scanRoot.path
        )
        try FileManager.default.createSymbolicLink(
            atPath: scanRoot.appendingPathComponent("link-file").path,
            withDestinationPath: externalDir.appendingPathComponent("huge.bin").path
        )

        let scanner = LiveNativeDiskScanner()
        let tree = try await scanner.startScan(rootPath: scanRoot.path).resultTask.value

        XCTAssertEqual(tree.totalApparentBytes, 4_096)
        XCTAssertEqual(tree.totalFiles, 1)
        XCTAssertFalse(tree.isIncomplete)

        // Scanning a symlink as root must be rejected
        let symlinkRoot = outer.appendingPathComponent("root-symlink")
        try FileManager.default.createSymbolicLink(atPath: symlinkRoot.path, withDestinationPath: scanRoot.path)
        do {
            _ = try await scanner.startScan(rootPath: symlinkRoot.path).resultTask.value
            XCTFail("Expected symlink root to be rejected")
        } catch let err as NativeDiskScanError {
            XCTAssertEqual(err, .symlinkRootNotAllowed(NativeDiskScanTree.normalizePath(symlinkRoot.path)))
        }
    }

    // MARK: - 4. Allocated vs Apparent on Sparse File

    func testAllocatedVsApparentOnSparseFile() async throws {
        let root = try makeTempDir(tag: "sparse")
        defer { try? FileManager.default.removeItem(at: root) }

        let sparseDir = root.appendingPathComponent("sparse-holder", isDirectory: true)
        let denseDir = root.appendingPathComponent("dense-holder", isDirectory: true)
        try FileManager.default.createDirectory(at: sparseDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: denseDir, withIntermediateDirectories: true)

        // 16 MiB completely sparse file (0 allocated blocks)
        let sparseFile = sparseDir.appendingPathComponent("virtual-disk.img")
        let fd = sparseFile.path.withCString { Darwin.open($0, O_CREAT | O_WRONLY | O_TRUNC, 0o644) }
        XCTAssertGreaterThanOrEqual(fd, 0)
        XCTAssertEqual(Darwin.ftruncate(fd, 16 * 1024 * 1024), 0)
        Darwin.close(fd)

        // 256 KiB dense file (~256 KiB allocated & apparent)
        let denseFile = denseDir.appendingPathComponent("real-data.bin")
        try Data(repeating: 0x55, count: 256 * 1024).write(to: denseFile)

        let scanner = LiveNativeDiskScanner()
        let tree = try await scanner.startScan(rootPath: root.path).resultTask.value

        let allocatedSnap = try XCTUnwrap(tree.snapshot(at: root.path, mode: .allocated))
        let apparentSnap = try XCTUnwrap(tree.snapshot(at: root.path, mode: .apparent))

        XCTAssertEqual(tree.totalApparentBytes, 16 * 1024 * 1024 + 256 * 1024)
        XCTAssertLessThan(tree.totalAllocatedBytes, 2 * 1024 * 1024, "Sparse file should allocate negligible disk blocks")

        // In allocated mode, dense-holder ranks #1; in apparent mode, sparse-holder ranks #1!
        XCTAssertEqual(allocatedSnap.entries.first?.name, "dense-holder")
        XCTAssertEqual(apparentSnap.entries.first?.name, "sparse-holder")
    }

    // MARK: - 5. File-Count Mode & Treemap Layout + Aggregate Bucket

    func testFileCountModeRanksManySmallFilesAheadOfOneLargeFileAndTreemapUsesActiveMetric() async throws {
        let root = try makeTempDir(tag: "filecount")
        defer { try? FileManager.default.removeItem(at: root) }

        let bigDir = root.appendingPathComponent("one-big-file", isDirectory: true)
        let manyDir = root.appendingPathComponent("many-small-files", isDirectory: true)
        try FileManager.default.createDirectory(at: bigDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: manyDir, withIntermediateDirectories: true)

        try Data(repeating: 0x33, count: 512 * 1024).write(to: bigDir.appendingPathComponent("archive.bin"))
        for i in 0..<25 {
            try Data("tiny-\(i)".utf8).write(to: manyDir.appendingPathComponent("f-\(i).txt"))
        }

        let scanner = LiveNativeDiskScanner()
        let tree = try await scanner.startScan(rootPath: root.path).resultTask.value

        XCTAssertEqual(tree.totalFiles, 26)

        let allocSnap = try XCTUnwrap(tree.snapshot(at: root.path, mode: .allocated))
        let countSnap = try XCTUnwrap(tree.snapshot(at: root.path, mode: .fileCount))

        XCTAssertEqual(allocSnap.entries.first?.name, "one-big-file")
        XCTAssertEqual(countSnap.entries.first?.name, "many-small-files")
        XCTAssertEqual(countSnap.entries.first?.fileCount, 25)
        XCTAssertEqual(countSnap.totalMetricValue(for: .fileCount), 26)

        // Treemap in fileCount mode must allocate ~25/26 area to many-small-files
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let countTiles = SquarifiedTreemap.layout(entries: countSnap.entries, in: bounds, measureMode: .fileCount)
        let manyTile = try XCTUnwrap(countTiles.first { $0.entry.name == "many-small-files" })
        let bigTile = try XCTUnwrap(countTiles.first { $0.entry.name == "one-big-file" })
        XCTAssertGreaterThan(manyTile.share, 0.90)
        XCTAssertGreaterThan(manyTile.rect.width * manyTile.rect.height, bigTile.rect.width * bigTile.rect.height * 10)

        // Verify top-N + aggregate bucket projection inside manyDir
        let boundedMany = try XCTUnwrap(tree.snapshot(at: manyDir.path, mode: .fileCount, maxDirectEntries: 6))
        XCTAssertEqual(boundedMany.entries.count, 6)
        let agg = try XCTUnwrap(boundedMany.entries.last)
        XCTAssertTrue(agg.isAggregate)
        XCTAssertEqual(agg.name, "其他 20 项")
        XCTAssertEqual(agg.fileCount, 20)
    }

    // MARK: - 6. Unreadable Directory Reported & Totals Marked Incomplete

    func testUnreadableDirectoryReportedAndMarksTotalsIncomplete() async throws {
        let root = try makeTempDir(tag: "unreadable")
        let lockedDir = root.appendingPathComponent("locked-secret", isDirectory: true)
        defer {
            // Restore permissions before deleting temp directory!
            _ = lockedDir.path.withCString { Darwin.chmod($0, 0o755) }
            try? FileManager.default.removeItem(at: root)
        }

        let readableDir = root.appendingPathComponent("readable", isDirectory: true)
        try FileManager.default.createDirectory(at: readableDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: lockedDir, withIntermediateDirectories: true)

        try Data(repeating: 0x11, count: 8_192).write(to: readableDir.appendingPathComponent("ok.bin"))
        try Data(repeating: 0x22, count: 16_384).write(to: lockedDir.appendingPathComponent("hidden.bin"))

        // Remove all permissions on lockedDir so open() fails with EACCES
        XCTAssertEqual(lockedDir.path.withCString { Darwin.chmod($0, 0o000) }, 0)

        // Sanity: skip only if running as root (UID 0 bypasses chmod 000)
        guard Darwin.geteuid() != 0 else { return }

        let scanner = LiveNativeDiskScanner()
        let tree = try await scanner.startScan(rootPath: root.path).resultTask.value

        XCTAssertTrue(tree.isIncomplete)
        XCTAssertEqual(tree.rootScanStatus, .partial)
        XCTAssertEqual(tree.totalUnreadableCount, 1)
        XCTAssertEqual(tree.unreadablePaths.count, 1)
        XCTAssertEqual(tree.unreadablePaths[0].path, NativeDiskScanTree.normalizePath(lockedDir.path))
        XCTAssertEqual(tree.unreadablePaths[0].errnoCode, EACCES)
        XCTAssertFalse(tree.unreadablePaths[0].isCloudPlaceholder)

        let snap = try XCTUnwrap(tree.snapshot(at: root.path, mode: .allocated))
        XCTAssertTrue(snap.hasIncompleteTotal)
        XCTAssertEqual(snap.scanStatus, .partial)
        let lockedEntry = try XCTUnwrap(snap.entries.first { $0.name == "locked-secret" })
        XCTAssertEqual(lockedEntry.scanStatus, .unavailable)
    }

    // MARK: - 7. Cloud Dataless Placeholders & Cross-Device Boundary

    func testCloudDatalessPlaceholdersSkippedAndCrossDeviceIgnored() async throws {
        let rootPath = "/synthetic/root"
        let rootEntry = RawDirEntry(
            name: "root",
            kind: .directory,
            allocatedBytes: 0,
            apparentBytes: 0,
            device: 100,
            inode: 1,
            linkCount: 2,
            flags: 0
        )

        let reader = SyntheticDirectoryReader(
            rootEntry: rootEntry,
            listings: [
                rootPath: .success(
                    RawDirListing(
                        entries: [
                            // Normal resident file
                            RawDirEntry(name: "local.bin", kind: .file, allocatedBytes: 4096, apparentBytes: 3000, device: 100, inode: 10, linkCount: 1, flags: 0),
                            // Cloud-only dataless file (must be skipped)
                            RawDirEntry(name: "icloud-movie.mov", kind: .file, allocatedBytes: 0, apparentBytes: 5_000_000_000, device: 100, inode: 11, linkCount: 1, flags: RawDirEntry.sfDatalessFlag),
                            // Cloud-only dataless directory (must NOT descend, marked unavailable)
                            RawDirEntry(name: "iCloudFolder", kind: .directory, allocatedBytes: 0, apparentBytes: 0, device: 100, inode: 12, linkCount: 2, flags: RawDirEntry.sfDatalessFlag),
                            // Mounted external volume on a different st_dev (must NOT cross!)
                            RawDirEntry(name: "MountedDisk", kind: .directory, allocatedBytes: 0, apparentBytes: 0, device: 200, inode: 13, linkCount: 2, flags: 0),
                        ],
                        entryErrors: [],
                        usedBulkAPI: true
                    )
                ),
                // If the scanner mistakenly descended into iCloudFolder or MountedDisk, these giant files would be counted!
                "\(rootPath)/iCloudFolder": .success(
                    RawDirListing(entries: [
                        RawDirEntry(name: "fetched.bin", kind: .file, allocatedBytes: 999_999, apparentBytes: 999_999, device: 100, inode: 99, linkCount: 1, flags: 0),
                    ])
                ),
                "\(rootPath)/MountedDisk": .success(
                    RawDirListing(entries: [
                        RawDirEntry(name: "other-vol.bin", kind: .file, allocatedBytes: 888_888, apparentBytes: 888_888, device: 200, inode: 98, linkCount: 1, flags: 0),
                    ])
                ),
            ]
        )

        let scanner = LiveNativeDiskScanner(dirReader: reader)
        let tree = try await scanner.startScan(rootPath: rootPath).resultTask.value

        XCTAssertEqual(tree.totalAllocatedBytes, 4096)
        XCTAssertEqual(tree.totalApparentBytes, 3000)
        XCTAssertEqual(tree.totalFiles, 1)
        XCTAssertEqual(tree.skippedCloudCount, 2)
        XCTAssertTrue(tree.isIncomplete)
        XCTAssertEqual(tree.unreadablePaths.count, 1)
        XCTAssertTrue(tree.unreadablePaths[0].isCloudPlaceholder)
        XCTAssertEqual(tree.unreadablePaths[0].path, "\(rootPath)/iCloudFolder")
    }

    // MARK: - 8. Cooperative Cancellation & Progress Streaming Off MainActor

    func testCooperativeCancellationStopsPromptlyAndStreamsProgress() async throws {
        let root = try makeTempDir(tag: "cancel")
        defer { try? FileManager.default.removeItem(at: root) }

        // Create 40 subdirectories so delayed scan takes ~300ms+ if not cancelled
        for i in 0..<40 {
            let sub = root.appendingPathComponent("sub-\(i)", isDirectory: true)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            try Data(repeating: 0x01, count: 1024).write(to: sub.appendingPathComponent("a.bin"))
        }

        let scanner = LiveNativeDiskScanner()
        let options = NativeDiskScanOptions(
            workerCount: 2,
            useBulkAPI: true,
            progressIntervalMilliseconds: 20,
            heartbeatIntervalMilliseconds: 50,
            perDirectoryDelayMilliseconds: 25
        )
        let handle = scanner.startScan(rootPath: root.path, options: options)

        let startedAt = CFAbsoluteTimeGetCurrent()
        let consumer = Task<Bool, Never> {
            var localSawProgress = false
            for await event in handle.progressStream {
                localSawProgress = true
                if event.scannedDirectories >= 2 {
                    handle.cancel()
                    break
                }
            }
            return localSawProgress
        }

        // Failsafe cancel if stream finishes early
        let cancelFallback = Task {
            try? await Task.sleep(for: .milliseconds(120))
            handle.cancel()
        }

        do {
            _ = try await handle.resultTask.value
            XCTFail("Expected scan to throw CancellationError after cancel()")
        } catch is CancellationError {
            // expected!
        }

        cancelFallback.cancel()
        let sawProgress = await consumer.value
        let elapsed = CFAbsoluteTimeGetCurrent() - startedAt
        XCTAssertTrue(sawProgress, "Expected at least one progress event before cancellation")
        XCTAssertLessThan(elapsed, 2.0, "Cancellation must stop promptly")
    }
}
