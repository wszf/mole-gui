import Darwin
import Foundation
import XCTest
@testable import MoleCore

private final class MutableStatusChecker: FullDiskAccessChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var current: FullDiskAccessStatus

    init(_ initial: FullDiskAccessStatus) {
        self.current = initial
    }

    func set(_ next: FullDiskAccessStatus) {
        lock.withLock { current = next }
    }

    func status() -> FullDiskAccessStatus {
        lock.withLock { current }
    }
}

final class FullDiskAccessTests: XCTestCase {
    private var suiteNamesToClean: [String] = []

    override func tearDown() {
        for suite in suiteNamesToClean {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }
        suiteNamesToClean.removeAll()
        super.tearDown()
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        let suite = "com.wszf.MoleCoreTests.fda.\(UUID().uuidString)"
        suiteNamesToClean.append(suite)
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    // MARK: - Checker Tests

    func testDefaultCandidatesOrderAndSafety() {
        let candidates = FullDiskAccessChecker.defaultCandidates(homeDirectory: "/Users/alice")
        XCTAssertEqual(candidates, [
            "/Users/alice/Library/Application Support/com.apple.TCC/TCC.db",
            "/Users/alice/Library/Safari/Bookmarks.plist",
            "/Library/Application Support/com.apple.TCC/TCC.db",
        ])
        for path in candidates {
            XCTAssertFalse(path.hasPrefix("/Volumes/"))
            XCTAssertFalse(path.contains("/.Trash"))
        }
    }

    func testCheckerReturnsGrantedOnFirstReadableCandidate() {
        final class Counter: @unchecked Sendable {
            var visited: [String] = []
        }
        let counter = Counter()
        let checker = FullDiskAccessChecker(
            candidates: ["/a", "/b", "/c"],
            probe: { path in
                counter.visited.append(path)
                return path == "/a" ? .readable : .permissionDenied(EPERM)
            }
        )

        let report = checker.probeReport()
        XCTAssertEqual(report.status, .granted)
        XCTAssertEqual(report.matchedCandidatePath, "/a")
        XCTAssertEqual(counter.visited, ["/a"])
    }

    func testCheckerReturnsDeniedOnEPERMAndEACCES() {
        let epermChecker = FullDiskAccessChecker(
            candidates: ["/a", "/b"],
            probe: { path in
                path == "/a" ? .permissionDenied(EPERM) : .readable
            }
        )
        XCTAssertEqual(epermChecker.status(), .denied)
        XCTAssertEqual(epermChecker.probeReport().matchedCandidatePath, "/a")

        let eaccesChecker = FullDiskAccessChecker(
            candidates: ["/a", "/b"],
            probe: { path in
                path == "/a" ? .permissionDenied(EACCES) : .readable
            }
        )
        XCTAssertEqual(eaccesChecker.status(), .denied)
    }

    func testCheckerFallsThroughOnENOENTToNextCandidate() {
        final class Counter: @unchecked Sendable {
            var visited: [String] = []
        }
        let counter = Counter()
        let checkerGranted = FullDiskAccessChecker(
            candidates: ["/missing1", "/missing2", "/readable3"],
            probe: { path in
                counter.visited.append(path)
                return path == "/readable3" ? .readable : .notFound
            }
        )
        let grantedReport = checkerGranted.probeReport()
        XCTAssertEqual(grantedReport.status, .granted)
        XCTAssertEqual(grantedReport.matchedCandidatePath, "/readable3")
        XCTAssertEqual(counter.visited, ["/missing1", "/missing2", "/readable3"])

        let checkerDenied = FullDiskAccessChecker(
            candidates: ["/missing1", "/denied2", "/readable3"],
            probe: { path in
                switch path {
                case "/missing1": return .notFound
                case "/denied2": return .permissionDenied(EPERM)
                default: return .readable
                }
            }
        )
        let deniedReport = checkerDenied.probeReport()
        XCTAssertEqual(deniedReport.status, .denied)
        XCTAssertEqual(deniedReport.matchedCandidatePath, "/denied2")
    }

    func testCheckerReturnsUnknownWhenAllCandidatesMissing() {
        let checker = FullDiskAccessChecker(
            candidates: ["/missing1", "/missing2", "/missing3"],
            probe: { _ in .notFound }
        )
        let report = checker.probeReport()
        XCTAssertEqual(report.status, .unknown)
        XCTAssertNil(report.matchedCandidatePath)
        XCTAssertNil(report.probeResult)
    }

    func testPosixReadOneByteProbeOnTempFiles() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("molegui-fda-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let readableFile = tempDir.appendingPathComponent("readable.txt")
        try Data("hello".utf8).write(to: readableFile)
        XCTAssertEqual(FullDiskAccessChecker.posixReadOneByteProbe(path: readableFile.path), .readable)

        let missingFile = tempDir.appendingPathComponent("does-not-exist.txt")
        XCTAssertEqual(FullDiskAccessChecker.posixReadOneByteProbe(path: missingFile.path), .notFound)

        let deniedFile = tempDir.appendingPathComponent("denied.txt")
        try Data("secret".utf8).write(to: deniedFile)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: deniedFile.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: deniedFile.path)
        }
        // Skip permission assertion only if running as root (uid 0 bypasses mode 000)
        if geteuid() != 0 {
            let result = FullDiskAccessChecker.posixReadOneByteProbe(path: deniedFile.path)
            if case .permissionDenied(let err) = result {
                XCTAssertTrue(err == EACCES || err == EPERM)
            } else {
                XCTFail("Expected .permissionDenied for chmod 000 file, got \(result)")
            }
        }
    }

    // MARK: - State Persistence & Banner Logic Tests

    @MainActor
    func testStateDismissPerBuildAndReshowsOnNewBuild() {
        let defaults = makeIsolatedDefaults()
        let checker = MutableStatusChecker(.denied)

        let state1 = FullDiskAccessState(checker: checker, userDefaults: defaults, currentBuild: "90")
        XCTAssertEqual(state1.status, .denied)
        XCTAssertTrue(state1.shouldShowOverviewBanner)
        XCTAssertFalse(state1.needsReauthorizationHint)

        // Dismiss for build 90
        state1.dismissBanner()
        XCTAssertFalse(state1.shouldShowOverviewBanner)
        XCTAssertEqual(defaults.string(forKey: FullDiskAccessState.dismissedBuildKey), "90")

        // Relaunch on same build 90 -> remains dismissed
        let stateSameBuild = FullDiskAccessState(checker: checker, userDefaults: defaults, currentBuild: "90")
        XCTAssertEqual(stateSameBuild.status, .denied)
        XCTAssertFalse(stateSameBuild.shouldShowOverviewBanner)

        // Launch on newer build 91 -> banner re-shows
        let stateNextBuild = FullDiskAccessState(checker: checker, userDefaults: defaults, currentBuild: "91")
        XCTAssertEqual(stateNextBuild.status, .denied)
        XCTAssertTrue(stateNextBuild.shouldShowOverviewBanner)
    }

    @MainActor
    func testStateStatusFlipReshowsBannerAndSetsReauthorizationHint() {
        let defaults = makeIsolatedDefaults()
        let checker = MutableStatusChecker(.denied)

        let state = FullDiskAccessState(checker: checker, userDefaults: defaults, currentBuild: "90")
        state.dismissBanner()
        XCTAssertFalse(state.shouldShowOverviewBanner)

        // Flip denied -> granted on same build 90
        checker.set(.granted)
        state.refresh()
        XCTAssertEqual(state.status, .granted)
        XCTAssertEqual(state.lastGrantedBuild, "90")
        XCTAssertEqual(defaults.string(forKey: FullDiskAccessState.lastGrantedBuildKey), "90")
        XCTAssertNil(defaults.string(forKey: FullDiskAccessState.dismissedBuildKey))
        XCTAssertFalse(state.shouldShowOverviewBanner)
        XCTAssertFalse(state.needsReauthorizationHint)

        // Flip granted -> denied on same build 90 (e.g. revoked or signature changed)
        checker.set(.denied)
        state.refresh()
        XCTAssertEqual(state.status, .denied)
        XCTAssertTrue(state.shouldShowOverviewBanner, "Status flip back to denied must re-show banner")
        XCTAssertTrue(state.needsReauthorizationHint, "Previously granted build must trigger reauth hint")
    }

    @MainActor
    func testStateReauthorizationHintAcrossUpdate() {
        let defaults = makeIsolatedDefaults()
        defaults.set("88", forKey: FullDiskAccessState.lastGrantedBuildKey)
        let checker = MutableStatusChecker(.denied)

        let state = FullDiskAccessState(checker: checker, userDefaults: defaults, currentBuild: "91")
        XCTAssertEqual(state.status, .denied)
        XCTAssertTrue(state.needsReauthorizationHint)
        XCTAssertTrue(state.shouldShowOverviewBanner)

        // Once user re-authorizes on build 91, hint clears and lastGrantedBuild updates
        checker.set(.granted)
        state.refresh()
        XCTAssertFalse(state.needsReauthorizationHint)
        XCTAssertFalse(state.shouldShowOverviewBanner)
        XCTAssertEqual(state.lastGrantedBuild, "91")
        XCTAssertEqual(defaults.string(forKey: FullDiskAccessState.lastGrantedBuildKey), "91")
    }

    @MainActor
    func testStateUnknownTreatedAsNonPromptingAndFlipToDeniedShowsBanner() {
        let defaults = makeIsolatedDefaults()
        let checker = MutableStatusChecker(.unknown)

        let state = FullDiskAccessState(checker: checker, userDefaults: defaults, currentBuild: "90")
        XCTAssertEqual(state.status, .unknown)
        XCTAssertFalse(state.shouldShowOverviewBanner)
        XCTAssertFalse(state.needsReauthorizationHint)

        // Even if dismissedBuild was set previously, flipping unknown -> denied re-shows banner
        state.dismissBanner()
        checker.set(.denied)
        state.refresh()
        XCTAssertEqual(state.status, .denied)
        XCTAssertTrue(state.shouldShowOverviewBanner)
    }

    // MARK: - Settings URL Fallback Tests

    func testSettingsURLFallbackListOrderAndOpenChain() {
        XCTAssertEqual(FullDiskAccessSettingsTargets.settingsPaneURLStrings, [
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles",
            "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles",
        ])
        let all = FullDiskAccessSettingsTargets.allCandidateURLs
        XCTAssertEqual(all.count, 4)
        XCTAssertEqual(all[0].absoluteString, "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")
        XCTAssertEqual(all[1].absoluteString, "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles")
        XCTAssertEqual(all[2].path, "/System/Applications/System Settings.app")
        XCTAssertEqual(all[3].path, "/System/Applications/System Preferences.app")

        // Succeeds on first URL without trying fallbacks
        var attemptedFirst: [URL] = []
        let firstOpened = FullDiskAccessSettingsTargets.open { url in
            attemptedFirst.append(url)
            return true
        }
        XCTAssertEqual(firstOpened, all[0])
        XCTAssertEqual(attemptedFirst, [all[0]])

        // Falls through to second pane URL when first fails
        var attemptedSecond: [URL] = []
        let secondOpened = FullDiskAccessSettingsTargets.open { url in
            attemptedSecond.append(url)
            return url == all[1]
        }
        XCTAssertEqual(secondOpened, all[1])
        XCTAssertEqual(attemptedSecond, [all[0], all[1]])

        // Falls through to System Settings.app when both pane URLs fail
        var attemptedThird: [URL] = []
        let thirdOpened = FullDiskAccessSettingsTargets.open { url in
            attemptedThird.append(url)
            return url == all[2]
        }
        XCTAssertEqual(thirdOpened, all[2])
        XCTAssertEqual(attemptedThird, [all[0], all[1], all[2]])

        // Returns nil when all fail
        let noneOpened = FullDiskAccessSettingsTargets.open { _ in false }
        XCTAssertNil(noneOpened)
    }

    // MARK: - DEBUG Hook Parsing Tests

    func testFDADebugHooksParsedOnlyInDebugBuilds() {
        let args = [
            "MoleGUI",
            "-MoleGUIFDAProbe",
            "-MoleGUIFDAForceStatus", "denied",
            "-MoleGUIFDAForceLastGrantedBuild", "88",
        ]

        let debugParsed = DebugHookConfig.parseFDADebugHooks(arguments: args, isDebugBuild: true)
        XCTAssertTrue(debugParsed.runProbe)
        XCTAssertEqual(debugParsed.forcedStatus, .denied)
        XCTAssertEqual(debugParsed.forcedLastGrantedBuild, "88")

        let releaseParsed = DebugHookConfig.parseFDADebugHooks(arguments: args, isDebugBuild: false)
        XCTAssertFalse(releaseParsed.runProbe)
        XCTAssertNil(releaseParsed.forcedStatus)
        XCTAssertNil(releaseParsed.forcedLastGrantedBuild)
    }
}
