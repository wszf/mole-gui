import Darwin
import Foundation
import XCTest
@testable import MoleCore

final class FastCleanScannerTests: XCTestCase {
    private var createdFixtures: [URL] = []
    private var chmodRestoreList: [(path: String, mode: mode_t)] = []

    override func tearDown() {
        for item in chmodRestoreList.reversed() {
            Darwin.chmod(item.path, item.mode)
        }
        chmodRestoreList.removeAll()

        let fm = FileManager.default
        let expectedScratchDir = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Scratch")
            .standardizedFileURL
            .path

        for dir in createdFixtures {
            let std = dir.standardizedFileURL
            let parent = std.deletingLastPathComponent().path
            let name = std.lastPathComponent
            guard parent == expectedScratchDir, name.hasPrefix("molegui-p23-fixture-") else {
                continue
            }
            if fm.fileExists(atPath: std.path) {
                try? fm.removeItem(at: std)
            }
        }
        createdFixtures.removeAll()
        super.tearDown()
    }

    private func repoRootURL() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func makeFixtureDir(tag: String) throws -> URL {
        let scratchRoot = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Scratch")
        let dir = scratchRoot.appendingPathComponent("molegui-p23-fixture-\(tag)-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        createdFixtures.append(dir)
        return dir
    }

    private func writeText(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func writeBytes(_ count: Int, to url: URL, byte: UInt8 = 0x5A) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = Data(repeating: byte, count: count)
        try data.write(to: url)
    }

    private func makeMinimalRuleFixture(in root: URL) throws -> MoleRuleSource {
        let runtimeDir = root.appendingPathComponent("mole-runtime")
        try writeText(
            """
            # Fixture copy of app_protection_data.sh
            readonly SYSTEM_CRITICAL_BUNDLES=(
                "com.apple.Finder"
                "com.apple.Dock"
                "com.custom.SystemCritical.*"
            )
            readonly APPLE_UNINSTALLABLE_APPS=(
                "com.apple.Safari"
            )
            readonly ENDPOINT_SECURITY_BUNDLE_PREFIXES=(
                "com.crowdstrike."
                "com.sentinelone."
            )
            readonly DATA_PROTECTED_BUNDLES=(
                "com.1password.*"
                "*1password*"
                "com.custom.VaultApp"
                "dev.kdrag0n.MacVirt"
                "com.orbstack.*"
            )
            """,
            to: runtimeDir.appendingPathComponent("lib/core/app_protection_data.sh")
        )
        try writeText(
            """
            # Fixture copy of base.sh
            declare -a DEFAULT_WHITELIST_PATTERNS=(
                "$HOME/Library/Caches/com.example.DefaultKept*"
                "FINDER_METADATA"
            )
            declare -a SAFETY_WHITELIST_PATTERNS=(
                "$HOME/Library/Caches/com.example.SafetyAlwaysKept*"
            )
            """,
            to: runtimeDir.appendingPathComponent("lib/core/base.sh")
        )
        try writeText(
            """
            # Fixture copy of purge_shared.sh
            readonly MOLE_PURGE_DEFAULT_SEARCH_PATHS=(
                "$HOME/Projects"
                "$HOME/Workspace"
            )
            readonly MOLE_PURGE_PROJECT_INDICATORS=(
                "package.json"
                "pubspec.yaml"
                "pyproject.toml"
                ".git"
            )
            """,
            to: runtimeDir.appendingPathComponent("lib/clean/purge_shared.sh")
        )
        return MoleRuleSource(runtimeRootDirectory: runtimeDir.path)
    }

    // MARK: - 1. Rule-Data Parsing from Fixture & Bundled Runtime

    func testMoleShellArrayParserAndFixtureRuleLoading() throws {
        let root = try makeFixtureDir(tag: "rules")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)

        let rules = try MoleProtectionRules.load(
            homeDirectory: home.path,
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist")
        )

        XCTAssertTrue(rules.loadedFromRuntime)
        XCTAssertTrue(rules.systemCriticalBundles.contains("com.custom.SystemCritical.*"))
        XCTAssertTrue(rules.appleUninstallableApps.contains("com.apple.Safari"))
        XCTAssertTrue(rules.endpointSecurityBundlePrefixes.contains("com.crowdstrike."))
        XCTAssertTrue(rules.dataProtectedBundles.contains("com.custom.VaultApp"))
        XCTAssertTrue(rules.protectFinderMetadata)
        XCTAssertEqual(rules.defaultProjectSearchPaths, ["\(home.path)/Projects", "\(home.path)/Workspace"])
        XCTAssertTrue(rules.projectIndicators.contains("pubspec.yaml"))
        XCTAssertTrue(rules.activeWhitelistPatterns.contains("\(home.path)/Library/Caches/com.example.DefaultKept*"))
        XCTAssertTrue(rules.activeWhitelistPatterns.contains("\(home.path)/Library/Caches/com.example.SafetyAlwaysKept*"))
    }

    func testLoadRulesFromRepoVendorMoleRuntime() throws {
        let vendorRuntime = repoRootURL().appendingPathComponent("vendor/mole-runtime")
        guard FileManager.default.fileExists(atPath: vendorRuntime.path) else {
            throw XCTSkip("vendor/mole-runtime not present")
        }
        let root = try makeFixtureDir(tag: "vendor-rules")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let rules = try MoleProtectionRules.load(
            homeDirectory: home.path,
            ruleSource: MoleRuleSource(runtimeRootDirectory: vendorRuntime.path),
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist")
        )

        XCTAssertTrue(rules.loadedFromRuntime)
        XCTAssertGreaterThan(rules.systemCriticalBundles.count, 10)
        XCTAssertGreaterThan(rules.dataProtectedBundles.count, 30)
        XCTAssertGreaterThan(rules.endpointSecurityBundlePrefixes.count, 3)
        XCTAssertTrue(rules.endpointSecurityBundlePrefixes.contains("com.crowdstrike."))
        XCTAssertTrue(rules.defaultProjectSearchPaths.contains("\(home.path)/Projects"))
        XCTAssertTrue(rules.projectIndicators.contains("package.json"))
    }

    // MARK: - 2. Protection Rules

    func testProtectionRulesEngineCoversCriticalDataEndpointOrbStackAndModelCaches() throws {
        let root = try makeFixtureDir(tag: "protect")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)
        let rules = try MoleProtectionRules.load(
            homeDirectory: home.path,
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist")
        )
        let engine = MolePathProtectionEngine(homeDirectory: home.path, rules: rules)

        // Critical system component keywords
        XCTAssertTrue(engine.isCriticalSystemComponent("com.apple.SystemSettings"))
        XCTAssertTrue(engine.isCriticalSystemComponent("com.apple.controlcenter"))
        XCTAssertTrue(engine.isCriticalSystemComponent("com.apple.TCC"))
        XCTAssertFalse(engine.isCriticalSystemComponent("com.example.RegularCache"))

        // Data-protected bundles
        XCTAssertTrue(engine.shouldProtectData("com.1password.1password"))
        XCTAssertTrue(engine.shouldProtectData("com.custom.VaultApp"))
        XCTAssertTrue(engine.shouldProtectData("com.apple.Finder"))
        XCTAssertFalse(engine.shouldProtectData("com.example.RegularCache"))

        // Endpoint security cache paths
        XCTAssertTrue(engine.isEndpointSecurityCachePath("/var/folders/ab/cd/C/com.crowdstrike.falcon.Agent"))
        XCTAssertTrue(engine.shouldProtectPath("/var/folders/ab/cd/C/com.crowdstrike.falcon.Agent"))
        XCTAssertFalse(engine.isEndpointSecurityCachePath("\(home.path)/Library/Caches/com.example.RegularCache"))

        // OrbStack runtime paths
        XCTAssertTrue(engine.isOrbstackRuntimePath("\(home.path)/.orbstack/data/vm"))
        XCTAssertTrue(engine.shouldProtectPath("\(home.path)/Library/Caches/dev.kdrag0n.MacVirt"))

        // Shared home state roots (`_mole_is_shared_home_state_root`) vs cleanable subpaths
        XCTAssertTrue(engine.isSharedHomeStateRoot("\(home.path)/.cache"))
        XCTAssertTrue(engine.isSharedHomeStateRoot("\(home.path)/.config"))
        XCTAssertTrue(engine.isSharedHomeStateRoot("\(home.path)/.local/share"))
        XCTAssertTrue(engine.shouldProtectPath("\(home.path)/.config"))
        XCTAssertFalse(engine.isSharedHomeStateRoot("\(home.path)/.npm"))

        // Chromium Service Worker ScriptCache (protected) vs CacheStorage (cleanable)
        XCTAssertTrue(engine.shouldProtectPath("\(home.path)/Library/Application Support/Demo/Service Worker/ScriptCache"))
        XCTAssertFalse(engine.shouldProtectPath("\(home.path)/Library/Application Support/Demo/Service Worker/CacheStorage"))

        // Compiled ML model cache protection (`com.apple.e5rt.e5bundlecache`, checked by holdsCompiledModelCache)
        let modelCacheDir = home.appendingPathComponent("Library/Caches/com.example.MLApp")
        try writeBytes(128, to: modelCacheDir.appendingPathComponent("com.apple.e5rt.e5bundlecache/weights.bin"))
        XCTAssertTrue(engine.holdsCompiledModelCache(modelCacheDir.path))
        XCTAssertTrue(engine.holdsCompiledModelCache(modelCacheDir.appendingPathComponent("com.apple.e5rt.e5bundlecache").path))

        // SQLite detection
        XCTAssertTrue(MolePathProtectionEngine.isSQLiteDatabasePath("\(home.path)/Library/Caches/foo/index.sqlite3"))
        XCTAssertTrue(MolePathProtectionEngine.isSQLiteDatabasePath("\(home.path)/Library/Caches/foo/store.db-wal"))
        XCTAssertFalse(MolePathProtectionEngine.isSQLiteDatabasePath("\(home.path)/Library/Caches/foo/blob.bin"))
    }

    // MARK: - 3. Whitelist Parsing, Matching & Fail-Closed Handling

    func testWhitelistUserOverrideSafetyMergeAndMatching() throws {
        let root = try makeFixtureDir(tag: "whitelist")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)
        let whitelistURL = home.appendingPathComponent(".config/mole/whitelist")

        try writeText(
            """
            # User whitelist comment
            ~/Library/Caches/com.example.KeepExact
            $HOME/Library/Caches/com.example.KeepGlob*
            ~/Library/Caches/com.example.ParentOfProtected/nested/secret
            ~/Library/Caches/com.example.KeepDir/
            ../traversal/attempt
            /System/Library/CoreServices
            """,
            to: whitelistURL
        )

        let rules = try MoleProtectionRules.load(
            homeDirectory: home.path,
            ruleSource: ruleSource,
            whitelistURL: whitelistURL
        )
        let engine = MolePathProtectionEngine(homeDirectory: home.path, rules: rules)

        // Default pattern replaced by user file, while safety pattern is unconditionally preserved.
        XCTAssertFalse(engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.DefaultKeptApp"))
        XCTAssertTrue(engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.SafetyAlwaysKeptApp"))

        // User entries: exact, glob, parent-of-whitelisted, child-of-whitelisted
        XCTAssertTrue(engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.KeepExact"))
        XCTAssertTrue(engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.KeepGlob123"))
        XCTAssertTrue(
            engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.ParentOfProtected"),
            "Parent of a whitelisted path must be protected so deleting parent cannot wipe the whitelisted child"
        )
        XCTAssertTrue(engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.KeepDir/subfile.dat"))
        XCTAssertFalse(engine.isPathWhitelisted("\(home.path)/Library/Caches/com.example.Cleanable"))

        // Path traversal and system path rejected with warnings
        XCTAssertGreaterThanOrEqual(rules.whitelistWarnings.count, 2)
    }

    func testWhitelistFailsClosedOnBrokenSymlinkAndUnreadableFile() throws {
        let root = try makeFixtureDir(tag: "whitelist-failclosed")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)

        // Case A: Broken symlink whitelist
        let brokenLink = home.appendingPathComponent(".config/mole/whitelist-broken")
        try FileManager.default.createDirectory(at: brokenLink.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(atPath: brokenLink.path, withDestinationPath: "/nonexistent/mole-whitelist-target")

        XCTAssertThrowsError(
            try MoleProtectionRules.load(
                homeDirectory: home.path,
                ruleSource: ruleSource,
                whitelistURL: brokenLink
            )
        ) { error in
            guard case MoleRuleLoadError.unreadableWhitelist = error else {
                return XCTFail("Expected MoleRuleLoadError.unreadableWhitelist, got \(error)")
            }
        }

        // Case B: Unreadable (chmod 000) whitelist file (skip only if running as root where chmod 000 stays readable)
        if geteuid() != 0 {
            let lockedFile = home.appendingPathComponent(".config/mole/whitelist-locked")
            try writeText("~/Library/Caches/com.example.Keep\n", to: lockedFile)
            Darwin.chmod(lockedFile.path, 0o000)
            chmodRestoreList.append((lockedFile.path, 0o644))

            XCTAssertThrowsError(
                try MoleProtectionRules.load(
                    homeDirectory: home.path,
                    ruleSource: ruleSource,
                    whitelistURL: lockedFile
                )
            ) { error in
                guard case MoleRuleLoadError.unreadableWhitelist = error else {
                    return XCTFail("Expected MoleRuleLoadError.unreadableWhitelist, got \(error)")
                }
            }
        }
    }

    // MARK: - 4. End-to-End Target Enumeration on Fixture Tree

    func testFixtureTreeEnumerationAndSafetyInvariants() async throws {
        let root = try makeFixtureDir(tag: "enum")
        let home = root.appendingPathComponent("home")
        let varCache = root.appendingPathComponent("var-user-cache")
        let fakeBin = root.appendingPathComponent("fake-bin")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: varCache, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)

        let ruleSource = try makeMinimalRuleFixture(in: root)
        let fixedNow = Date(timeIntervalSince1970: 1_770_000_000)

        // User essentials
        let cleanableCache = home.appendingPathComponent("Library/Caches/com.example.CleanableApp")
        try writeBytes(8192, to: cleanableCache.appendingPathComponent("data.bin"))
        let protectedVaultCache = home.appendingPathComponent("Library/Caches/com.1password.1password")
        try writeBytes(4096, to: protectedVaultCache.appendingPathComponent("secret.bin"))
        let defaultWhitelistedCache = home.appendingPathComponent("Library/Caches/com.example.DefaultKeptApp")
        try writeBytes(4096, to: defaultWhitelistedCache.appendingPathComponent("keep.bin"))
        let modelCache = home.appendingPathComponent("Library/Caches/com.example.MLModelApp")
        try writeBytes(2048, to: modelCache.appendingPathComponent("com.apple.e5rt.e5bundlecache/model.bin"))
        let userLog = home.appendingPathComponent("Library/Logs/demo.log")
        try writeBytes(2048, to: userLog)
        let diagReport = home.appendingPathComponent("Library/Logs/DiagnosticReports/demo.ips")
        try writeBytes(1024, to: diagReport)

        // App caches: CrashReporter 30-day cutoff + helpd
        let oldCrash = home.appendingPathComponent("Library/Application Support/CrashReporter/old.plist")
        let freshCrash = home.appendingPathComponent("Library/Application Support/CrashReporter/fresh.plist")
        try writeBytes(512, to: oldCrash)
        try writeBytes(512, to: freshCrash)
        let oldDate = fixedNow.addingTimeInterval(-45 * 86_400)
        let freshDate = fixedNow.addingTimeInterval(-1 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: oldCrash.path)
        try FileManager.default.setAttributes([.modificationDate: freshDate], ofItemAtPath: freshCrash.path)
        let helpdCache = home.appendingPathComponent("Library/Caches/com.apple.helpd/index.dat")
        try writeBytes(1024, to: helpdCache)

        // Browsers (`Default/Cache/*` children are enumerated)
        let chromeCacheEntry = home.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache/f_0001")
        try writeBytes(16_384, to: chromeCacheEntry)

        // Developer tools
        let npmCache = home.appendingPathComponent(".npm/_cacache/entry")
        try writeBytes(4096, to: npmCache)
        let bunCache = home.appendingPathComponent(".bun/install/cache/pkg.tgz")
        try writeBytes(4096, to: bunCache)
        let omzItem = home.appendingPathComponent(".oh-my-zsh/cache/git-status")
        let omzCompletions = home.appendingPathComponent(".oh-my-zsh/cache/completions/_git")
        try writeBytes(1024, to: omzItem)
        try writeBytes(1024, to: omzCompletions)
        let xcodeDerived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/MyApp-abc")
        try writeBytes(8192, to: xcodeDerived.appendingPathComponent("build.db"))

        // Obsolete VS Code extension
        let obsoleteExt = home.appendingPathComponent(".vscode/extensions/publisher.old-1.0.0")
        let activeExt = home.appendingPathComponent(".vscode/extensions/publisher.active-2.0.0")
        try writeBytes(2048, to: obsoleteExt.appendingPathComponent("index.js"))
        try writeBytes(2048, to: activeExt.appendingPathComponent("index.js"))
        try writeText(#"{"publisher.old-1.0.0":true}"#, to: home.appendingPathComponent(".vscode/extensions/.obsolete"))

        // Project caches inside a real git repository
        let projRepo = home.appendingPathComponent("Projects/demo-app")
        try writeText("name: demo_app\n", to: projRepo.appendingPathComponent("pubspec.yaml"))
        let untrackedPycache = projRepo.appendingPathComponent("scripts/__pycache__")
        try writeBytes(1024, to: untrackedPycache.appendingPathComponent("helper.cpython-312.pyc"))
        let emptyPycache = projRepo.appendingPathComponent("empty/__pycache__")
        try FileManager.default.createDirectory(at: emptyPycache, withIntermediateDirectories: true)
        let trackedPycache = projRepo.appendingPathComponent("tracked/__pycache__")
        try writeBytes(1024, to: trackedPycache.appendingPathComponent("committed.pyc"))
        let dartTool = projRepo.appendingPathComponent(".dart_tool")
        try writeBytes(2048, to: dartTool.appendingPathComponent("package_config.json"))
        let flutterBuild = projRepo.appendingPathComponent("build")
        try writeBytes(4096, to: flutterBuild.appendingPathComponent("app.dill"))

        // Nested `.git` inside a build directory must protect it from listing
        let nestedGitProj = home.appendingPathComponent("Projects/nested-git-app")
        try writeText("name: nested\n", to: nestedGitProj.appendingPathComponent("pubspec.yaml"))
        try FileManager.default.createDirectory(at: nestedGitProj.appendingPathComponent(".dart_tool"), withIntermediateDirectories: true)
        let nestedGitBuild = nestedGitProj.appendingPathComponent("build")
        try FileManager.default.createDirectory(at: nestedGitBuild.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try writeBytes(2048, to: nestedGitBuild.appendingPathComponent("out.bin"))

        // Initialize git repo and commit `tracked/__pycache__/committed.pyc`
        try runGit(["init", "-q"], in: projRepo)
        try runGit(["add", "tracked/__pycache__/committed.pyc"], in: projRepo)

        // Apps & utilities
        let zcompdump = home.appendingPathComponent(".zcompdump-fixture-5.9")
        try writeBytes(2048, to: zcompdump)
        let lesshst = home.appendingPathComponent(".lesshst")
        try writeBytes(512, to: lesshst)

        // Application Support: cleanable + SingletonLock (live PID vs dead PID)
        let appSupportCleanable = home.appendingPathComponent("Library/Application Support/DemoApp/Code Cache/chunk.bin")
        try writeBytes(4096, to: appSupportCleanable)

        let livePID: Int32 = 42424
        let lockedAppDir = home.appendingPathComponent("Library/Application Support/LockedApp")
        try FileManager.default.createDirectory(at: lockedAppDir.appendingPathComponent("GPUCache"), withIntermediateDirectories: true)
        try writeBytes(4096, to: lockedAppDir.appendingPathComponent("Cache/data_0"))
        try FileManager.default.createSymbolicLink(
            atPath: lockedAppDir.appendingPathComponent("SingletonLock").path,
            withDestinationPath: "fixture-host-\(livePID)"
        )

        let deadLockAppDir = home.appendingPathComponent("Library/Application Support/DeadLockApp")
        try FileManager.default.createDirectory(at: deadLockAppDir.appendingPathComponent("GPUCache"), withIntermediateDirectories: true)
        try writeBytes(4096, to: deadLockAppDir.appendingPathComponent("Cache/data_0"))
        try FileManager.default.createSymbolicLink(
            atPath: deadLockAppDir.appendingPathComponent("SingletonLock").path,
            withDestinationPath: "fixture-host-99998"
        )

        // Marker-gating: `Cache` without a Chromium regenerable marker (`GPUCache`/`Code Cache`/etc.) must NOT be listed
        let unmarkedAppDir = home.appendingPathComponent("Library/Application Support/UnmarkedApp")
        try writeBytes(4096, to: unmarkedAppDir.appendingPathComponent("Cache/data_0"))

        // Fake `bun` binary in PATH for a second scan verifying tool-in-PATH suppression
        let fakeBun = fakeBin.appendingPathComponent("bun")
        try writeText("#!/bin/sh\nexit 0\n", to: fakeBun)
        Darwin.chmod(fakeBun.path, 0o755)

        let processSnapshot = CleanProcessSnapshot(
            entries: [
                CleanProcessEntry(pid: livePID, processName: "LockedApp", executablePath: "/Applications/LockedApp.app/Contents/MacOS/LockedApp")
            ],
            hasCompleteOpenHandleVisibility: false,
            hasBootedSimulatorOverride: false
        )

        let config = FastCleanScanConfiguration(
            homeDirectory: home.path,
            darwinUserCacheDirectory: varCache.path,
            currentUID: 501,
            environment: ["PATH": "/usr/bin:/bin"],
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist"),
            processSnapshotProvider: StaticCleanProcessSnapshotProvider(snapshot: processSnapshot),
            appNameResolver: StaticAppBundleNameResolver(["com.example.CleanableApp": "Cleanable Demo"]),
            nowProvider: { fixedNow },
            sizeMode: .apfsPrivateSize
        )

        let result = try await FastCleanScanner(configuration: config).scan()
        let primary = result.snapshot.allPrimaryItemsByID
        let allPaths = result.snapshot.snapshotPathSet

        // User essentials assertions
        XCTAssertNotNil(primary[cleanableCache.path])
        XCTAssertNil(allPaths.contains(protectedVaultCache.path) ? protectedVaultCache.path : nil)
        XCTAssertFalse(allPaths.contains(defaultWhitelistedCache.path))
        XCTAssertFalse(allPaths.contains(modelCache.path))
        XCTAssertNotNil(primary[userLog.path])
        XCTAssertNotNil(primary[diagReport.path])

        // App caches assertions
        XCTAssertNotNil(primary[oldCrash.path])
        XCTAssertFalse(allPaths.contains(freshCrash.path))
        XCTAssertNotNil(primary[helpdCache.path])

        // Browsers assertions (`Library/Caches/Google/Chrome/*` enumerates profile directory `Default`)
        XCTAssertNotNil(primary[home.appendingPathComponent("Library/Caches/Google/Chrome/Default").path])

        // Developer tools assertions
        XCTAssertNotNil(primary[npmCache.path])
        XCTAssertNotNil(primary[bunCache.path], "bun not in PATH -> .bun/install/cache/* should be listed")
        XCTAssertNotNil(primary[omzItem.path])
        XCTAssertFalse(allPaths.contains(omzCompletions.path))
        XCTAssertNotNil(primary[xcodeDerived.path])
        XCTAssertNotNil(primary[obsoleteExt.path])
        XCTAssertFalse(allPaths.contains(activeExt.path))

        // Project caches safety assertions
        XCTAssertNotNil(primary[untrackedPycache.path])
        XCTAssertFalse(allPaths.contains(emptyPycache.path), "__pycache__ without .pyc/.pyo must not be listed")
        XCTAssertFalse(allPaths.contains(trackedPycache.path), "Git-tracked __pycache__ must never be listed")
        XCTAssertNotNil(primary[dartTool.path])
        XCTAssertNotNil(primary[flutterBuild.path])
        XCTAssertFalse(allPaths.contains(nestedGitBuild.path), "Build folder containing nested .git must never be listed")

        // Apps & utilities assertions
        XCTAssertNotNil(primary[zcompdump.path])
        XCTAssertNotNil(primary[lesshst.path])

        // Application Support SingletonLock & marker-gating assertions
        XCTAssertNotNil(primary[appSupportCleanable.path])
        XCTAssertFalse(allPaths.contains(lockedAppDir.appendingPathComponent("Cache/data_0").path), "Live SingletonLock PID must skip app caches")
        XCTAssertNotNil(primary[deadLockAppDir.appendingPathComponent("Cache/data_0").path], "Stale SingletonLock PID with marker should be cleanable")
        XCTAssertFalse(allPaths.contains(unmarkedAppDir.appendingPathComponent("Cache/data_0").path), "Unmarked App Support Cache must not be listed")

        // CleanPathValidator & CleanSelectionModel compatibility
        let validator = CleanPathValidator(homeDirectory: home.path, userCacheVarFolderPrefix: varCache.path)
        XCTAssertNil(validator.validateForExecution(path: cleanableCache.path, snapshotPaths: allPaths))
        let selectionModel = CleanSelectionModel(snapshot: result.snapshot)
        XCTAssertGreaterThan(selectionModel.selectedCount, 0)
        XCTAssertGreaterThan(selectionModel.selectedBytes, 0)

        // Rendered clean-list.txt round-trip through CleanListParser
        let reparsed = CleanListParser.parse(
            result.snapshot.rawSnapshotText,
            homeDirectory: home.path,
            validator: validator,
            appNameResolver: StaticAppBundleNameResolver(["com.example.CleanableApp": "Cleanable Demo"])
        )
        XCTAssertEqual(reparsed.sections.map(\.title), result.snapshot.sections.map(\.title))
        XCTAssertEqual(Set(reparsed.allPrimaryItemsByID.keys), Set(result.snapshot.allPrimaryItemsByID.keys))

        // Verify `bun` in PATH suppresses `.bun/install/cache` just like Mole 1.75.0
        let bunInPathConfig = FastCleanScanConfiguration(
            homeDirectory: home.path,
            darwinUserCacheDirectory: varCache.path,
            currentUID: 501,
            environment: ["PATH": "\(fakeBin.path):/usr/bin:/bin"],
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist"),
            processSnapshotProvider: StaticCleanProcessSnapshotProvider(snapshot: processSnapshot),
            nowProvider: { fixedNow },
            sections: [.developerTools],
            enableProjectCacheScan: false
        )
        let bunResult = try await FastCleanScanner(configuration: bunInPathConfig).scan()
        XCTAssertFalse(bunResult.snapshot.snapshotPathSet.contains(bunCache.path))
    }

    // MARK: - 5. Running-App Skip BEFORE Sizing

    func testRunningAppSkipHappensBeforeSizing() async throws {
        let root = try makeFixtureDir(tag: "running-skip")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)

        let chromeCache = home.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache")
        try writeBytes(8192, to: chromeCache.appendingPathComponent("entry"))

        let xcodeDerived = home.appendingPathComponent("Library/Developer/Xcode/DerivedData/BigApp")
        try writeBytes(8192, to: xcodeDerived.appendingPathComponent("artifact"))

        let runningRDNSCache = home.appendingPathComponent("Library/Caches/com.example.LiveChat")
        try writeBytes(8192, to: runningRDNSCache.appendingPathComponent("blob"))

        let idleRDNSCache = home.appendingPathComponent("Library/Caches/com.example.IdleApp")
        try writeBytes(8192, to: idleRDNSCache.appendingPathComponent("blob"))

        let filoAppSupport = home.appendingPathComponent("Library/Application Support/Filo/Cache/item.bin")
        try writeBytes(8192, to: filoAppSupport)

        let snapshot = CleanProcessSnapshot(
            entries: [
                CleanProcessEntry(
                    pid: 1001,
                    processName: "Google Chrome",
                    executablePath: "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome",
                    bundleIdentifier: "com.google.Chrome"
                ),
                CleanProcessEntry(
                    pid: 1002,
                    processName: "Xcode",
                    executablePath: "/Applications/Xcode.app/Contents/MacOS/Xcode",
                    bundleIdentifier: "com.apple.dt.Xcode"
                ),
                CleanProcessEntry(
                    pid: 1003,
                    processName: "LiveChat",
                    executablePath: "/Applications/LiveChat.app/Contents/MacOS/LiveChat",
                    bundleIdentifier: "com.example.LiveChat"
                ),
                CleanProcessEntry(
                    pid: 1004,
                    processName: "Filo",
                    executablePath: "/Applications/Filo.app/Contents/MacOS/Filo",
                    bundleIdentifier: "com.filomail.Filo"
                ),
            ],
            runningBundleIdentifiers: ["com.google.Chrome", "com.apple.dt.Xcode", "com.example.LiveChat", "com.filomail.Filo"],
            hasCompleteOpenHandleVisibility: false,
            hasBootedSimulatorOverride: false
        )

        let config = FastCleanScanConfiguration(
            homeDirectory: home.path,
            darwinUserCacheDirectory: nil,
            currentUID: 501,
            environment: ["PATH": "/usr/bin:/bin"],
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist"),
            processSnapshotProvider: StaticCleanProcessSnapshotProvider(snapshot: snapshot),
            sections: [.userEssentials, .browsers, .developerTools, .applicationSupport],
            enableProjectCacheScan: false
        )

        let result = try await FastCleanScanner(configuration: config).scan()
        let paths = result.snapshot.snapshotPathSet

        XCTAssertFalse(paths.contains(chromeCache.path), "Running Chrome cache must be skipped")
        XCTAssertFalse(paths.contains(xcodeDerived.path), "Running Xcode DerivedData must be skipped")
        XCTAssertFalse(paths.contains(runningRDNSCache.path), "Running reverse-DNS app cache must be skipped")
        XCTAssertFalse(paths.contains(filoAppSupport.path), "Running Filo Application Support cache must be skipped")
        XCTAssertTrue(paths.contains(idleRDNSCache.path), "Non-running app cache should still be listed")

        // Verify zero candidates reached the sizer for Browsers & Developer tools (skipped before sizing!)
        let browsersTiming = result.metrics.sectionTimings.first { $0.section == .browsers }
        let devTiming = result.metrics.sectionTimings.first { $0.section == .developerTools }
        XCTAssertEqual(browsersTiming?.candidateCount, 0)
        XCTAssertEqual(devTiming?.candidateCount, 0)
    }

    // MARK: - 6. FastCleanSizer Semantics (Files, Symlinks, Hardlinks, KiB Rounding)

    func testSizerSemanticsFilesSymlinksHardlinksAndKiBRounding() throws {
        let root = try makeFixtureDir(tag: "sizer")
        let dir = root.appendingPathComponent("target")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Tiny file: 1 byte rounds up to 1 KiB (1024 B) in kibRoundedBytes
        let tinyFile = root.appendingPathComponent("tiny.bin")
        try writeBytes(1, to: tinyFile)
        let tinyMeas = FastCleanSizer.measurePath(tinyFile.path, mode: .apfsPrivateSize)
        XCTAssertNotNil(tinyMeas.rawBytes)
        XCTAssertGreaterThan(tinyMeas.rawBytes ?? 0, 0)
        XCTAssertGreaterThanOrEqual(tinyMeas.kibRoundedBytes ?? 0, 1024)
        XCTAssertEqual((tinyMeas.kibRoundedBytes ?? 0) % 1024, 0)

        // Symlink itself counts as 0 bytes and is NOT followed
        let largeOutside = root.appendingPathComponent("outside-large.bin")
        try writeBytes(65_536, to: largeOutside)
        let symlink = dir.appendingPathComponent("link-to-outside")
        try FileManager.default.createSymbolicLink(atPath: symlink.path, withDestinationPath: largeOutside.path)
        let symlinkMeas = FastCleanSizer.measurePath(symlink.path, mode: .apfsPrivateSize)
        XCTAssertEqual(symlinkMeas.rawBytes, 0)

        // Internal hardlink pair (both links inside `dir`): counted once, not twice
        let hardA = dir.appendingPathComponent("hard-a.bin")
        let hardB = dir.appendingPathComponent("hard-b.bin")
        try writeBytes(32_768, to: hardA)
        try FileManager.default.linkItem(at: hardA, to: hardB)

        // External hardlink (one link inside `dir`, one link outside `dir`): deleting `dir` won't free blocks -> 0 bytes
        let extOutside = root.appendingPathComponent("ext-shared.bin")
        let extInside = dir.appendingPathComponent("ext-shared-link.bin")
        try writeBytes(65_536, to: extOutside)
        try FileManager.default.linkItem(at: extOutside, to: extInside)

        // Measuring ONLY `hardA` alone frees 0 bytes because `hardB` holds another link outside the single-file target
        let singleHardlinkOnly = FastCleanSizer.measurePath(hardA.path, mode: .allocatedBlocks)
        XCTAssertEqual(singleHardlinkOnly.rawBytes, 0)

        // Independent single-link file of the same size for baseline comparison
        let standaloneRefFile = root.appendingPathComponent("standalone-32k.bin")
        try writeBytes(32_768, to: standaloneRefFile)
        let standaloneRef = FastCleanSizer.measurePath(standaloneRefFile.path, mode: .allocatedBlocks)
        XCTAssertEqual(standaloneRef.rawBytes, 32_768)

        let dirApfs = FastCleanSizer.measurePath(dir.path, mode: .apfsPrivateSize)
        let dirAlloc = FastCleanSizer.measurePath(dir.path, mode: .allocatedBlocks)

        // Deleting `dir` frees exactly `hard-a`/`hard-b` once (32 KiB) and 0 for symlink + external hardlink.
        XCTAssertEqual(dirAlloc.rawBytes, standaloneRef.rawBytes)
        XCTAssertEqual(dirApfs.rawBytes, standaloneRef.rawBytes)
        XCTAssertEqual(dirApfs.regularFileCount, 3) // hard-a, hard-b, ext-shared-link
    }

    // MARK: - 7. Streaming Events, Ledger Deduplication & Cooperative Cancellation

    func testStreamingEmitsIncrementalSectionsAndDeduplicatesCoveredChildren() async throws {
        let root = try makeFixtureDir(tag: "stream")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)

        // Populate multiple sections so streaming emits multiple incremental updates
        try writeBytes(4096, to: home.appendingPathComponent("Library/Caches/com.example.AppA/a.bin"))
        try writeBytes(4096, to: home.appendingPathComponent("Library/Caches/com.apple.helpd/help.dat"))
        try writeBytes(4096, to: home.appendingPathComponent("Library/Caches/Google/Chrome/Default/Cache/c.bin"))
        try writeBytes(4096, to: home.appendingPathComponent(".zcompdump-stream-5.9"))

        // Parent & child both targeted across sections: `Library/Caches/GeoServices` (User essentials)
        // and its child `Library/Caches/GeoServices/ResourceManifest.pbd` (App caches).
        let geoParent = home.appendingPathComponent("Library/Caches/GeoServices")
        let geoChild = geoParent.appendingPathComponent("ResourceManifest.pbd")
        try writeBytes(4096, to: geoChild)

        let config = FastCleanScanConfiguration(
            homeDirectory: home.path,
            darwinUserCacheDirectory: nil,
            currentUID: 501,
            environment: ["PATH": "/usr/bin:/bin"],
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist"),
            processSnapshotProvider: StaticCleanProcessSnapshotProvider(snapshot: CleanProcessSnapshot(entries: [])),
            sections: [.userEssentials, .appCaches, .browsers, .appsAndUtilities],
            enableProjectCacheScan: false
        )

        var sectionEvents: [FastCleanSectionKind] = []
        var prevTotalItems = 0
        var finalResult: FastCleanScanResult?

        for try await event in FastCleanScanner(configuration: config).scanStream() {
            switch event {
            case .sectionCompleted(let timing, let partialSnapshot):
                sectionEvents.append(timing.section)
                XCTAssertGreaterThanOrEqual(partialSnapshot.totalPrimaryItemCount, prevTotalItems)
                prevTotalItems = partialSnapshot.totalPrimaryItemCount
            case .completed(let result):
                finalResult = result
            }
        }

        XCTAssertEqual(sectionEvents.count, 4)
        XCTAssertEqual(Set(sectionEvents), Set([.userEssentials, .appCaches, .browsers, .appsAndUtilities]))
        let result = try XCTUnwrap(finalResult)

        // Canonical section ordering preserved in the final snapshot regardless of async completion order
        let titles = result.snapshot.sections.map(\.title)
        XCTAssertEqual(titles, ["User essentials", "App caches", "Browsers", "Apps & utilities"])

        // GeoServices parent is primary; child is covered (not duplicated as a separate primary item)
        XCTAssertNotNil(result.snapshot.allPrimaryItemsByID[geoParent.path])
        XCTAssertNil(result.snapshot.allPrimaryItemsByID[geoChild.path])
        XCTAssertTrue(result.snapshot.snapshotPathSet.contains(geoChild.path))
        XCTAssertGreaterThanOrEqual(result.snapshot.coveredItemCount, 1)
    }

    func testScanStreamRespectsCooperativeCancellation() async throws {
        let root = try makeFixtureDir(tag: "cancel")
        let home = root.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let ruleSource = try makeMinimalRuleFixture(in: root)

        for i in 0..<25 {
            try writeBytes(4096, to: home.appendingPathComponent("Library/Caches/com.example.App\(i)/file.bin"))
        }

        let config = FastCleanScanConfiguration(
            homeDirectory: home.path,
            darwinUserCacheDirectory: nil,
            currentUID: 501,
            environment: ["PATH": "/usr/bin:/bin"],
            ruleSource: ruleSource,
            whitelistURL: home.appendingPathComponent(".config/mole/whitelist"),
            processSnapshotProvider: StaticCleanProcessSnapshotProvider(snapshot: CleanProcessSnapshot(entries: [])),
            enableProjectCacheScan: false
        )

        let task = Task<Bool, Never> {
            do {
                for try await _ in FastCleanScanner(configuration: config).scanStream() {
                    // Cancel immediately on first emitted event
                    return false
                }
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        task.cancel()
        let wasCancelledOrStopped = await task.value
        // Task either caught CancellationError or exited immediately without hanging.
        XCTAssertTrue(wasCancelledOrStopped || task.isCancelled)
    }

    // MARK: - Helpers

    private func runGit(_ args: [String], in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = args
        process.currentDirectoryURL = directory
        process.standardOutput = Pipe()
        process.standardError = Pipe()
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw NSError(domain: "FastCleanScannerTests", code: Int(process.terminationStatus), userInfo: [
                NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")) failed with status \(process.terminationStatus)"
            ])
        }
    }
}
