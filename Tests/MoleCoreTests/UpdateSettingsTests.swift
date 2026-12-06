import Foundation
import XCTest
@testable import MoleCore

final class UpdateSettingsTests: XCTestCase {
    private let zhLocale = Locale(identifier: "zh_CN")
    private let shanghaiTZ = TimeZone(identifier: "Asia/Shanghai") ?? TimeZone(secondsFromGMT: 8 * 3600)!

    func testVersionDisplayFormatting() {
        XCTAssertEqual(
            UpdateSettingsFormatter.versionDisplay(shortVersion: "1.1.0", buildNumber: "142"),
            "1.1.0（build 142）"
        )
        XCTAssertEqual(
            UpdateSettingsFormatter.versionDisplay(shortVersion: " 1.2.3 ", buildNumber: " 200 "),
            "1.2.3（build 200）"
        )
        XCTAssertEqual(
            UpdateSettingsFormatter.versionDisplay(shortVersion: "1.1.0", buildNumber: "   "),
            "1.1.0"
        )
        XCTAssertEqual(
            UpdateSettingsFormatter.versionDisplay(shortVersion: nil, buildNumber: "10"),
            "未知版本（build 10）"
        )
        XCTAssertEqual(
            UpdateSettingsFormatter.versionDisplay(shortVersion: "", buildNumber: nil),
            "未知版本"
        )
    }

    func testLastCheckDisplayFormatting() {
        // Fixed reference time: 2026-12-07 14:30:00 +08:00
        var comps = DateComponents()
        comps.calendar = Calendar(identifier: .gregorian)
        comps.timeZone = shanghaiTZ
        comps.year = 2026
        comps.month = 12
        comps.day = 7
        comps.hour = 14
        comps.minute = 30
        comps.second = 0
        let now = comps.date!

        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(date: nil, now: now, locale: zhLocale, timeZone: shanghaiTZ),
            "尚未检查"
        )

        // Within 60 seconds -> 刚刚
        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(
                date: now.addingTimeInterval(-25),
                now: now,
                locale: zhLocale,
                timeZone: shanghaiTZ
            ),
            "刚刚"
        )

        // Minutes ago
        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(
                date: now.addingTimeInterval(-5 * 60),
                now: now,
                locale: zhLocale,
                timeZone: shanghaiTZ
            ),
            "5 分钟前（14:25）"
        )

        // Hours ago
        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(
                date: now.addingTimeInterval(-3 * 3600),
                now: now,
                locale: zhLocale,
                timeZone: shanghaiTZ
            ),
            "3 小时前（11:30）"
        )

        // Days ago (< 7 days)
        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(
                date: now.addingTimeInterval(-2 * 86_400),
                now: now,
                locale: zhLocale,
                timeZone: shanghaiTZ
            ),
            "2 天前（12-05 14:30）"
        )

        // 7+ days ago -> absolute yyyy-MM-dd HH:mm
        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(
                date: now.addingTimeInterval(-10 * 86_400),
                now: now,
                locale: zhLocale,
                timeZone: shanghaiTZ
            ),
            "2026-11-27 14:30"
        )

        // Future timestamp (clock skew) -> absolute yyyy-MM-dd HH:mm
        XCTAssertEqual(
            UpdateSettingsFormatter.lastCheckDisplay(
                date: now.addingTimeInterval(3600),
                now: now,
                locale: zhLocale,
                timeZone: shanghaiTZ
            ),
            "2026-12-07 15:30"
        )
    }

    func testUpdateDebugHooksParsedOnlyInDebugBuilds() {
        let args = [
            "MoleGUI",
            "-MoleGUIFeedURL", "http://127.0.0.1:8765/appcast.xml",
            "-MoleGUICheckForUpdatesOnLaunch",
            "-MoleGUICheckForUpdatesInBackgroundOnLaunch",
        ]

        let debugParsed = DebugHookConfig.parseUpdateDebugHooks(arguments: args, isDebugBuild: true)
        XCTAssertEqual(debugParsed.feedURLOverride, "http://127.0.0.1:8765/appcast.xml")
        XCTAssertTrue(debugParsed.checkForUpdatesOnLaunch)
        XCTAssertTrue(debugParsed.checkForUpdatesInBackgroundOnLaunch)

        // Release builds MUST ignore all update debug hooks unconditionally.
        let releaseParsed = DebugHookConfig.parseUpdateDebugHooks(arguments: args, isDebugBuild: false)
        XCTAssertNil(releaseParsed.feedURLOverride)
        XCTAssertFalse(releaseParsed.checkForUpdatesOnLaunch)
        XCTAssertFalse(releaseParsed.checkForUpdatesInBackgroundOnLaunch)
    }

    func testFeedURLOverrideValidation() {
        XCTAssertEqual(
            DebugHookConfig.validatedFeedURLOverride("  https://example.com/appcast.xml  "),
            "https://example.com/appcast.xml"
        )
        XCTAssertEqual(
            DebugHookConfig.validatedFeedURLOverride("http://localhost:8000/appcast.xml"),
            "http://localhost:8000/appcast.xml"
        )
        XCTAssertEqual(
            DebugHookConfig.validatedFeedURLOverride("file:///tmp/appcast.xml"),
            "file:///tmp/appcast.xml"
        )
        XCTAssertNil(DebugHookConfig.validatedFeedURLOverride(nil))
        XCTAssertNil(DebugHookConfig.validatedFeedURLOverride("   "))
        XCTAssertNil(DebugHookConfig.validatedFeedURLOverride("not-a-url"))
        XCTAssertNil(DebugHookConfig.validatedFeedURLOverride("javascript:alert(1)"))
        XCTAssertNil(DebugHookConfig.validatedFeedURLOverride("http://"))
    }
}
