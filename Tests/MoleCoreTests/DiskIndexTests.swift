import Darwin
import Foundation
import MoleCore
import SQLite3
import XCTest

final class DiskIndexTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("molegui-p17-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            // Ensure any chmod 000 test directories are restored before removal
            restorePermissionsRecursively(at: tempRoot)
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    private func restorePermissionsRecursively(at url: URL) {
        let fm = FileManager.default
        if let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: nil) {
            for case let item as URL in enumerator {
                try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: item.path)
            }
        }
        try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }

    // MARK: - 1. Schema Creation & PRAGMA user_version Mismatch Auto-Recreate

    func testSchemaCreateAndVersionMismatchRecreatesDatabase() throws {
        let dbURL = tempRoot.appendingPathComponent("schema-test.sqlite")
        let db1 = try DiskIndexDatabase.openOrCreate(at: dbURL)
        XCTAssertEqual(try db1.readUserVersion(), DiskIndexDatabase.schemaVersion)

        try db1.withTransaction {
            _ = try db1.insertNode(
                explicitID: 0,
                parent: -1,
                name: "root",
                flags: DiskIndexNodeFlags.encode(isDir: true, scanStatus: .complete, category: .other),
                device: 1,
                inode: 1,
                mtimeSec: 100,
                mtimeNsec: 0,
                allocatedBytes: 4096,
                apparentBytes: 100,
                fileCount: 1
            )
        }
        XCTAssertNotNil(try db1.rootNode())
        db1.close()

        // Mutate PRAGMA user_version to simulate an incompatible future/legacy schema
        var rawHandle: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &rawHandle), SQLITE_OK)
        XCTAssertEqual(sqlite3_exec(rawHandle, "PRAGMA user_version = 999;", nil, nil, nil), SQLITE_OK)
        sqlite3_close(rawHandle)

        // openExisting MUST reject mismatched version
        XCTAssertThrowsError(try DiskIndexDatabase.openExisting(at: dbURL))

        // openOrCreate MUST recreate cleanly with current schemaVersion and empty tables
        let db2 = try DiskIndexDatabase.openOrCreate(at: dbURL, resetIfVersionMismatch: true)
        defer { db2.close() }
        XCTAssertEqual(try db2.readUserVersion(), DiskIndexDatabase.schemaVersion)
        XCTAssertNil(try db2.rootNode(), "Recreated DB must not carry stale incompatible rows")
    }

    // MARK: - 2. Bounded Children Paging (80/page), Filter & Category Filter

    func testInsertAndQueryBoundedChildrenPagesAndFilters() throws {
        let dbURL = tempRoot.appendingPathComponent("paging.sqlite")
        let db = try DiskIndexDatabase.openOrCreate(at: dbURL)
        defer { db.close() }

        let rootPath = "/tmp/fake-paging-root"
        try db.withTransaction {
            _ = try db.insertNode(
                explicitID: 0,
                parent: -1,
                name: "fake-paging-root",
                flags: DiskIndexNodeFlags.encode(isDir: true, scanStatus: .complete, category: .other),
                device: 1,
                inode: 10,
                mtimeSec: 1000,
                mtimeNsec: 0,
                allocatedBytes: 0,
                apparentBytes: 0,
                fileCount: 0
            )

            // Insert 205 children: 200 media files + 5 build artifacts
            for i in 1 ... 200 {
                let bytes = Int64(i * 4096)
                let flags = DiskIndexNodeFlags.encode(isDir: false, scanStatus: .complete, category: .media)
                _ = try db.insertNode(
                    explicitID: Int64(i),
                    parent: 0,
                    name: String(format: "photo_%03d.png", i),
                    flags: flags,
                    device: 0,
                    inode: 0,
                    mtimeSec: 0,
                    mtimeNsec: 0,
                    allocatedBytes: bytes,
                    apparentBytes: bytes - 100,
                    fileCount: 1
                )
            }
            for j in 1 ... 5 {
                let bytes = Int64(900_000 + j * 10_000)
                let flags = DiskIndexNodeFlags.encode(isDir: true, scanStatus: .complete, category: .buildArtifacts)
                _ = try db.insertNode(
                    explicitID: Int64(200 + j),
                    parent: 0,
                    name: "build_\(j)",
                    flags: flags,
                    device: 1,
                    inode: UInt64(200 + j),
                    mtimeSec: 1000,
                    mtimeNsec: 0,
                    allocatedBytes: bytes,
                    apparentBytes: bytes,
                    fileCount: Int64(j * 10)
                )
            }

            try db.rollupAncestors(of: [0])
            let stats = try db.countStats()
            let root = try XCTUnwrap(try db.rootNode())
            try db.saveMetadata(
                DiskIndexMetadata(
                    rootPath: rootPath,
                    volumeUUID: "TEST-VOL",
                    rootDevice: 1,
                    fsEventsUUID: nil,
                    fsEventsLastEventID: 0,
                    lastScanAt: Date(),
                    lastAccessedAt: Date(),
                    scanDuration: 0.1,
                    totalFiles: root.fileCount,
                    totalDirectories: stats.storedDirs,
                    totalAllocatedBytes: root.allocatedBytes,
                    totalApparentBytes: root.apparentBytes,
                    totalUnreadableCount: 0,
                    skippedCloudCount: 0,
                    hardLinkDuplicatesSkipped: 0,
                    usedBulkAPI: true,
                    isWholeVolume: false,
                    storedNodeCount: stats.storedNodes,
                    aggregatedFileCount: stats.aggregatedFiles
                )
            )
        }

        // Page 0, 1, 2 (80/page -> 80, 80, 45)
        let page0 = try XCTUnwrap(try db.queryListPage(at: rootPath, mode: .allocated, filterQuery: "", categoryFilter: nil, pageIndex: 0, pageSize: 80))
        XCTAssertEqual(page0.totalMatchingCount, 205)
        XCTAssertEqual(page0.totalPages, 3)
        XCTAssertEqual(page0.entries.count, 80)
        XCTAssertEqual(page0.entries.first?.name, "build_5") // largest allocated

        let page2 = try XCTUnwrap(try db.queryListPage(at: rootPath, mode: .allocated, filterQuery: "", categoryFilter: nil, pageIndex: 2, pageSize: 80))
        XCTAssertEqual(page2.entries.count, 45)
        XCTAssertEqual(page2.entries.last?.name, "photo_001.png")

        // Filter reaching item on page 3 ("photo_001")
        let filtered = try XCTUnwrap(try db.queryListPage(at: rootPath, mode: .allocated, filterQuery: "PHOTO_001", categoryFilter: nil, pageIndex: 0, pageSize: 80))
        XCTAssertEqual(filtered.totalMatchingCount, 1)
        XCTAssertEqual(filtered.entries.first?.name, "photo_001.png")

        // Category filter
        let buildOnly = try XCTUnwrap(try db.queryListPage(at: rootPath, mode: .fileCount, filterQuery: "", categoryFilter: .buildArtifacts, pageIndex: 0, pageSize: 80))
        XCTAssertEqual(buildOnly.totalMatchingCount, 5)
        XCTAssertEqual(buildOnly.entries.first?.name, "build_5")
    }

    // MARK: - 3. Aggregate Bucket & Category Breakdown Correctness

    func testAggregateBucketPreservesExactTotalsAndCategoryBreakdowns() async throws {
        let treeDir = tempRoot.appendingPathComponent("compact-tree", isDirectory: true)
        try FileManager.default.createDirectory(at: treeDir, withIntermediateDirectories: true)

        // Create 2 large files (>= 64 KB) + 30 tiny media/document files (< 64 KB)
        let bigData = Data(repeating: 0xAA, count: 80 * 1024)
        try bigData.write(to: treeDir.appendingPathComponent("hero.mp4"))
        try bigData.write(to: treeDir.appendingPathComponent("archive.zip"))

        let smallData = Data(repeating: 0xBB, count: 1024)
        for i in 1 ... 20 {
            try smallData.write(to: treeDir.appendingPathComponent(String(format: "img_%02d.png", i)))
        }
        for i in 1 ... 10 {
            try smallData.write(to: treeDir.appendingPathComponent(String(format: "doc_%02d.md", i)))
        }

        // Tight compaction policy: minFileBytes = 64 KiB, topFilesPerDirectory = 5
        // -> Keeps 2 large files + top 5 small files = 7 stored files; aggregates 25 small files!
        let dbURL = tempRoot.appendingPathComponent("compact.sqlite")
        let scanner = IndexedDiskScanner()
        let policy = DiskIndexCompactionPolicy(minFileBytes: 64 * 1024, topFilesPerDirectory: 5, topApparentFilesPerDirectory: 0)
        let summary = try scanner.scanSynchronously(
            rootPath: treeDir.path,
            databaseURL: dbURL,
            options: IndexedDiskScanOptions(compactionPolicy: policy, useFSEvents: false, forceFullScan: true)
        )

        // Compare against p14 in-memory scanner for exactness
        let memTree = try await runInMemoryScan(at: treeDir.path)
        XCTAssertEqual(summary.metadata.totalFiles, memTree.totalFiles)
        XCTAssertEqual(summary.metadata.totalAllocatedBytes, memTree.totalAllocatedBytes)
        XCTAssertEqual(summary.metadata.totalApparentBytes, memTree.totalApparentBytes)
        XCTAssertEqual(summary.metadata.aggregatedFileCount, 25)
        XCTAssertEqual(summary.metadata.storedNodeCount, 1 + 7) // root + 7 stored files

        // Query snapshot & category breakdowns from DB
        let session = try DiskIndexQuerySession(databaseURL: dbURL)
        defer { session.close() }
        let (snap, breakdowns) = try XCTUnwrap(try session.snapshotAndBreakdowns(at: treeDir.path, mode: .allocated))

        // Snapshot entries must include the 7 stored files + 1 "其他 25 项" aggregate bucket
        XCTAssertEqual(snap.entries.count, 8)
        let agg = try XCTUnwrap(snap.entries.first(where: { $0.isAggregate }))
        XCTAssertEqual(agg.name, "其他 25 项")
        XCTAssertEqual(agg.fileCount, 25)
        XCTAssertEqual(snap.entries.reduce(Int64(0)) { $0 + $1.size }, memTree.totalAllocatedBytes)
        XCTAssertEqual(snap.entries.reduce(Int64(0)) { $0 + ($1.apparentSize ?? 0) }, memTree.totalApparentBytes)
        XCTAssertEqual(snap.entries.reduce(Int64(0)) { $0 + ($1.fileCount ?? 0) }, memTree.totalFiles)

        // Category breakdowns must sum to 100% of all 32 files (21 media + 10 documents + 1 archive)
        let mediaBreakdown = try XCTUnwrap(breakdowns.first(where: { $0.category == .media }))
        let docBreakdown = try XCTUnwrap(breakdowns.first(where: { $0.category == .documents }))
        let archBreakdown = try XCTUnwrap(breakdowns.first(where: { $0.category == .archives }))
        XCTAssertEqual(mediaBreakdown.itemCount, 21)
        XCTAssertEqual(docBreakdown.itemCount, 10)
        XCTAssertEqual(archBreakdown.itemCount, 1)
    }

    // MARK: - 4. Exact Equality vs In-Memory p14 Scanner (3 Modes, Hard Links, Symlinks, Sparse, Unreadable)

    func testEqualityAgainstInMemoryScannerAcrossAllThreeMeasureModes() async throws {
        let fixture = tempRoot.appendingPathComponent("parity-fixture", isDirectory: true)
        let repoDir = fixture.appendingPathComponent("my-repo", isDirectory: true)
        let gitDir = repoDir.appendingPathComponent(".git", isDirectory: true)
        let mediaDir = fixture.appendingPathComponent("media", isDirectory: true)
        let secretDir = fixture.appendingPathComponent("locked", isDirectory: true)
        let outsideDir = tempRoot.appendingPathComponent("outside-target", isDirectory: true)

        for d in [fixture, repoDir, gitDir, mediaDir, secretDir, outsideDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }

        // Normal file + hard link (must count bytes once, files twice — matching p14!)
        let origFile = mediaDir.appendingPathComponent("clip.mp4")
        try Data(repeating: 0x33, count: 120_000).write(to: origFile)
        try FileManager.default.linkItem(at: origFile, to: mediaDir.appendingPathComponent("clip-hardlink.mp4"))

        // Sparse file: 8 MiB apparent, 0 allocated blocks
        let sparseURL = fixture.appendingPathComponent("sparse.img")
        FileManager.default.createFile(atPath: sparseURL.path, contents: nil)
        let fh = try FileHandle(forWritingTo: sparseURL)
        try fh.truncate(atOffset: 8 * 1024 * 1024)
        try fh.close()

        // Symlink to outside 500 KB file (must NOT be followed!)
        let outsideBig = outsideDir.appendingPathComponent("outside.bin")
        try Data(repeating: 0x55, count: 500_000).write(to: outsideBig)
        try FileManager.default.createSymbolicLink(
            at: fixture.appendingPathComponent("link-to-outside"),
            withDestinationURL: outsideDir
        )

        // Repo source file
        try Data(repeating: 0x41, count: 8192).write(to: repoDir.appendingPathComponent("main.swift"))
        try Data(repeating: 0x42, count: 4096).write(to: gitDir.appendingPathComponent("HEAD"))

        // Unreadable directory (chmod 000)
        try Data(repeating: 0x99, count: 4096).write(to: secretDir.appendingPathComponent("hidden.txt"))
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: secretDir.path)

        let memTree = try await runInMemoryScan(at: fixture.path)
        let dbURL = tempRoot.appendingPathComponent("parity.sqlite")
        let idxSummary = try IndexedDiskScanner().scanSynchronously(
            rootPath: fixture.path,
            databaseURL: dbURL,
            options: IndexedDiskScanOptions(compactionPolicy: .standard, useFSEvents: false, forceFullScan: true)
        )

        XCTAssertEqual(idxSummary.metadata.totalAllocatedBytes, memTree.totalAllocatedBytes)
        XCTAssertEqual(idxSummary.metadata.totalApparentBytes, memTree.totalApparentBytes)
        XCTAssertEqual(idxSummary.metadata.totalFiles, memTree.totalFiles)
        XCTAssertEqual(idxSummary.metadata.hardLinkDuplicatesSkipped, 1)
        XCTAssertEqual(idxSummary.metadata.hardLinkDuplicatesSkipped, memTree.hardLinkDuplicatesSkipped)
        XCTAssertEqual(idxSummary.metadata.totalUnreadableCount, memTree.totalUnreadableCount)
        XCTAssertGreaterThanOrEqual(idxSummary.metadata.totalUnreadableCount, 1)

        // Verify all 3 measure modes match p14 snapshots & classification (my-repo -> .codeRepo via .git hint!)
        let session = try DiskIndexQuerySession(databaseURL: dbURL)
        defer { session.close() }

        for mode in DiskMeasureMode.allCases {
            let memSnap = try XCTUnwrap(memTree.snapshot(at: fixture.path, mode: mode))
            let (idxSnap, _) = try XCTUnwrap(try session.snapshotAndBreakdowns(at: fixture.path, mode: mode))
            XCTAssertEqual(idxSnap.totalMetricValue(for: mode), memSnap.totalMetricValue(for: mode), "Mode \(mode) mismatch")
            XCTAssertEqual(idxSnap.scanStatus, memSnap.scanStatus)
            XCTAssertEqual(idxSnap.entries.first?.name, memSnap.entries.first?.name, "Top entry mismatch for \(mode)")
            let idxRepo = try XCTUnwrap(idxSnap.entries.first(where: { $0.name == "my-repo" }))
            XCTAssertEqual(idxRepo.resolvedCategory, .codeRepo)
        }
    }

    // MARK: - 5. Incremental Update (Add/Modify/Delete File & Dir, Unchanged Subtree Reused)

    func testIncrementalUpdateMtimeWalkAndFSEventsReuseUnchangedSubtrees() async throws {
        let root = tempRoot.appendingPathComponent("incr-root", isDirectory: true)
        let stableDir = root.appendingPathComponent("stable-branch", isDirectory: true)
        let stableSub = stableDir.appendingPathComponent("nested", isDirectory: true)
        let changingDir = root.appendingPathComponent("changing-branch", isDirectory: true)
        let doomedDir = root.appendingPathComponent("doomed-dir", isDirectory: true)

        for d in [root, stableDir, stableSub, changingDir, doomedDir] {
            try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        try Data(repeating: 0x11, count: 16_384).write(to: stableSub.appendingPathComponent("keep.dat"))
        try Data(repeating: 0x22, count: 8_192).write(to: changingDir.appendingPathComponent("edit.txt"))
        try Data(repeating: 0x33, count: 8_192).write(to: changingDir.appendingPathComponent("remove.txt"))
        try Data(repeating: 0x44, count: 12_288).write(to: doomedDir.appendingPathComponent("bye.bin"))

        let dbURL = tempRoot.appendingPathComponent("incr.sqlite")
        let scanner = IndexedDiskScanner()

        // Initial full scan
        let initial = try scanner.scanSynchronously(
            rootPath: root.path,
            databaseURL: dbURL,
            options: IndexedDiskScanOptions(useFSEvents: false, forceFullScan: true)
        )
        XCTAssertEqual(initial.strategy, .fullScan)
        XCTAssertEqual(initial.metadata.totalFiles, 4)

        // Mutate: add file, modify file (atomic replace updates dir mtime), delete file, add dir, delete dir
        try Data(repeating: 0x55, count: 32_768).write(to: changingDir.appendingPathComponent("added.bin"))
        try Data(repeating: 0x66, count: 24_576).write(to: changingDir.appendingPathComponent("edit.txt"), options: .atomic)
        try FileManager.default.removeItem(at: changingDir.appendingPathComponent("remove.txt"))
        try FileManager.default.removeItem(at: doomedDir)
        let newSub = changingDir.appendingPathComponent("fresh-sub", isDirectory: true)
        try FileManager.default.createDirectory(at: newSub, withIntermediateDirectories: true)
        try Data(repeating: 0x77, count: 16_384).write(to: newSub.appendingPathComponent("brand-new.dat"))

        // Incremental mtime-walk rescan (stable-branch & stable-branch/nested MUST be reused!)
        let incr = try scanner.scanSynchronously(
            rootPath: root.path,
            databaseURL: dbURL,
            options: IndexedDiskScanOptions(useFSEvents: false, forceFullScan: false)
        )
        XCTAssertEqual(incr.strategy, .mtimeWalk)
        XCTAssertGreaterThanOrEqual(incr.reusedDirectoryCount, 2, "Unchanged stable-branch & nested must be reused")

        // Verify incremental result equals a fresh in-memory scan byte-for-byte
        let truth = try await runInMemoryScan(at: root.path)
        XCTAssertEqual(incr.metadata.totalFiles, truth.totalFiles)
        XCTAssertEqual(incr.metadata.totalAllocatedBytes, truth.totalAllocatedBytes)
        XCTAssertEqual(incr.metadata.totalApparentBytes, truth.totalApparentBytes)

        // Now test FSEvents-driven incremental update (injected mock FSEvents reader)
        // Perform an in-place file modification (does NOT change dir mtime!) and report via FSEvents
        let fh = try FileHandle(forWritingTo: changingDir.appendingPathComponent("edit.txt"))
        try fh.seekToEnd()
        try fh.write(contentsOf: Data(repeating: 0x88, count: 40_960))
        try fh.close()

        let mockFSE = StubFSEventsReader(
            uuid: "MOCK-VOL-UUID",
            currentID: 200,
            replayChanged: [changingDir.path],
            replaySubtrees: [],
            requiresFallback: false
        )
        // Seed stored FSEvents cursor in DB metadata so mock replay activates
        let db = try DiskIndexDatabase.openExisting(at: dbURL)
        let oldMeta = try XCTUnwrap(try db.loadMetadata())
        try db.withTransaction {
            try db.saveMetadata(
                DiskIndexMetadata(
                    rootPath: oldMeta.rootPath,
                    volumeUUID: oldMeta.volumeUUID,
                    rootDevice: oldMeta.rootDevice,
                    fsEventsUUID: "MOCK-VOL-UUID",
                    fsEventsLastEventID: 100,
                    lastScanAt: oldMeta.lastScanAt,
                    lastAccessedAt: oldMeta.lastAccessedAt,
                    scanDuration: oldMeta.scanDuration,
                    totalFiles: oldMeta.totalFiles,
                    totalDirectories: oldMeta.totalDirectories,
                    totalAllocatedBytes: oldMeta.totalAllocatedBytes,
                    totalApparentBytes: oldMeta.totalApparentBytes,
                    totalUnreadableCount: oldMeta.totalUnreadableCount,
                    skippedCloudCount: oldMeta.skippedCloudCount,
                    hardLinkDuplicatesSkipped: oldMeta.hardLinkDuplicatesSkipped,
                    usedBulkAPI: oldMeta.usedBulkAPI,
                    isWholeVolume: oldMeta.isWholeVolume,
                    storedNodeCount: oldMeta.storedNodeCount,
                    aggregatedFileCount: oldMeta.aggregatedFileCount
                )
            )
        }
        db.close()

        let fseScanner = IndexedDiskScanner(fsEventsReader: mockFSE)
        let fseIncr = try fseScanner.scanSynchronously(
            rootPath: root.path,
            databaseURL: dbURL,
            options: IndexedDiskScanOptions(useFSEvents: true, forceFullScan: false)
        )
        XCTAssertEqual(fseIncr.strategy, .fsEvents)
        XCTAssertGreaterThanOrEqual(fseIncr.reusedDirectoryCount, 2)
        let truthAfterInPlace = try await runInMemoryScan(at: root.path)
        XCTAssertEqual(fseIncr.metadata.totalAllocatedBytes, truthAfterInPlace.totalAllocatedBytes)
        XCTAssertEqual(fseIncr.metadata.totalApparentBytes, truthAfterInPlace.totalApparentBytes)
    }

    // MARK: - 6. Removal & Restore Patch Ancestors Accurately

    func testRemovalAndRestoreUpdateIndexAncestorsWithoutFullRescan() async throws {
        let root = tempRoot.appendingPathComponent("removal-root", isDirectory: true)
        let subA = root.appendingPathComponent("subA", isDirectory: true)
        let subB = root.appendingPathComponent("subB", isDirectory: true)
        try FileManager.default.createDirectory(at: subA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: subB, withIntermediateDirectories: true)

        let fileA = subA.appendingPathComponent("big.bin")
        let fileB = subB.appendingPathComponent("stay.bin")
        try Data(repeating: 0xAA, count: 65_536).write(to: fileA)
        try Data(repeating: 0xBB, count: 32_768).write(to: fileB)

        let dbURL = tempRoot.appendingPathComponent("removal.sqlite")
        let scanner = IndexedDiskScanner()
        let before = try scanner.scanSynchronously(
            rootPath: root.path,
            databaseURL: dbURL,
            options: IndexedDiskScanOptions(useFSEvents: false, forceFullScan: true)
        )
        XCTAssertEqual(before.metadata.totalFiles, 2)

        // Simulate moving subA out (to a temp "trash" dir inside tempRoot)
        let fakeTrash = tempRoot.appendingPathComponent("fake-trash-subA", isDirectory: true)
        try FileManager.default.moveItem(at: subA, to: fakeTrash)

        let afterRemove = try XCTUnwrap(try scanner.applyRemovedPaths([subA.path], databaseURL: dbURL))
        let truthRemoved = try await runInMemoryScan(at: root.path)
        XCTAssertEqual(afterRemove.totalFiles, 1)
        XCTAssertEqual(afterRemove.totalAllocatedBytes, truthRemoved.totalAllocatedBytes)
        XCTAssertEqual(afterRemove.totalApparentBytes, truthRemoved.totalApparentBytes)

        // Simulate Undo restore moving subA back
        try FileManager.default.moveItem(at: fakeTrash, to: subA)
        let afterRestore = try XCTUnwrap(try scanner.applyRestoredPaths([subA.path], databaseURL: dbURL))
        let truthRestored = try await runInMemoryScan(at: root.path)
        XCTAssertEqual(afterRestore.totalFiles, 2)
        XCTAssertEqual(afterRestore.totalAllocatedBytes, truthRestored.totalAllocatedBytes)
        XCTAssertEqual(afterRestore.totalApparentBytes, truthRestored.totalApparentBytes)
    }

    // MARK: - 7. Prune & Clear Only Touch Index Directory (Strict Safety Guard)

    func testPruneAndClearStrictlyStayInsideIndexDirectory() throws {
        let idxDir = tempRoot.appendingPathComponent("index-store", isDirectory: true)
        let outsideDir = tempRoot.appendingPathComponent("outside-user-data", isDirectory: true)
        try FileManager.default.createDirectory(at: idxDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideDir, withIntermediateDirectories: true)

        let outsideFile = outsideDir.appendingPathComponent("precious.sqlite")
        try Data("do-not-touch".utf8).write(to: outsideFile)

        // Symlink inside index dir pointing to outsideFile MUST be refused!
        let escapingLink = idxDir.appendingPathComponent("escape.sqlite")
        try FileManager.default.createSymbolicLink(at: escapingLink, withDestinationURL: outsideFile)

        let manager = DiskIndexManager(indexDirectoryURL: idxDir)

        // Must refuse outside file and escaping symlink
        XCTAssertThrowsError(try manager.deleteIndex(at: outsideFile))
        XCTAssertThrowsError(try manager.deleteIndex(at: escapingLink))
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))

        // Create 2 real index DBs: one 45 days old, one fresh today
        let dirOld = tempRoot.appendingPathComponent("scan-old", isDirectory: true)
        let dirFresh = tempRoot.appendingPathComponent("scan-fresh", isDirectory: true)
        try FileManager.default.createDirectory(at: dirOld, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dirFresh, withIntermediateDirectories: true)
        try Data(repeating: 0x01, count: 4096).write(to: dirOld.appendingPathComponent("a.bin"))
        try Data(repeating: 0x02, count: 4096).write(to: dirFresh.appendingPathComponent("b.bin"))

        let dbOldURL = manager.databaseURL(forRoot: dirOld.path)
        let dbFreshURL = manager.databaseURL(forRoot: dirFresh.path)
        let scanner = IndexedDiskScanner()
        _ = try scanner.scanSynchronously(rootPath: dirOld.path, databaseURL: dbOldURL, options: IndexedDiskScanOptions(useFSEvents: false, forceFullScan: true))
        _ = try scanner.scanSynchronously(rootPath: dirFresh.path, databaseURL: dbFreshURL, options: IndexedDiskScanOptions(useFSEvents: false, forceFullScan: true))

        // Age dbOld's lastAccessedAt to 45 days ago
        let oldDB = try DiskIndexDatabase.openExisting(at: dbOldURL)
        oldDB.touchLastAccessedAt(Date().addingTimeInterval(-45 * 86_400))
        oldDB.close()

        // Remove the escaping symlink before testing clearAllIndexes so only real DBs remain
        try FileManager.default.removeItem(at: escapingLink)

        // Prune with 30-day policy -> removes dbOld, keeps dbFresh
        let pruneRes = manager.pruneIfNeeded(policy: DiskIndexPrunePolicy(maxAgeDays: 30, maxTotalBytes: 2 * 1024 * 1024 * 1024))
        XCTAssertEqual(pruneRes.removedCount, 1)
        XCTAssertEqual(pruneRes.remainingCount, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbOldURL.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dbFreshURL.path))

        // Clear all -> removes remaining dbFresh, leaves outsideFile untouched
        let (clearedCount, _) = try manager.clearAllIndexes()
        XCTAssertEqual(clearedCount, 1)
        XCTAssertTrue(manager.listIndexes().isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: outsideFile.path))
    }

    // MARK: - 8. Whole-Volume Firmlink & Safety Skip Policy

    func testWholeVolumeFirmlinkAndSkipPolicy() {
        // Scanning `/`: MUST skip firmlink duplicate /System/Volumes/Data, /Volumes, /dev, /.vol
        XCTAssertTrue(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/System/Volumes/Data", scanRoot: "/"))
        XCTAssertTrue(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/System/Volumes/Data/Users", scanRoot: "/"))
        XCTAssertTrue(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/Volumes", scanRoot: "/"))
        XCTAssertTrue(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/Volumes/External", scanRoot: "/"))
        XCTAssertTrue(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/dev", scanRoot: "/"))
        XCTAssertTrue(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/.vol", scanRoot: "/"))

        // Scanning `/`: MUST allow canonical user/system/swap paths read-only
        XCTAssertFalse(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/Users", scanRoot: "/"))
        XCTAssertFalse(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/Applications", scanRoot: "/"))
        XCTAssertFalse(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/Library", scanRoot: "/"))
        XCTAssertFalse(WholeVolumeScanPolicy.shouldSkipDirectory(path: "/private/var/vm", scanRoot: "/"))

        // FSEvents path normalization maps /System/Volumes/Data/Users/foo -> /Users/foo when root is `/`
        XCTAssertEqual(
            WholeVolumeScanPolicy.normalizeFSEventPath("/System/Volumes/Data/Users/alice/Downloads/", forScanRoot: "/"),
            "/Users/alice/Downloads"
        )
    }

    // MARK: - Helpers

    private func runInMemoryScan(at path: String) async throws -> NativeDiskScanTree {
        try await LiveNativeDiskScanner().startScan(rootPath: path).resultTask.value
    }
}

private struct StubFSEventsReader: FSEventsHistoryReading {
    let uuid: String?
    let currentID: UInt64
    let replayChanged: Set<String>
    let replaySubtrees: Set<String>
    let requiresFallback: Bool

    func currentCursor(forPath path: String, device: UInt64) -> (uuid: String?, eventID: UInt64) {
        (uuid, currentID)
    }

    func replayChanges(
        rootPath: String,
        device: UInt64,
        storedUUID: String?,
        sinceEventID: UInt64,
        timeoutSeconds: TimeInterval,
        shouldCancel: @escaping @Sendable () -> Bool
    ) -> FSEventsReplayResult {
        FSEventsReplayResult(
            isAvailable: true,
            requiresFallbackWalk: requiresFallback || storedUUID != uuid,
            changedDirectories: replayChanged,
            mustScanSubtrees: replaySubtrees,
            latestEventID: currentID,
            volumeUUID: uuid
        )
    }
}
