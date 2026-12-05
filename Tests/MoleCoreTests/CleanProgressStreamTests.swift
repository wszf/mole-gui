import Darwin
import Foundation
import XCTest
@testable import MoleCore

final class CleanProgressStreamTests: XCTestCase {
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
            let hasMarker = name.contains("molegui-p8-fixture")
                || name.contains("molegui-clean-fixture")
                || name.contains("molegui-clean-test")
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
            guard parent == expectedScratchDir, name.contains("molegui-p8-fixture") else {
                continue
            }
            if fm.fileExists(atPath: std.path) {
                try? fm.removeItem(at: std)
            }
        }
        createdTempDirectories.removeAll()
        super.tearDown()
    }

    private func makeFixtureBatch(
        itemCount: Int,
        sizes: [Int64]? = nil
    ) throws -> (home: URL, items: [CleanPathItem], snapshotPaths: Set<String>, validator: CleanPathValidator) {
        let fm = FileManager.default
        let scratchRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Scratch")
        let home = scratchRoot.appendingPathComponent("molegui-p8-fixture-\(UUID().uuidString.prefix(8))")
        let cacheDir = home.appendingPathComponent("Library/Caches/com.wszf.p8demo")
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        createdTempDirectories.append(home)

        let runTag = UUID().uuidString.prefix(6)
        var items: [CleanPathItem] = []
        var paths = Set<String>()

        for idx in 0..<itemCount {
            let fileName = String(format: "molegui-p8-fixture-%@-%02d.cache", String(runTag), idx)
            let fileURL = cacheDir.appendingPathComponent(fileName)
            let byteCount = Int(sizes?[idx] ?? Int64((idx + 1) * 4096))
            try Data(repeating: UInt8(0x30 + (idx % 10)), count: min(byteCount, 8192)).write(to: fileURL)

            let displayPath = "~/Library/Caches/com.wszf.p8demo/\(fileName)"
            let item = CleanPathItem(
                path: fileURL.path,
                displayPath: displayPath,
                name: fileName,
                sizeBytes: Int64(byteCount),
                section: "User essentials",
                groupKey: "cache:p8demo",
                groupTitle: "P8 Demo Cache",
                risk: .safe,
                riskReason: "测试缓存"
            )
            items.append(item)
            paths.insert(fileURL.path)
        }

        let validator = CleanPathValidator(homeDirectory: home.path, userCacheVarFolderPrefix: nil)
        return (home, items, paths, validator)
    }

    private func registerTrashRecordsForSafeCleanup(_ records: [TrashedItemRecord]) {
        let expectedTrashDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".Trash")
            .standardizedFileURL
            .path
        for rec in records {
            if let tp = rec.trashPath {
                let url = URL(fileURLWithPath: tp).standardizedFileURL
                XCTAssertEqual(url.deletingLastPathComponent().path, expectedTrashDir)
                XCTAssertTrue(
                    url.lastPathComponent.contains("molegui-p8-fixture"),
                    "Trashed fixture name must contain molegui-p8-fixture marker: \(url.lastPathComponent)"
                )
                createdTrashPathsToCleanup.append(url.path)
            }
        }
    }

    // MARK: - 1. Ordered Start+Finish Events & Monotonic Byte Totals

    func testProgressStreamEmitsOrderedStartAndFinishEventsWithMonotonicByteTotals() async throws {
        let sizes: [Int64] = [10_000, 25_000, 40_000, 15_000, 10_000] // Total = 100_000
        let fixture = try makeFixtureBatch(itemCount: 5, sizes: sizes)

        let executor = LiveCleanSelectionExecutor()
        let handle = executor.startExecution(
            items: fixture.items,
            mode: .moveToTrash,
            snapshotPaths: fixture.snapshotPaths,
            validator: fixture.validator,
            runningApps: StaticRunningAppsProvider([]),
            itemDelayMilliseconds: 0,
            heartbeatIntervalMilliseconds: 200
        )

        var events: [CleanExecutionProgress] = []
        for await progress in handle.progressStream {
            events.append(progress)
        }
        let result = await handle.resultTask.value
        registerTrashRecordsForSafeCleanup(result.trashRecords)

        XCTAssertFalse(result.wasCancelled)
        XCTAssertEqual(result.movedCount, 5)
        XCTAssertEqual(result.movedBytes, 100_000)

        let nonHeartbeat = events.filter { !$0.isHeartbeat }
        // Each item emits exactly 1 start event and 1 finish event -> 10 non-heartbeat events.
        XCTAssertEqual(nonHeartbeat.count, 10)

        var lastCompleted = 0
        var lastBytes: Int64 = 0
        for idx in 0..<5 {
            let start = nonHeartbeat[idx * 2]
            let finish = nonHeartbeat[idx * 2 + 1]

            XCTAssertEqual(start.completed, idx)
            XCTAssertEqual(start.total, 5)
            XCTAssertEqual(start.totalBytes, 100_000)
            XCTAssertEqual(start.currentDisplayName, fixture.items[idx].name)
            XCTAssertNotNil(start.currentItemStartedAt)

            XCTAssertEqual(finish.completed, idx + 1)
            XCTAssertEqual(finish.processedBytes, lastBytes + sizes[idx])
            XCTAssertGreaterThanOrEqual(finish.completed, lastCompleted)
            XCTAssertGreaterThan(finish.processedBytes, lastBytes)

            lastCompleted = finish.completed
            lastBytes = finish.processedBytes
        }

        XCTAssertEqual(nonHeartbeat.last?.processedBytes, 100_000)
        XCTAssertEqual(nonHeartbeat.last?.fraction ?? 0, 1.0, accuracy: 0.0001)
        XCTAssertEqual(nonHeartbeat.last?.recentCompletedPaths.count, 5)
    }

    // MARK: - 2. Cooperative Cancel After k Items

    func testCooperativeCancelAfterKItemsPreservesRemainingFilesAndReportsPartialResult() async throws {
        let fixture = try makeFixtureBatch(itemCount: 6, sizes: [10_000, 10_000, 10_000, 10_000, 10_000, 10_000])

        let executor = LiveCleanSelectionExecutor()
        let handle = executor.startExecution(
            items: fixture.items,
            mode: .moveToTrash,
            snapshotPaths: fixture.snapshotPaths,
            validator: fixture.validator,
            runningApps: StaticRunningAppsProvider([]),
            itemDelayMilliseconds: 100,
            heartbeatIntervalMilliseconds: 40
        )

        var cancelledTriggered = false
        for await progress in handle.progressStream {
            if !progress.isHeartbeat && progress.completed == 2 && !cancelledTriggered {
                cancelledTriggered = true
                handle.cancel()
            }
        }

        let result = await handle.resultTask.value
        registerTrashRecordsForSafeCleanup(result.trashRecords)

        XCTAssertTrue(cancelledTriggered)
        XCTAssertTrue(result.wasCancelled)
        XCTAssertEqual(result.movedCount, 2, "Only the 2 items completed before cancel should have been moved")
        XCTAssertEqual(result.trashRecords.count, 2)

        // Verify items 2..5 were NOT touched and remain intact on disk
        let fm = FileManager.default
        for idx in 2..<6 {
            XCTAssertTrue(
                fm.fileExists(atPath: fixture.items[idx].path),
                "Item \(idx) must remain untouched after cooperative cancel"
            )
        }
    }

    // MARK: - 3. Heartbeat Fires When itemDelay Is Injected

    func testHeartbeatEmitsWhileSlowItemIsInFlightAndElapsedAdvances() async throws {
        let fixture = try makeFixtureBatch(itemCount: 2, sizes: [50_000, 50_000])

        let executor = LiveCleanSelectionExecutor()
        let handle = executor.startExecution(
            items: fixture.items,
            mode: .moveToTrash,
            snapshotPaths: fixture.snapshotPaths,
            validator: fixture.validator,
            runningApps: StaticRunningAppsProvider([]),
            itemDelayMilliseconds: 260,
            heartbeatIntervalMilliseconds: 50
        )

        var events: [CleanExecutionProgress] = []
        for await progress in handle.progressStream {
            events.append(progress)
        }

        let result = await handle.resultTask.value
        registerTrashRecordsForSafeCleanup(result.trashRecords)

        XCTAssertEqual(result.movedCount, 2)
        let heartbeats = events.filter(\.isHeartbeat)
        XCTAssertGreaterThanOrEqual(heartbeats.count, 2, "Expected at least 2 heartbeat ticks during slow item delay")

        if let firstHB = heartbeats.first, let lastHB = heartbeats.last {
            XCTAssertGreaterThan(lastHB.elapsed, firstHB.elapsed, "Elapsed time must increase across heartbeats")
        }
    }

    // MARK: - 4. Executor Does Not Require MainActor (Off-Main Execution Guarantee)

    func testExecutorRunsCompletelyOffMainActor() async throws {
        let fixture = try makeFixtureBatch(itemCount: 3, sizes: [8_000, 8_000, 8_000])

        final class ThreadProbeRunningApps: RunningAppsProviding, @unchecked Sendable {
            private let lock = NSLock()
            private var _ranOnMain = false
            var ranOnMain: Bool { lock.withLock { _ranOnMain } }
            func runningBundleIdentifiers() -> Set<String> {
                if pthread_main_np() != 0 {
                    lock.withLock { _ranOnMain = true }
                }
                return []
            }
        }

        let probe = ThreadProbeRunningApps()

        // Execute and consume the stream completely on a detached background task (never touching MainActor).
        let (result, sawAnyMainThreadEvent) = await Task.detached(priority: .userInitiated) {
            let executor = LiveCleanSelectionExecutor()
            let handle = executor.startExecution(
                items: fixture.items,
                mode: .permanentDelete,
                snapshotPaths: fixture.snapshotPaths,
                validator: fixture.validator,
                runningApps: probe,
                itemDelayMilliseconds: 30,
                heartbeatIntervalMilliseconds: 25
            )
            var hitMain = (pthread_main_np() != 0)
            for await _ in handle.progressStream {
                if pthread_main_np() != 0 {
                    hitMain = true
                }
            }
            let res = await handle.resultTask.value
            return (res, hitMain)
        }.value

        XCTAssertFalse(probe.ranOnMain, "Worker must run off the main thread")
        XCTAssertFalse(sawAnyMainThreadEvent, "Executor and stream consumption must not require MainActor")
        XCTAssertEqual(result.movedCount, 3)
        XCTAssertEqual(result.movedBytes, 24_000)
    }

    // MARK: - 5. Live CLI Progress Parsers & DebugHookConfig Delay Parsing

    func testLiveMoleCleanAndPurgeProgressParsersAndDelayHook() {
        let cleanStream = """
        ➤ User essentials
          ✓ User app cache · 50 items, 314.3MB
        ➤ Developer tools
          ✓ Xcode DerivedData · 12 items, 1.2GB
        """
        let cleanProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
            cleanStream,
            estimatedTotalBytes: 2_500_000_000,
            estimatedTotalCategories: 6,
            elapsed: 4.5
        )
        XCTAssertTrue(cleanProgress.isIndeterminate)
        XCTAssertEqual(cleanProgress.completed, 2)
        XCTAssertEqual(cleanProgress.total, 6)
        XCTAssertEqual(cleanProgress.processedBytes, 1_514_300_000)
        XCTAssertEqual(cleanProgress.currentSection, MoleMessageLocalizer.localizeSectionTitle("Developer tools"))
        XCTAssertEqual(cleanProgress.formattedElapsed, "00:04")
        XCTAssertEqual(cleanProgress.recentCompletedPaths.count, 2)

        let cancelledClean = CleanDryRunTextParser.parseExecutionResult(
            cleanStream,
            freeSpaceBefore: 50_000_000_000,
            wasCancelled: true
        )
        XCTAssertTrue(cancelledClean.wasCancelled)
        XCTAssertEqual(cancelledClean.removedBytes, 1_514_300_000)
        XCTAssertEqual(cancelledClean.itemsRemoved, 62)

        let purgeStream = """
        ✓ ~/Projects/alpha/build, 450MB
        ✓ ~/Projects/beta/node_modules, 1.2GB
        """
        let purgeProgress = PurgeDryRunTextParser.parseLiveExecutionProgress(
            purgeStream,
            estimatedTotalCount: 4,
            estimatedTotalBytes: 3_000_000_000,
            elapsed: 65.0
        )
        XCTAssertTrue(purgeProgress.isIndeterminate)
        XCTAssertEqual(purgeProgress.completed, 2)
        XCTAssertEqual(purgeProgress.total, 4)
        XCTAssertEqual(purgeProgress.processedBytes, 1_650_000_000)
        XCTAssertEqual(purgeProgress.formattedElapsed, "01:05")

        let cancelledPurge = PurgeDryRunTextParser.parseExecutionResult(
            purgeStream,
            freeSpaceBefore: 50_000_000_000,
            wasCancelled: true
        )
        XCTAssertTrue(cancelledPurge.wasCancelled)
        XCTAssertEqual(cancelledPurge.removedCount, 2)

        // Delay flag parsing
        XCTAssertEqual(DebugHookConfig.parseCleanProgressDelayMS(arguments: ["MoleGUI"]), 0)
        XCTAssertEqual(DebugHookConfig.parseCleanProgressDelayMS(arguments: ["MoleGUI", "-MoleGUICleanProgressDelayMS", "80"]), 80)
        XCTAssertEqual(DebugHookConfig.parseCleanProgressDelayMS(arguments: ["MoleGUI", "-MoleGUICleanProgressDelayMS", "99999"]), 5000)
        XCTAssertEqual(DebugHookConfig.parseCleanProgressDelayMS(arguments: ["MoleGUI", "-MoleGUICleanProgressDelayMS", "-5"]), 0)
    }
}
