import Foundation
import XCTest
@testable import MoleCore

private actor MockTrashRemover: TrashRemoving {
    private(set) var recordedTrashedPaths: [String] = []

    func moveToTrash(items: [RelatedFile], allowlist: UninstallPathAllowlist) async -> TrashRemovalResult {
        var trashed: [String] = []
        var skipped: [TrashSkippedItem] = []
        var freed: Int64 = 0

        for item in items {
            if let reason = LiveTrashRemover.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                continue
            }
            trashed.append(item.path)
            freed += item.sizeBytes
        }

        recordedTrashedPaths.append(contentsOf: trashed)

        return TrashRemovalResult(trashedPaths: trashed, skipped: skipped, freedBytes: freed)
    }
}

final class UninstallerTests: XCTestCase {
    private var tempRoot: URL!
    private var fakeHome: URL!
    private var allowlist: UninstallPathAllowlist!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoleCoreUninstallerTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
        fakeHome = base.appendingPathComponent("Users/tester", isDirectory: true)
        try FileManager.default.createDirectory(at: fakeHome, withIntermediateDirectories: true)
        allowlist = UninstallPathAllowlist(homeDirectory: fakeHome.path, rootPrefix: tempRoot.path)
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    // MARK: - Helpers

    @discardableResult
    private func createFile(relativeTo base: URL, _ relPath: String, content: String = "synthetic-payload") throws -> URL {
        let url = base.appendingPathComponent(relPath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(content.utf8).write(to: url)
        return url
    }

    @discardableResult
    private func createFakeBundle(
        at bundleURL: URL,
        bundleID: String,
        displayName: String,
        executable: String,
        version: String = "2.1.0"
    ) throws -> URL {
        let plistURL = bundleURL.appendingPathComponent("Contents/Info.plist")
        try FileManager.default.createDirectory(at: plistURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let dict: [String: Any] = [
            "CFBundleIdentifier": bundleID,
            "CFBundleDisplayName": displayName,
            "CFBundleName": displayName,
            "CFBundleExecutable": executable,
            "CFBundleShortVersionString": version,
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: dict, format: .xml, options: 0)
        try data.write(to: plistURL)

        let binaryURL = bundleURL.appendingPathComponent("Contents/MacOS/\(executable)")
        try FileManager.default.createDirectory(at: binaryURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 2048).write(to: binaryURL)
        return bundleURL
    }

    // MARK: - 1. Path Safety Allowlist

    func testPathAllowlistPermitsAllowedUserAndSystemLocations() {
        let allowedSamples = [
            fakeHome.appendingPathComponent("Applications/QuillForge.app").path,
            fakeHome.appendingPathComponent("Library/Application Support/QuillForge").path,
            fakeHome.appendingPathComponent("Library/Caches/com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Library/HTTPStorages/com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Library/WebKit/com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Library/Cookies/com.acme.quillforge.binarycookies").path,
            fakeHome.appendingPathComponent("Library/Preferences/com.acme.quillforge.plist").path,
            fakeHome.appendingPathComponent("Library/Preferences/ByHost/com.acme.quillforge.1234.plist").path,
            fakeHome.appendingPathComponent("Library/Containers/com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Library/Group Containers/TEAM123.com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Library/Saved Application State/com.acme.quillforge.savedState").path,
            fakeHome.appendingPathComponent("Library/Autosave Information/com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Library/Logs/QuillForge").path,
            fakeHome.appendingPathComponent("Library/LaunchAgents/com.acme.quillforge.agent.plist").path,
            fakeHome.appendingPathComponent("Library/Application Scripts/com.acme.quillforge").path,
            tempRoot.appendingPathComponent("Applications/QuillForge.app").path,
            tempRoot.appendingPathComponent("Library/Caches/com.acme.quillforge").path,
            tempRoot.appendingPathComponent("private/var/db/receipts/com.acme.quillforge.bom").path,
        ]

        for sample in allowedSamples {
            XCTAssertTrue(
                allowlist.isPathAllowedForRemoval(sample),
                "Expected allowed path to pass: \(sample) — reason: \(allowlist.validationFailureReason(for: sample) ?? "none")"
            )
        }

        // Also verify default live-root allowlist accepts both `/private/var/db/receipts` and `/var/db/receipts`
        let liveAllowlist = UninstallPathAllowlist(homeDirectory: "/Users/mockuser")
        XCTAssertTrue(liveAllowlist.isPathAllowedForRemoval("/private/var/db/receipts/com.acme.quillforge.bom"))
        XCTAssertTrue(liveAllowlist.isPathAllowedForRemoval("/var/db/receipts/com.acme.quillforge.plist"))
        XCTAssertFalse(liveAllowlist.isPathAllowedForRemoval("/private/var/db/receipts"))
        XCTAssertFalse(liveAllowlist.isPathAllowedForRemoval("/Users/otheruser/Library/Caches/com.acme.quillforge"))
    }

    func testPathAllowlistRejectsDangerousPathsAndRootDirectories() throws {
        let deniedSamples = [
            "/Volumes/ExternalDrive/QuillForge.app",
            tempRoot.appendingPathComponent("Volumes/Backup/QuillForge.app").path,
            "/System/Applications/Safari.app",
            tempRoot.appendingPathComponent("System/Library/CoreServices/Finder.app").path,
            "/usr/local/bin/quill",
            tempRoot.appendingPathComponent("usr/bin/something").path,
            tempRoot.appendingPathComponent("Users/anotheruser/Library/Caches/com.acme.quillforge").path,
            fakeHome.appendingPathComponent("Documents/Important.txt").path,
            fakeHome.appendingPathComponent("Desktop/Notes.md").path,
            fakeHome.appendingPathComponent("Library").path,
            fakeHome.appendingPathComponent("Library/Caches").path,
            fakeHome.appendingPathComponent("Library/Application Support").path,
            tempRoot.appendingPathComponent("Applications").path,
            fakeHome.appendingPathComponent("Library/Caches/../../Documents/secret").path,
        ]

        for sample in deniedSamples {
            XCTAssertFalse(
                allowlist.isPathAllowedForRemoval(sample),
                "Expected dangerous path to be rejected: \(sample)"
            )
        }

        // Also test a symlink inside an allowed directory pointing to `/System/Library`
        let cachesDir = fakeHome.appendingPathComponent("Library/Caches", isDirectory: true)
        try FileManager.default.createDirectory(at: cachesDir, withIntermediateDirectories: true)
        let escapingLink = cachesDir.appendingPathComponent("com.evil.symlink")
        try FileManager.default.createSymbolicLink(atPath: escapingLink.path, withDestinationPath: "/System/Library")
        XCTAssertFalse(allowlist.isPathAllowedForRemoval(escapingLink.path))
    }

    // MARK: - 2. System / Apple / Protected App Guard

    func testSystemAppProtectionGuardsAppleSystemMoleAndExternalApps() {
        XCTAssertTrue(SystemAppProtection.assess(path: "/System/Applications/Calculator.app", bundleIdentifier: "com.apple.calculator").isProtected)
        XCTAssertTrue(SystemAppProtection.assess(path: "/Applications/Safari.app", bundleIdentifier: "com.apple.Safari").isProtected)
        XCTAssertTrue(SystemAppProtection.assess(path: "/Applications/MoleGUI.app", bundleIdentifier: "com.wszf.MoleGUI").isProtected)
        // The official tw93 Mole.app is a regular third-party app and may be uninstalled.
        let officialMole = SystemAppProtection.assess(path: "/Applications/Mole.app", bundleIdentifier: "com.tw93.MoleApp")
        XCTAssertFalse(officialMole.isProtected)
        XCTAssertNil(officialMole.reason)
        XCTAssertTrue(SystemAppProtection.assess(path: "/Volumes/SSD/ThirdParty.app", bundleIdentifier: "com.acme.thirdparty").isProtected)

        let thirdParty = SystemAppProtection.assess(path: "/Applications/QuillForge.app", bundleIdentifier: "com.acme.quillforge")
        XCTAssertFalse(thirdParty.isProtected)
        XCTAssertNil(thirdParty.reason)
    }

    // MARK: - 3. Conservative Name Matching (No False Positives)

    func testConservativeNameMatcherRejectsGenericAndShortNames() {
        XCTAssertFalse(AppMatchProfile.isSafeNameToken("Notes"))
        XCTAssertFalse(AppMatchProfile.isSafeNameToken("Mail"))
        XCTAssertFalse(AppMatchProfile.isSafeNameToken("Helper"))
        XCTAssertFalse(AppMatchProfile.isSafeNameToken("App"))
        XCTAssertFalse(AppMatchProfile.isSafeNameToken("App Helper"))
        XCTAssertFalse(AppMatchProfile.isSafeNameToken("Foo"))
        XCTAssertTrue(AppMatchProfile.isSafeNameToken("QuillForge"))
        XCTAssertTrue(AppMatchProfile.isSafeNameToken("Pixel Synth"))

        let genericNamedApp = InstalledApp(
            name: "Notes",
            bundleIdentifier: "com.tinydev.notesbox",
            executableName: "Helper",
            path: tempRoot.appendingPathComponent("Applications/Notes.app").path
        )
        let profile = AppMatchProfile(app: genericNamedApp)
        XCTAssertTrue(profile.safeAppNames.isEmpty)
        XCTAssertTrue(profile.safeExecutableNames.isEmpty)
        XCTAssertNil(profile.matchEntryName("Notes", allowNameMatch: true, allowExecutableMatch: true))
        XCTAssertNil(profile.matchEntryName("Helper", allowNameMatch: true, allowExecutableMatch: true))
        XCTAssertNotNil(profile.matchEntryName("com.tinydev.notesbox.plist", allowNameMatch: true, allowExecutableMatch: true))
    }

    // MARK: - 4. Full Synthetic Related-File Discovery

    func testRelatedFileScannerFindsAllCategoriesAndRespectsVendorSubfolders() async throws {
        let appURL = tempRoot.appendingPathComponent("Applications/QuillForge.app")
        try createFakeBundle(
            at: appURL,
            bundleID: "com.nebula.quillforge",
            displayName: "QuillForge",
            executable: "QuillForgeBin"
        )

        // User domain leftovers across all AppCleaner categories
        let appSupportDirect = try createFile(relativeTo: fakeHome, "Library/Application Support/QuillForge/settings.json")
        let vendorTarget = try createFile(relativeTo: fakeHome, "Library/Application Support/Nebula/QuillForge/db.sqlite")
        let vendorSibling = try createFile(relativeTo: fakeHome, "Library/Application Support/Nebula/OtherNebulaApp/keep.dat")
        let caches = try createFile(relativeTo: fakeHome, "Library/Caches/com.nebula.quillforge/cache.bin")
        let httpStorage = try createFile(relativeTo: fakeHome, "Library/HTTPStorages/com.nebula.quillforge/cookies.db")
        let webkit = try createFile(relativeTo: fakeHome, "Library/WebKit/com.nebula.quillforge/web.db")
        let cookies = try createFile(relativeTo: fakeHome, "Library/Cookies/com.nebula.quillforge.binarycookies")
        let prefs = try createFile(relativeTo: fakeHome, "Library/Preferences/com.nebula.quillforge.plist")
        let byHost = try createFile(relativeTo: fakeHome, "Library/Preferences/ByHost/com.nebula.quillforge.ABCDEF.plist")
        let container = try createFile(relativeTo: fakeHome, "Library/Containers/com.nebula.quillforge/Data/file.txt")
        let groupContainer = try createFile(relativeTo: fakeHome, "Library/Group Containers/TEAM99.com.nebula.quillforge/shared.db")
        let savedState = try createFile(relativeTo: fakeHome, "Library/Saved Application State/com.nebula.quillforge.savedState/window.plist")
        let autosave = try createFile(relativeTo: fakeHome, "Library/Autosave Information/com.nebula.quillforge.plist")
        let logs = try createFile(relativeTo: fakeHome, "Library/Logs/QuillForge/runtime.log")
        let diag = try createFile(relativeTo: fakeHome, "Library/Logs/DiagnosticReports/QuillForgeBin-2026-12-05.ips")
        let crash = try createFile(relativeTo: fakeHome, "Library/Application Support/CrashReporter/QuillForge_1234.plist")
        let scripts = try createFile(relativeTo: fakeHome, "Library/Application Scripts/com.nebula.quillforge/run.scpt")

        // LaunchAgent matched via plist ProgramArguments reference even with an opaque filename
        let launchAgentPlist: [String: Any] = [
            "Label": "com.nebula.quillforge.updater",
            "ProgramArguments": [appURL.path + "/Contents/MacOS/QuillForgeBin"],
        ]
        let launchAgentData = try PropertyListSerialization.data(fromPropertyList: launchAgentPlist, format: .xml, options: 0)
        let launchAgentURL = fakeHome.appendingPathComponent("Library/LaunchAgents/opaque.helper.plist")
        try FileManager.default.createDirectory(at: launchAgentURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try launchAgentData.write(to: launchAgentURL)

        // System-domain items & receipts (must be discovered and marked needsAdmin = true)
        let sysDaemon = try createFile(relativeTo: tempRoot, "Library/LaunchDaemons/com.nebula.quillforge.daemon.plist")
        let receiptBom = try createFile(relativeTo: tempRoot, "private/var/db/receipts/com.nebula.quillforge.bom")
        let receiptPlist = try createFile(relativeTo: tempRoot, "private/var/db/receipts/com.nebula.quillforge.plist")

        // Unrelated noise that MUST NOT match
        let unrelated = try createFile(relativeTo: fakeHome, "Library/Caches/com.other.unrelated/data.bin")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let inspected = await scanner.inspectBundle(at: appURL)
        let app = try XCTUnwrap(inspected)
        XCTAssertEqual(app.bundleIdentifier, "com.nebula.quillforge")
        XCTAssertEqual(app.executableName, "QuillForgeBin")
        XCTAssertFalse(app.isSystemOrProtected)

        let report = await scanner.scanRelatedFiles(for: app)
        let foundPaths = Set(report.relatedFiles.map(\.path))

        XCTAssertTrue(foundPaths.contains(appURL.path))
        XCTAssertTrue(foundPaths.contains(appSupportDirect.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(vendorTarget.deletingLastPathComponent().path))
        XCTAssertFalse(foundPaths.contains(vendorSibling.deletingLastPathComponent().path))
        XCTAssertFalse(foundPaths.contains(vendorTarget.deletingLastPathComponent().deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(caches.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(httpStorage.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(webkit.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(cookies.path))
        XCTAssertTrue(foundPaths.contains(prefs.path))
        XCTAssertTrue(foundPaths.contains(byHost.path))
        XCTAssertTrue(foundPaths.contains(container.deletingLastPathComponent().deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(groupContainer.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(savedState.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(autosave.path))
        XCTAssertTrue(foundPaths.contains(logs.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(diag.path))
        XCTAssertTrue(foundPaths.contains(crash.path))
        XCTAssertTrue(foundPaths.contains(launchAgentURL.path))
        XCTAssertTrue(foundPaths.contains(scripts.deletingLastPathComponent().path))
        XCTAssertTrue(foundPaths.contains(sysDaemon.path))
        XCTAssertTrue(foundPaths.contains(receiptBom.path))
        XCTAssertTrue(foundPaths.contains(receiptPlist.path))
        XCTAssertFalse(foundPaths.contains(unrelated.deletingLastPathComponent().path))

        // Verify system daemon and receipts require admin and are NOT selected by default
        let daemonItem = try XCTUnwrap(report.relatedFiles.first(where: { $0.path == sysDaemon.path }))
        XCTAssertTrue(daemonItem.needsAdmin)
        XCTAssertFalse(daemonItem.isSelectedByDefault)
        XCTAssertFalse(report.defaultSelectedIDs.contains(sysDaemon.path))

        let receiptItem = try XCTUnwrap(report.relatedFiles.first(where: { $0.path == receiptBom.path }))
        XCTAssertTrue(receiptItem.needsAdmin)
        XCTAssertEqual(receiptItem.category, .receipts)
        XCTAssertFalse(report.defaultSelectedIDs.contains(receiptBom.path))

        // User-writable bundle & leftovers ARE selected by default
        XCTAssertTrue(report.defaultSelectedIDs.contains(appURL.path))
        XCTAssertTrue(report.defaultSelectedIDs.contains(prefs.path))
    }

    // MARK: - 5. Plugins, Widgets, Preference Panes Discovery

    func testRelatedFileScannerDiscoversPluginsWidgetsAndPreferencePanes() async throws {
        let prefPane = fakeHome.appendingPathComponent("Library/PreferencePanes/SoundTune.prefPane")
        try createFakeBundle(at: prefPane, bundleID: "com.audio.soundtune", displayName: "SoundTune", executable: "SoundTune")

        let quickLook = fakeHome.appendingPathComponent("Library/QuickLook/MarkdownQL.qlgenerator")
        try createFakeBundle(at: quickLook, bundleID: "com.docs.markdownql", displayName: "MarkdownQL", executable: "MarkdownQL")

        let widget = fakeHome.appendingPathComponent("Library/Widgets/ClockBoard.wdgt")
        try createFakeBundle(at: widget, bundleID: "com.clock.clockboard", displayName: "ClockBoard", executable: "ClockBoard")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })

        let panes = await scanner.discoverExtras(for: .preferencePanes)
        XCTAssertEqual(panes.map(\.name), ["SoundTune"])
        XCTAssertEqual(panes.first?.kind, .preferencePane)

        let plugins = await scanner.discoverExtras(for: .plugins)
        XCTAssertEqual(plugins.map(\.name), ["MarkdownQL"])
        XCTAssertEqual(plugins.first?.kind, .quickLook)

        let widgets = await scanner.discoverExtras(for: .widgets)
        XCTAssertEqual(widgets.map(\.name), ["ClockBoard"])
        XCTAssertEqual(widgets.first?.kind, .widget)
    }

    // MARK: - 6. System App Read-Only Inspection & Running App Warning

    func testSystemAppStillScannableReadOnlyWithUninstallDisabled() async throws {
        let sysAppURL = tempRoot.appendingPathComponent("System/Applications/Notes.app")
        try createFakeBundle(at: sysAppURL, bundleID: "com.apple.Notes", displayName: "Notes", executable: "Notes")
        let cache = try createFile(relativeTo: fakeHome, "Library/Caches/com.apple.Notes/index.db")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { ["com.apple.notes"] })
        let inspected = await scanner.inspectBundle(at: sysAppURL)
        let app = try XCTUnwrap(inspected)

        XCTAssertTrue(app.isSystemOrProtected)
        XCTAssertFalse(app.canUninstall)
        XCTAssertTrue(app.isRunning)

        let report = await scanner.scanRelatedFiles(for: app)
        XCTAssertTrue(report.relatedFiles.contains(where: { $0.path == cache.deletingLastPathComponent().path }))
        XCTAssertTrue(report.defaultSelectedIDs.isEmpty, "Protected system apps must never have default selected files for removal")
        XCTAssertTrue(report.warnings.contains(where: { $0.contains("正在运行") }))
    }

    // MARK: - 7. SmartDelete Analyzer (Synthetic Trash Folder)

    func testSmartDeleteAnalyzerFindsLeftoversForTrashedAppWithoutIncludingAppBundle() async throws {
        let fakeTrash = fakeHome.appendingPathComponent(".Trash", isDirectory: true)
        let trashedApp = fakeTrash.appendingPathComponent("PixelCanvas.app")
        try createFakeBundle(
            at: trashedApp,
            bundleID: "com.art.pixelcanvas",
            displayName: "PixelCanvas",
            executable: "PixelCanvas"
        )
        let leftoverPrefs = try createFile(relativeTo: fakeHome, "Library/Preferences/com.art.pixelcanvas.plist")
        let leftoverCache = try createFile(relativeTo: fakeHome, "Library/Caches/com.art.pixelcanvas/tile.cache")

        let scanner = LocalRelatedFileScanner(allowlist: allowlist, runningBundleIDsProvider: { [] })
        let analyzer = SmartDeleteAnalyzer(scanner: scanner)

        let candidates = await analyzer.analyzeTrashDirectory(at: fakeTrash)
        XCTAssertEqual(candidates.count, 1)
        let candidate = try XCTUnwrap(candidates.first)
        XCTAssertEqual(candidate.trashedAppPath, trashedApp.path)

        let paths = Set(candidate.report.relatedFiles.map(\.path))
        XCTAssertFalse(paths.contains(trashedApp.path), "Already-trashed .app bundle must not be re-listed as a leftover")
        XCTAssertTrue(paths.contains(leftoverPrefs.path))
        XCTAssertTrue(paths.contains(leftoverCache.deletingLastPathComponent().path))
        XCTAssertGreaterThan(candidate.leftoverBytes, 0)
    }

    // MARK: - 8. MockTrashRemover Preflight Safety Enforcement

    func testMockTrashRemoverEnforcesPreflightSafetyAndSkipsProtectedAdminAndDisallowedPaths() async throws {
        let safePrefs = try createFile(relativeTo: fakeHome, "Library/Preferences/com.acme.quillforge.plist")
        let items = [
            RelatedFile(
                path: safePrefs.path,
                category: .preferences,
                sizeBytes: 512,
                isDirectory: false,
                matchReason: .bundleIdentifier("com.acme.quillforge"),
                needsAdmin: false,
                isProtected: false
            ),
            RelatedFile(
                path: tempRoot.appendingPathComponent("Library/LaunchDaemons/com.acme.quillforge.plist").path,
                category: .launchAgents,
                sizeBytes: 256,
                isDirectory: false,
                matchReason: .bundleIdentifier("com.acme.quillforge"),
                needsAdmin: true,
                isProtected: false
            ),
            RelatedFile(
                path: "/Volumes/External/QuillForge.app",
                category: .appBundle,
                sizeBytes: 1024,
                isDirectory: true,
                matchReason: .primaryBundle,
                needsAdmin: false,
                isProtected: false
            ),
            RelatedFile(
                path: fakeHome.appendingPathComponent("Documents/Secret.txt").path,
                category: .applicationSupport,
                sizeBytes: 100,
                isDirectory: false,
                matchReason: .appName("Secret"),
                needsAdmin: false,
                isProtected: false
            ),
            RelatedFile(
                path: fakeHome.appendingPathComponent("Library/Caches/com.apple.Safari").path,
                category: .caches,
                sizeBytes: 4096,
                isDirectory: true,
                matchReason: .bundleIdentifier("com.apple.safari"),
                needsAdmin: false,
                isProtected: true,
                protectionReason: "系统/Apple 应用受保护，不能卸载"
            ),
        ]

        let mockTrash = MockTrashRemover()
        let result = await mockTrash.moveToTrash(items: items, allowlist: allowlist)

        XCTAssertEqual(result.trashedPaths, [safePrefs.path])
        XCTAssertEqual(result.freedBytes, 512)
        XCTAssertEqual(result.skipped.count, 4)
        let recorded = await mockTrash.recordedTrashedPaths
        XCTAssertEqual(recorded, [safePrefs.path])
    }
}
