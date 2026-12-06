import CoreGraphics
import Darwin
import Foundation
import XCTest
@testable import MoleCore

final class MockMoleRunner: MoleRunning, @unchecked Sendable {
    private let lock = NSLock()
    private var recordedCalls: [[String]] = []
    private let handler: @Sendable ([String]) throws -> MoleCommandResult

    init(handler: @escaping @Sendable ([String]) throws -> MoleCommandResult) {
        self.handler = handler
    }

    var calls: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return recordedCalls
    }

    func binaryPath() -> String? { "/mock/bin/mo" }

    func run(arguments: [String], onOutput: (@Sendable (String) -> Void)?) async throws -> MoleCommandResult {
        guard PathSafety.validateArguments(arguments) else {
            throw MoleRunnerError.blockedUnsafeArguments(arguments)
        }
        lock.withLock {
            recordedCalls.append(arguments)
        }
        let result = try handler(arguments)
        if !result.stdout.isEmpty {
            onOutput?(result.stdout)
        }
        return result
    }
}

final class MoleCoreTests: XCTestCase {
    private func repoRootURL() -> URL {
        // Tests/MoleCoreTests/MoleCoreTests.swift -> repo root
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadResearchSample(_ filename: String) throws -> String {
        let url = repoRootURL()
            .appendingPathComponent("Tests/Fixtures/mole-samples")
            .appendingPathComponent(filename)
        return try String(contentsOf: url, encoding: .utf8)
    }

    // MARK: - ANSI & ByteSize

    func testANSIStripperAndSpinnerCollapse() {
        let raw = "\u{001B}[32m✓\u{001B}[0m Done\r\n\r⠖ Scanning...\r⠲ Scanning ~/Projects\r⚙ System  90/128 GB RAM"
        let cleaned = ANSIStripper.clean(raw)
        XCTAssertTrue(cleaned.contains("✓ Done"))
        XCTAssertTrue(cleaned.contains("⚙ System  90/128 GB RAM"))
        XCTAssertFalse(cleaned.contains("\u{001B}"))
    }

    func testByteSizeParserAndFormatter() {
        XCTAssertEqual(ByteSizeParser.parseBytes("314.3MB"), 314_300_000)
        XCTAssertEqual(ByteSizeParser.parseBytes("1.11GB"), 1_110_000_000)
        XCTAssertEqual(ByteSizeParser.parseBytes("766KB"), 766_000)
        XCTAssertEqual(ByteSizeParser.parseBytes("0B"), 0)
        XCTAssertEqual(ByteSizeParser.parseBytes("22.37GB"), 22_370_000_000)
        XCTAssertNil(ByteSizeParser.parseBytes("N/A (Steam-managed)"))
        XCTAssertNil(ByteSizeParser.parseBytes("--"))

        XCTAssertEqual(ByteSizeParser.formatDecimal(994_662_584_320), "995 GB")
        XCTAssertEqual(ByteSizeParser.formatDecimal(18_429_603_904), "18.4 GB")
        XCTAssertEqual(ByteSizeParser.formatDecimal(314_300_000), "314 MB")
    }

    // MARK: - JSON Parsers against Tests/Fixtures/mole-samples/*

    func testStatusJSONParserOnResearchSample() throws {
        let raw = try loadResearchSample("mole_status.json")
        let snapshot = try StatusJSONParser.parse(raw)
        XCTAssertEqual(snapshot.healthScore, 69)
        XCTAssertEqual(snapshot.cpu.coreCount, 16)
        XCTAssertEqual(snapshot.cpu.perCore.count, 16)
        XCTAssertEqual(snapshot.disks.count, 1)
        let disk = try XCTUnwrap(snapshot.primaryDisk)
        XCTAssertEqual(disk.mount, "/")
        XCTAssertEqual(disk.total, 994_662_584_320)
        XCTAssertEqual(disk.used, 976_232_980_416)
        XCTAssertEqual(disk.free, 18_429_603_904)
        XCTAssertGreaterThan(disk.usedPercent, 98.0)
        XCTAssertEqual(snapshot.batteries.first?.percent, 80)
        XCTAssertEqual(snapshot.topProcesses.count, 5)
    }

    func testAnalyzeJSONParserOnResearchSample() throws {
        let raw = try loadResearchSample("mole_analyze_overview.json")
        let snapshot = try AnalyzeJSONParser.parse(raw)
        XCTAssertEqual(snapshot.scanStatus, .partial)
        XCTAssertTrue(snapshot.overview)
        XCTAssertEqual(snapshot.entries.count, 15)
        XCTAssertEqual(snapshot.totalSize, 42_646_312_467)

        let unavailable = snapshot.entries.filter { $0.scanStatus == .unavailable }
        XCTAssertEqual(unavailable.count, 3)
        let partial = snapshot.entries.filter { $0.scanStatus == .partial }
        XCTAssertEqual(partial.count, 1)
        XCTAssertEqual(partial.first?.name, "System Library")
    }

    func testUninstallListJSONParserOnResearchSample() throws {
        let raw = try loadResearchSample("mole_uninstall_list.json")
        let apps = try UninstallListJSONParser.parse(raw)
        XCTAssertGreaterThan(apps.count, 50)
        let xcode = try XCTUnwrap(apps.first(where: { $0.name == "Xcode" }))
        XCTAssertEqual(xcode.bundleId, "com.apple.dt.Xcode")
        XCTAssertEqual(xcode.sizeBytes, 4_200_000_000)

        let steamApp = try XCTUnwrap(apps.first(where: { $0.name == "Hades" }))
        XCTAssertNil(steamApp.sizeBytes)
    }

    func testHistoryJSONParser() throws {
        let sample = """
        {
          "logs": {"operations": "/tmp/operations.log", "deletions": "/tmp/deletions.log"},
          "limit": 20,
          "sessions": [
            {
              "command": "clean-dry-run",
              "run_id": "20261204223345-67185",
              "attribution": "run",
              "started_at": "2026-12-04 22:33:45",
              "ended_at": "2026-12-04 22:35:01",
              "items": 12,
              "size": "1.25GB",
              "operation_count": 110,
              "failed_tasks": 0,
              "actions": {"removed": 0, "trashed": 0, "skipped": 110, "failed": 0, "rebuilt": 0, "other": 0}
            }
          ],
          "deletions": [
            {
              "timestamp": "2026-12-04 22:34:00",
              "command": "clean",
              "action": "removed",
              "path": "/Users/alice/Library/Caches/demo",
              "size": "42.5MB",
              "status": "ok"
            }
          ]
        }
        """
        let history = try HistoryJSONParser.parse(sample)
        XCTAssertEqual(history.sessions.count, 1)
        XCTAssertEqual(history.sessions.first?.command, "clean-dry-run")
        XCTAssertEqual(history.deletions.count, 1)
        XCTAssertEqual(history.deletions.first?.size, "42.5MB")
    }

    // MARK: - Text Parsers

    func testCleanDryRunTextParserOnResearchSample() throws {
        let raw = try loadResearchSample("mole_clean_dry_run_debug.txt")
        let report = CleanDryRunTextParser.parse(raw)

        XCTAssertEqual(report.freeSpaceText, "17.30GB")
        XCTAssertTrue(report.whitelistSummary?.contains("25 core patterns") == true)
        XCTAssertFalse(report.notes.isEmpty)
        XCTAssertGreaterThanOrEqual(report.sections.count, 5)

        let userEssentials = try XCTUnwrap(report.sections.first(where: { $0.title == "User essentials" }))
        XCTAssertEqual(userEssentials.items.count, 2)
        XCTAssertEqual(userEssentials.items[0].name, "User app cache")
        XCTAssertEqual(userEssentials.items[0].itemCount, 50)
        XCTAssertEqual(userEssentials.items[0].sizeBytes, 314_300_000)
        XCTAssertEqual(userEssentials.items[0].riskLevel, .safe)
        XCTAssertFalse(userEssentials.items[0].keptNotes.isEmpty)

        let appCaches = try XCTUnwrap(report.sections.first(where: { $0.title == "App caches" }))
        let helpCache = try XCTUnwrap(appCaches.items.first(where: { $0.name == "macOS Help system cache" }))
        XCTAssertEqual(helpCache.riskLevel, .caution)
        let crashData = try XCTUnwrap(appCaches.items.first(where: { $0.name == "Crash reporter data" }))
        XCTAssertEqual(crashData.riskLevel, .review)

        let browsers = try XCTUnwrap(report.sections.first(where: { $0.title == "Browsers" }))
        XCTAssertTrue(browsers.nothingToClean)

        let devTools = try XCTUnwrap(report.sections.first(where: { $0.title == "Developer tools" }))
        XCTAssertTrue(devTools.items.contains(where: { $0.name == "npm cache" && $0.wouldCleanOnly }))
        XCTAssertTrue(devTools.items.contains(where: { $0.name == "npm cache directory" && $0.sizeBytes == 216_700_000 }))
        XCTAssertTrue(report.hasUnmeasuredItems)
    }

    func testCleanExecutionResultParser() {
        let output = """
        Clean Your Mac
        ➤ User essentials
          ✓ User app cache · 50 items, 314.3MB
        ======================================================================
        Cleanup complete
        Removed: 932.7MB · 173 items
        Free space: 18.23GB (+932.7MB)
        ======================================================================
        """
        let result = CleanDryRunTextParser.parseExecutionResult(output, freeSpaceBefore: 17_300_000_000)
        XCTAssertEqual(result.removedBytes, 932_700_000)
        XCTAssertEqual(result.itemsRemoved, 173)
        XCTAssertEqual(result.freeSpaceAfter, 18_230_000_000)
    }

    func testPurgeDryRunTextParser() {
        let sample = """
        ○ DRY RUN MODE, No project artifacts will be removed
        Purge Project Artifacts
        ✓ [DRY RUN] ~/Projects/alpha/build, 22.37GB
        ✓ [DRY RUN] ~/Projects/beta/node_modules, 412.5MB
        ⚠ Skipped ~/Projects/active/.build (in use; stop what has it open)
        Would free approximately: 22.78GB
        """
        let report = PurgeDryRunTextParser.parse(sample)
        XCTAssertEqual(report.items.count, 2)
        XCTAssertEqual(report.items[0].path, "~/Projects/alpha/build")
        XCTAssertEqual(report.items[0].sizeBytes, 22_370_000_000)
        XCTAssertEqual(report.skippedItems.count, 1)
        XCTAssertEqual(report.summarySizeBytes, 22_780_000_000)
    }

    func testInstallerDryRunTextParser() {
        let sample = """
        ○ DRY RUN MODE, No installer files will be removed
        Select Installers to Remove · 0B, 0 selected
        ➤ ○ Example.dmg                           235.3MB | Downloads 
          ○ Example-0.2.0-macOS-arm64.zip              2.3MB | Downloads 
          ○ sample-installer-1.0.dmg          122.9MB | Downloads 
        """
        let report = InstallerDryRunTextParser.parse(sample, homeDirectory: "/Users/test")
        XCTAssertEqual(report.items.count, 3)
        XCTAssertEqual(report.items[0].fileName, "Example.dmg")
        XCTAssertEqual(report.items[0].sizeBytes, 235_300_000)
        XCTAssertEqual(report.items[0].resolvedPath, "/Users/test/Downloads/Example.dmg")
        XCTAssertEqual(report.totalBytes, 360_500_000)
    }

    func testOptimizeDryRunTextParser() {
        let sample = """
        Optimize
        ○ DRY RUN MODE, No files will be modified
        ⚙ System  90/128 GB RAM | 868/926 GB Disk | Uptime 22d
        Performance diagnosis
          ✓ No sustained high-CPU bottleneck detected
        ➤ Finder Cache Refresh
          ○ QuickLook thumbnails refreshed
          ○ Icon services cache rebuilt
        ➤ Shared File Lists
          - Shared file lists not readable
        ➤ Launch Agents Cleanup
          ◎ Launch Agent com.example.agent: program missing
        ======================================================================
        Dry Run Complete, No Changes Made
        Would apply 2 optimizations
        11 unchanged | 1 skipped | 3 unavailable | 1 need attention
        """
        let report = OptimizeDryRunTextParser.parse(sample)
        XCTAssertEqual(report.wouldApplyCount, 2)
        XCTAssertEqual(report.diagnosisLines.count, 1)
        XCTAssertEqual(report.tasks.count, 4)
        XCTAssertEqual(report.tasks[0].state, .willApply)
        XCTAssertEqual(report.tasks[2].state, .skippedOrUnavailable)
        XCTAssertEqual(report.tasks[3].state, .attention)
    }

    // MARK: - Treemap Layout

    func testSquarifiedTreemapCoversBoundsAndKeepsUnavailableEntries() throws {
        let raw = try loadResearchSample("mole_analyze_overview.json")
        let snapshot = try AnalyzeJSONParser.parse(raw)
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 400)
        let tiles = SquarifiedTreemap.layout(entries: snapshot.entries, in: bounds)

        XCTAssertEqual(tiles.count, snapshot.entries.count)
        for tile in tiles {
            XCTAssertGreaterThan(tile.rect.width, 0)
            XCTAssertGreaterThan(tile.rect.height, 0)
            XCTAssertGreaterThanOrEqual(tile.rect.minX, bounds.minX - 0.5)
            XCTAssertGreaterThanOrEqual(tile.rect.minY, bounds.minY - 0.5)
            XCTAssertLessThanOrEqual(tile.rect.maxX, bounds.maxX + 0.5)
            XCTAssertLessThanOrEqual(tile.rect.maxY, bounds.maxY + 0.5)
        }
        // Unavailable entries must still appear
        XCTAssertEqual(tiles.filter { $0.entry.scanStatus == .unavailable }.count, 3)
    }

    func testSquarifiedTreemapDegenerateTinyTilesNeverProduceNullOrInfiniteInset() {
        // Reproduces the real-world crash condition: a 79 GB entry next to tiny MB/KB entries and size-0 unavailable entries.
        let entries: [AnalyzeEntry] = [
            AnalyzeEntry(scanStatus: .complete, name: "Xcode Simulators", path: "/Users/test/Devices", size: 79_356_948_480, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "Applications", path: "/Applications", size: 27_870_965_760, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "Gradle Cache", path: "/Users/test/.gradle", size: 7_281_438_720, isDir: true),
            AnalyzeEntry(scanStatus: .partial, name: "System Library", path: "/Library", size: 5_168_701_440, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "iOS Backups", path: "/Users/test/Backup", size: 6_447_602, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "Tiny Cache", path: "/Users/test/Tiny", size: 12_000, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "Single Byte", path: "/Users/test/Byte", size: 1, isDir: false),
            AnalyzeEntry(scanStatus: .unavailable, name: "Home", path: "/Users/test", size: 0, isDir: true),
            AnalyzeEntry(scanStatus: .unavailable, name: "User Library", path: "/Users/test/Library", size: 0, isDir: true),
        ]

        for bounds in [
            CGRect(x: 0, y: 0, width: 850, height: 390),
            CGRect(x: 0, y: 0, width: 120, height: 60),
            CGRect(x: 0, y: 0, width: 4, height: 4),
            CGRect.zero,
            CGRect.null,
        ] {
            let tiles = SquarifiedTreemap.layout(entries: entries, in: bounds)
            for tile in tiles {
                XCTAssertFalse(tile.rect.isNull)
                XCTAssertFalse(tile.rect.isInfinite)
                XCTAssertTrue(tile.rect.origin.x.isFinite && tile.rect.origin.y.isFinite)
                XCTAssertTrue(tile.rect.width.isFinite && tile.rect.height.isFinite)
                XCTAssertGreaterThanOrEqual(tile.rect.width, 0)
                XCTAssertGreaterThanOrEqual(tile.rect.height, 0)

                if let inset = tile.safeInsetRect(maxInset: 2.5, minimumDimension: 1.5) {
                    XCTAssertFalse(inset.isNull)
                    XCTAssertFalse(inset.isInfinite)
                    XCTAssertTrue(inset.midX.isFinite && inset.midY.isFinite)
                    XCTAssertGreaterThanOrEqual(inset.width, 0.5)
                    XCTAssertGreaterThanOrEqual(inset.height, 0.5)
                }
            }
        }

        // Explicitly verify a sliver rect narrower than 5pt never yields CGRect.null or infinite midX/midY
        let sliver = TreemapTile(
            entry: entries[4],
            rect: CGRect(x: 100, y: 20, width: 3.0, height: 40.0),
            colorIndex: 0,
            share: 0.0001
        )
        let inset = sliver.safeInsetRect(maxInset: 2.5, minimumDimension: 1.5)
        XCTAssertNotNil(inset)
        XCTAssertTrue(inset!.midX.isFinite && inset!.midY.isFinite)
        XCTAssertGreaterThan(inset!.width, 0)

        // Sub-pixel sliver should safely return nil instead of null/infinite
        let subPixel = TreemapTile(
            entry: entries[6],
            rect: CGRect(x: 100, y: 20, width: 0.4, height: 10.0),
            colorIndex: 0,
            share: 0.0
        )
        XCTAssertNil(subPixel.safeInsetRect(maxInset: 2.5, minimumDimension: 1.5))
    }

    // MARK: - Safety Guards & Mock Runner

    func testExternalVolumeSafetyGuards() async {
        XCTAssertTrue(PathSafety.isExternalVolume("/Volumes/ExternalSSD"))
        XCTAssertTrue(PathSafety.isExternalVolume("/Volumes"))
        XCTAssertFalse(PathSafety.isExternalVolume("/Users/alice"))

        XCTAssertFalse(PathSafety.validateArguments(["clean", "--external", "/Volumes/SSD"]))
        XCTAssertFalse(PathSafety.validateArguments(["purge", "/Volumes/SSD/proj"]))
        XCTAssertTrue(PathSafety.validateArguments(["analyze", "--json", "/Volumes/SSD"]))
        XCTAssertTrue(PathSafety.validateArguments(["clean", "--dry-run"]))

        let mock = MockMoleRunner { _ in MoleCommandResult(exitCode: 0, stdout: "", stderr: "") }
        do {
            _ = try await mock.run(arguments: ["clean", "--external", "/Volumes/USB"])
            XCTFail("Expected safety guard to block --external")
        } catch let err as MoleRunnerError {
            if case .blockedUnsafeArguments = err {
                // expected
            } else {
                XCTFail("Unexpected error: \(err)")
            }
        } catch {
            XCTFail("Unexpected error type: \(error)")
        }
        XCTAssertTrue(mock.calls.isEmpty)
    }

    func testProcessGroupCancellationTerminatesGrandchildren() async throws {
        // Spawns a benign shell that starts a grandchild `sleep 30`, echoes its PID, then waits.
        final class PIDBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value: pid_t = 0
            func set(_ p: pid_t) { lock.withLock { value = p } }
            func get() -> pid_t { lock.withLock { value } }
        }
        let pidBox = PIDBox()

        let task = Task {
            try await ProcessGroupExecutor.run(
                executablePath: "/bin/sh",
                arguments: ["-c", "sleep 30 & echo $!; wait"],
                environment: ["PATH": "/usr/bin:/bin"]
            ) { chunk in
                let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                if let p = Int32(trimmed), p > 0 {
                    pidBox.set(p)
                }
            }
        }

        // Wait up to 2s for grandchild PID to be printed
        let deadline = Date().addingTimeInterval(2.0)
        while pidBox.get() == 0 && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        let grandchildPID = pidBox.get()
        XCTAssertGreaterThan(grandchildPID, 0, "Expected grandchild sleep PID to be reported")

        // Cancel the task and ensure the entire process group (including grandchild) is terminated
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected MoleRunnerError.cancelled")
        } catch MoleRunnerError.cancelled {
            // expected
        } catch is CancellationError {
            // expected
        }

        // Give OS a brief moment to reap the terminated grandchild
        try await Task.sleep(for: .milliseconds(350))
        let stillAlive = Darwin.kill(grandchildPID, 0) == 0
        XCTAssertFalse(stillAlive, "Grandchild process \(grandchildPID) must be terminated when parent task is cancelled")
        XCTAssertEqual(MoleProcessRegistry.shared.activeCount, 0)
    }

    func testDiskInfoPurgeableIsNilWhenOmittedInJSON() throws {
        let json = """
        {
          "disks": [
            {
              "mount": "/",
              "device": "/dev/disk3s1s1",
              "used": 900000000000,
              "total": 1000000000000,
              "used_percent": 90.0,
              "fstype": "apfs",
              "external": false,
              "smart_status": "verified"
            }
          ]
        }
        """
        let snapshot = try StatusJSONParser.parse(json)
        let disk = try XCTUnwrap(snapshot.primaryDisk)
        XCTAssertNil(disk.purgeable)
    }

    func testMoleMessageLocalizerTranslatesKnownMoleOutputs() {
        XCTAssertEqual(
            MoleMessageLocalizer.localizeWhitelist("Whitelist: 25 core patterns active"),
            "已启用 25 条核心白名单保护规则"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeWhitelist("Whitelist: 25 core + 4 custom patterns active"),
            "已启用 25 条核心 + 4 条自定义白名单保护规则"
        )
        XCTAssertTrue(
            MoleMessageLocalizer.localizeCleanNote("Trash · skipped, grant Full Disk Access to your terminal")
                .contains("废纸篓已跳过")
        )
        XCTAssertTrue(
            MoleMessageLocalizer.localizeCleanNote("System caches need sudo, run sudo -v && mo clean --dry-run for full preview")
                .contains("管理员权限")
        )
        XCTAssertEqual(MoleMessageLocalizer.localizeCategoryTitle("User app cache"), "用户应用缓存")
        XCTAssertEqual(MoleMessageLocalizer.localizeBatteryStatus("AC"), "外接电源")
    }

    func testMoleMessageLocalizerTranslatesRealOptimizeOutputs() {
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeSystemSummary("System  53/128 GB RAM | 852/926 GB Disk | Uptime 23d"),
            "系统概况：内存 53/128 GB ｜ 磁盘 852/926 GB ｜ 已运行 23 天"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDiagnosis("No sustained high-CPU bottleneck detected"),
            "未检测到持续高 CPU 占用瓶颈"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDiagnosis("Likely bottleneck: syspolicyd · ~101.1% CPU"),
            "检测到潜在性能瓶颈：syspolicyd · 约 101.1% CPU"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDiagnosis("Would offer detach for 2 mounted image(s)"),
            "发现 2 个已挂载磁盘映像（执行优化时可协助推出）"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeSummaryLine("9 unchanged | 1 skipped | 2 unavailable | 1 need attention | 2 failed"),
            "9 项无需改动 ｜ 1 项已跳过 ｜ 2 项不可用 ｜ 1 项需关注 ｜ 2 项检查失败"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("QuickLook thumbnails refreshed"),
            "刷新快速查看（QuickLook）缩略图缓存"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("Icon services cache rebuilt"),
            "重建系统图标服务缓存"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("DNS cache refreshed"),
            "刷新系统 DNS 缓存"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("All preference files valid"),
            "所有偏好设置文件均完整有效"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("Login items all healthy (5 checked)"),
            "所有登录项状态正常（已检查 5 项）"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("Notification Center database is healthy (4KB)"),
            "通知中心数据库状态正常（4KB）"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("Knowledge database is healthy (14.6MB)"),
            "系统使用知识库状态正常（14.6MB）"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("Launch Agent io.fig.launcher: program missing at /Applications/Fig.app/Contents/MacOS/fig_desktop"),
            "启动代理 io.fig.launcher：目标程序已不存在（/Applications/Fig.app/Contents/MacOS/fig_desktop）"
        )
        XCTAssertEqual(
            MoleMessageLocalizer.localizeOptimizeDetail("3 Launch Agent(s) point at a missing program · left in ~/Library/LaunchAgents"),
            "共有 3 个启动代理指向不存在的程序，已保留于 ~/Library/LaunchAgents（请手动核查）"
        )
    }
}
