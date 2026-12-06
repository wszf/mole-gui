import Darwin
import Foundation
import XCTest
@testable import MoleCore

final class BundledMoleRuntimeTests: XCTestCase {
    private var tempRoot: URL!

    override func setUpWithError() throws {
        try super.setUpWithError()
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("MoleGUI-p20-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        tempRoot = base
    }

    override func tearDownWithError() throws {
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        try super.tearDownWithError()
    }

    // MARK: - Test Fixture Helpers (strictly isolated under tempRoot; never runs real `mo`)

    @discardableResult
    private func makeDummyExecutable(at url: URL, script: String = "#!/bin/sh\necho \"Mole version 1.75.0\"\n") throws -> URL {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try script.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(Darwin.chmod(url.path, 0o755), 0)
        return url
    }

    private func makeBundledRuntimeFixture(
        named name: String = "mole",
        version: String = "1.75.0",
        tag: String = "V1.75.0",
        includeAnalyzeHelper: Bool = true,
        includeStatusHelper: Bool = true,
        includeCommonLib: Bool = true,
        executableMo: Bool = true,
        executableAnalyzeHelper: Bool = true
    ) throws -> URL {
        let dir = tempRoot.appendingPathComponent(name, isDirectory: true)
        let binDir = dir.appendingPathComponent("bin", isDirectory: true)
        let libCoreDir = dir.appendingPathComponent("lib/core", isDirectory: true)
        try FileManager.default.createDirectory(at: binDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: libCoreDir, withIntermediateDirectories: true)

        let moURL = dir.appendingPathComponent("mo")
        try makeDummyExecutable(at: moURL, script: "#!/bin/sh\necho \"Mole version \(version)\"\n")
        if !executableMo {
            XCTAssertEqual(Darwin.chmod(moURL.path, 0o644), 0)
        }
        try makeDummyExecutable(at: dir.appendingPathComponent("mole"))
        if includeCommonLib {
            try "# common\n".write(to: libCoreDir.appendingPathComponent("common.sh"), atomically: true, encoding: .utf8)
        }
        if includeAnalyzeHelper {
            let analyzeURL = binDir.appendingPathComponent("analyze-go")
            try makeDummyExecutable(at: analyzeURL, script: "#!/bin/sh\necho ok\n")
            if !executableAnalyzeHelper {
                XCTAssertEqual(Darwin.chmod(analyzeURL.path, 0o644), 0)
            }
        }
        if includeStatusHelper {
            try makeDummyExecutable(at: binDir.appendingPathComponent("status-go"), script: "#!/bin/sh\necho ok\n")
        }
        try "\(version)\n".write(to: dir.appendingPathComponent("VERSION"), atomically: true, encoding: .utf8)
        try "GNU GENERAL PUBLIC LICENSE\nVersion 3\n".write(
            to: dir.appendingPathComponent("LICENSE"),
            atomically: true,
            encoding: .utf8
        )
        let sourceTxt = """
        Mole \(version) (bundled unmodified inside MoleGUI)
        Project:  https://github.com/tw93/Mole
        License:  GPL-3.0 (see LICENSE next to this file)
        Source:   https://github.com/tw93/Mole/tree/\(tag)
        """
        try sourceTxt.write(to: dir.appendingPathComponent("SOURCE.txt"), atomically: true, encoding: .utf8)
        return dir
    }

    private func setQuarantine(at url: URL) {
        let value = Array("0081;65f00000;Safari;12345678-1234-1234-1234-1234567890AB".utf8)
        let rc = value.withUnsafeBytes { raw in
            Darwin.setxattr(url.path, BundledMoleRuntime.quarantineAttribute, raw.baseAddress, raw.count, 0, XATTR_NOFOLLOW)
        }
        XCTAssertEqual(rc, 0, "setxattr failed with errno \(errno) on \(url.path)")
    }

    // MARK: - Bundled-Only Resolver Tests

    func testResolverResolvesPresentAndReadyBundledRuntime() throws {
        let bundled = try makeBundledRuntimeFixture(named: "ready-mole")
        let resolved = MoleBinaryLocator.resolveBundledBinary(bundledDirectory: bundled)
        XCTAssertEqual(resolved, bundled.appendingPathComponent("mo").path)
    }

    func testResolverReturnsNilWhenBundledMissingOrNonExecutableOrHelperMissing() throws {
        // Missing directory
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: nil))
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: tempRoot.appendingPathComponent("nonexistent")))

        // Non-executable `mo`
        let nonExecMo = try makeBundledRuntimeFixture(named: "nonexec-mo", executableMo: false)
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: nonExecMo))

        // Missing helper binary (`bin/analyze-go` or `bin/status-go`)
        let missingAnalyze = try makeBundledRuntimeFixture(named: "missing-analyze", includeAnalyzeHelper: false)
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: missingAnalyze))

        let missingStatus = try makeBundledRuntimeFixture(named: "missing-status", includeStatusHelper: false)
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: missingStatus))

        // Non-executable helper binary
        let nonExecAnalyze = try makeBundledRuntimeFixture(named: "nonexec-analyze", executableAnalyzeHelper: false)
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: nonExecAnalyze))

        // Missing core shell library
        let missingCommon = try makeBundledRuntimeFixture(named: "missing-common", includeCommonLib: false)
        XCTAssertNil(MoleBinaryLocator.resolveBundledBinary(bundledDirectory: missingCommon))
    }

    func testClearLegacyRuntimeDefaultsRemovesDeprecatedKeysOnly() throws {
        let suiteName = "com.wszf.MoleGUI.tests.legacy-defaults.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        defaults.set("/opt/homebrew/bin/mo", forKey: "MoleGUI.customMolePath")
        defaults.set("system", forKey: "MoleGUI.moleRuntimePreference")
        defaults.set("dark", forKey: "MoleGUI.appearance")

        MoleBinaryLocator.clearLegacyRuntimeDefaults(in: defaults)

        XCTAssertNil(defaults.object(forKey: "MoleGUI.customMolePath"))
        XCTAssertNil(defaults.object(forKey: "MoleGUI.moleRuntimePreference"))
        XCTAssertEqual(defaults.string(forKey: "MoleGUI.appearance"), "dark")

        // Calling again when keys are already absent is a safe no-op.
        MoleBinaryLocator.clearLegacyRuntimeDefaults(in: defaults)
        XCTAssertEqual(defaults.string(forKey: "MoleGUI.appearance"), "dark")
    }

    // MARK: - BundledMoleRuntime Preparation Tests

    func testBundledPrepareRemovesQuarantineInPlaceAndIsIdempotent() async throws {
        let bundled = try makeBundledRuntimeFixture(named: "quarantined-in-place")
        let analyzeURL = bundled.appendingPathComponent("bin/analyze-go")
        let statusURL = bundled.appendingPathComponent("bin/status-go")
        let moURL = bundled.appendingPathComponent("mo")

        setQuarantine(at: bundled)
        setQuarantine(at: moURL)
        setQuarantine(at: analyzeURL)
        setQuarantine(at: statusURL)
        XCTAssertTrue(BundledMoleRuntime.anyQuarantinedFile(in: bundled))

        let supportDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        let runtime = BundledMoleRuntime(
            sourceDirectory: bundled,
            supportBaseDirectory: supportDir,
            bundleVersion: "42"
        )

        let first = await runtime.prepare()
        XCTAssertEqual(first.status, .available(directory: bundled, usedFallbackCopy: false))
        XCTAssertFalse(BundledMoleRuntime.anyQuarantinedFile(in: bundled))
        XCTAssertFalse(FileManager.default.fileExists(atPath: supportDir.path), "In-place success should not copy to AppSupport")

        // Idempotent second call returns identical cached result
        let second = await runtime.prepare()
        XCTAssertEqual(second, first)
        XCTAssertEqual(runtime.cachedDirectory, bundled)
    }

    func testBundledPrepareFallsBackToApplicationSupportCopyWhenInPlaceRemovalFails() async throws {
        let bundled = try makeBundledRuntimeFixture(named: "translocated-ro", version: "1.75.0")
        let analyzeURL = bundled.appendingPathComponent("bin/analyze-go")
        let statusURL = bundled.appendingPathComponent("bin/status-go")
        setQuarantine(at: analyzeURL)
        setQuarantine(at: statusURL)

        let supportDir = tempRoot.appendingPathComponent("AppSupport", isDirectory: true)
        // Create an unrelated sibling folder to prove fallback copy never deletes anything else.
        let siblingIndex = supportDir.appendingPathComponent("index/keep.txt")
        try FileManager.default.createDirectory(at: siblingIndex.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "keep".write(to: siblingIndex, atomically: true, encoding: .utf8)

        let sourcePathPrefix = bundled.resolvingSymlinksInPath().path
        let runtime = BundledMoleRuntime(
            sourceDirectory: bundled,
            supportBaseDirectory: supportDir,
            bundleVersion: "99",
            removeQuarantine: { path in
                let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                if resolved.hasPrefix(sourcePathPrefix) {
                    // Simulate read-only AppTranslocation volume where removexattr fails with EROFS.
                    return false
                }
                return BundledMoleRuntime.defaultRemoveQuarantineAttribute(atPath: path)
            }
        )

        let result = await runtime.prepare()
        let expectedDest = supportDir
            .appendingPathComponent("mole-runtime", isDirectory: true)
            .appendingPathComponent("1.75.0-99", isDirectory: true)

        XCTAssertEqual(result.status, .available(directory: expectedDest, usedFallbackCopy: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedDest.appendingPathComponent(".ready").path))
        XCTAssertFalse(BundledMoleRuntime.anyQuarantinedFile(in: expectedDest))
        XCTAssertTrue(BundledMoleRuntime.hasExecutableLayout(at: expectedDest))
        XCTAssertTrue(FileManager.default.fileExists(atPath: siblingIndex.path), "Unrelated Application Support files must remain untouched")

        // Remove `.ready` marker and force re-prepare: should re-copy cleanly and recreate `.ready`.
        try FileManager.default.removeItem(at: expectedDest.appendingPathComponent(".ready"))
        let recopied = await runtime.prepare(forceRefresh: true)
        XCTAssertEqual(recopied.status, .available(directory: expectedDest, usedFallbackCopy: true))
        XCTAssertTrue(FileManager.default.fileExists(atPath: expectedDest.appendingPathComponent(".ready").path))
        XCTAssertFalse(BundledMoleRuntime.anyQuarantinedFile(in: expectedDest))
    }

    func testBundledPrepareCreatesFreshFallbackCopyWhenBuildNumberChanges() async throws {
        // Simulate Sparkle replacing the app bundle with a newer CFBundleVersion (100 -> 101)
        // even when the bundled Mole VERSION stays 1.75.0 (or advances to 1.76.0).
        let oldBundle = try makeBundledRuntimeFixture(named: "update-old-bundle", version: "1.75.0")
        try makeDummyExecutable(
            at: oldBundle.appendingPathComponent("mo"),
            script: "#!/bin/sh\necho \"payload-build-100\"\n"
        )
        setQuarantine(at: oldBundle.appendingPathComponent("bin/analyze-go"))

        let newBundle = try makeBundledRuntimeFixture(named: "update-new-bundle", version: "1.75.0")
        try makeDummyExecutable(
            at: newBundle.appendingPathComponent("mo"),
            script: "#!/bin/sh\necho \"payload-build-101\"\n"
        )
        setQuarantine(at: newBundle.appendingPathComponent("bin/analyze-go"))

        let supportDir = tempRoot.appendingPathComponent("AppSupportUpdate", isDirectory: true)
        let oldPrefix = oldBundle.resolvingSymlinksInPath().path
        let newPrefix = newBundle.resolvingSymlinksInPath().path

        let oldRuntime = BundledMoleRuntime(
            sourceDirectory: oldBundle,
            supportBaseDirectory: supportDir,
            bundleVersion: "100",
            removeQuarantine: { path in
                let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                if resolved.hasPrefix(oldPrefix) { return false }
                return BundledMoleRuntime.defaultRemoveQuarantineAttribute(atPath: path)
            }
        )
        let oldResult = await oldRuntime.prepare()
        let oldDest = supportDir.appendingPathComponent("mole-runtime/1.75.0-100", isDirectory: true)
        XCTAssertEqual(oldResult.status, .available(directory: oldDest, usedFallbackCopy: true))
        let oldMoText = try String(contentsOf: oldDest.appendingPathComponent("mo"), encoding: .utf8)
        XCTAssertTrue(oldMoText.contains("payload-build-100"))

        // After Sparkle updates the app to build 101, fallback copy must land in a fresh 1.75.0-101 directory
        // with the updated bundle payload instead of reusing 1.75.0-100.
        let newRuntime = BundledMoleRuntime(
            sourceDirectory: newBundle,
            supportBaseDirectory: supportDir,
            bundleVersion: "101",
            removeQuarantine: { path in
                let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
                if resolved.hasPrefix(newPrefix) { return false }
                return BundledMoleRuntime.defaultRemoveQuarantineAttribute(atPath: path)
            }
        )
        let newResult = await newRuntime.prepare()
        let newDest = supportDir.appendingPathComponent("mole-runtime/1.75.0-101", isDirectory: true)
        XCTAssertEqual(newResult.status, .available(directory: newDest, usedFallbackCopy: true))
        XCTAssertNotEqual(newDest, oldDest)
        XCTAssertTrue(FileManager.default.fileExists(atPath: newDest.appendingPathComponent(".ready").path))
        XCTAssertFalse(BundledMoleRuntime.anyQuarantinedFile(in: newDest))
        XCTAssertTrue(BundledMoleRuntime.hasExecutableLayout(at: newDest))
        let newMoText = try String(contentsOf: newDest.appendingPathComponent("mo"), encoding: .utf8)
        XCTAssertTrue(newMoText.contains("payload-build-101"))
        XCTAssertFalse(newMoText.contains("payload-build-100"))
    }

    func testBundledPrepareReturnsUnavailableWhenHelperMissing() async throws {
        let incomplete = try makeBundledRuntimeFixture(named: "missing-helper", includeAnalyzeHelper: false)
        let result = await BundledMoleRuntime.prepare(
            sourceDirectory: incomplete,
            supportBaseDirectory: tempRoot.appendingPathComponent("AppSupport", isDirectory: true),
            bundleVersion: "1"
        )
        XCTAssertFalse(result.isAvailable)
        XCTAssertNil(result.directory)
        XCTAssertTrue(result.unavailableReason?.contains("bin/analyze-go") == true)
    }

    // MARK: - LiveMoleRunner Bundled Execution, Self-Update Blocking & Test Injection

    func testLiveMoleRunnerBlocksUpdateRemoveTouchIDAndRunsBundledVersion() async throws {
        let bundled = try makeBundledRuntimeFixture(named: "bundled-block-test")
        let runner = LiveMoleRunner(bundledDirectory: bundled)

        XCTAssertEqual(runner.binaryPath(), bundled.appendingPathComponent("mo").path)

        for blockedArgs in [["update"], ["update", "--nightly"], ["--debug", "update"], ["remove"], ["touchid"]] {
            do {
                _ = try await runner.run(arguments: blockedArgs)
                XCTFail("Expected blockedForBundledRuntime for \(blockedArgs)")
            } catch let error as MoleRunnerError {
                guard case .blockedForBundledRuntime = error else {
                    XCTFail("Unexpected MoleRunnerError: \(error)")
                    return
                }
                XCTAssertEqual(error.errorDescription, "内置的 Mole 随 MoleGUI 一起更新，请升级 MoleGUI")
            }
        }

        // Read-only --version still works against dummy bundled script.
        let versionResult = try await runner.run(arguments: ["--version"])
        XCTAssertEqual(versionResult.exitCode, 0)
        XCTAssertEqual(LiveMoleRunner.parseVersionOutput(versionResult.stdout), "1.75.0")
    }

    func testLiveMoleRunnerReportsBinaryNotFoundWithoutBrewInstructions() async throws {
        let runner = LiveMoleRunner(bundledDirectory: nil)
        XCTAssertNil(runner.binaryPath())

        do {
            _ = try await runner.run(arguments: ["--version"])
            XCTFail("Expected MoleRunnerError.binaryNotFound")
        } catch let error as MoleRunnerError {
            guard case .binaryNotFound = error else {
                XCTFail("Unexpected MoleRunnerError: \(error)")
                return
            }
            let desc = try XCTUnwrap(error.errorDescription)
            XCTAssertFalse(desc.localizedCaseInsensitiveContains("brew"))
            XCTAssertTrue(desc.contains("重新下载 MoleGUI"))
        }
    }

    func testLiveMoleRunnerTestOnlyInjectionPointRunsFakeScript() async throws {
        let fakeScript = try makeDummyExecutable(
            at: tempRoot.appendingPathComponent("fake/mo"),
            script: "#!/bin/sh\necho \"Mole version 9.9.9-test\"\n"
        )
        let runner = LiveMoleRunner(testExecutableURL: fakeScript)
        XCTAssertEqual(runner.binaryPath(), fakeScript.path)

        let result = try await runner.run(arguments: ["--version"])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(LiveMoleRunner.parseVersionOutput(result.stdout), "9.9.9-test")

        // Self-update commands remain blocked even via the test-only injection point.
        do {
            _ = try await runner.run(arguments: ["update"])
            XCTFail("Expected blockedForBundledRuntime")
        } catch let error as MoleRunnerError {
            guard case .blockedForBundledRuntime = error else {
                XCTFail("Unexpected error: \(error)")
                return
            }
        }
    }

    func testLiveMoleRunnerAllowsNonBlockedAndParsesVersionOutput() {
        XCTAssertFalse(LiveMoleRunner.isBlockedForBundledRuntime(["--version"]))
        XCTAssertFalse(LiveMoleRunner.isBlockedForBundledRuntime(["status", "--json"]))
        XCTAssertFalse(LiveMoleRunner.isBlockedForBundledRuntime(["clean", "--dry-run"]))
        XCTAssertTrue(LiveMoleRunner.isBlockedForBundledRuntime(["update"]))
        XCTAssertTrue(LiveMoleRunner.isBlockedForBundledRuntime(["remove"]))
        XCTAssertTrue(LiveMoleRunner.isBlockedForBundledRuntime(["touchid"]))

        XCTAssertEqual(LiveMoleRunner.parseVersionOutput("\u{001B}[32mMole version 1.75.0\u{001B}[0m\n"), "1.75.0")
        XCTAssertEqual(LiveMoleRunner.parseVersionOutput("1.75.0\n"), "1.75.0")
        XCTAssertNil(LiveMoleRunner.parseVersionOutput("   \n\n"))
    }

    // MARK: - VERSION & SOURCE.txt Metadata Parsing

    func testBundledMetadataParsesVersionAndSourceTxt() throws {
        let bundled = try makeBundledRuntimeFixture(named: "meta-mole", version: "1.75.0", tag: "V1.75.0")
        let meta = BundledMoleMetadata.load(from: bundled)
        XCTAssertEqual(meta.version, "1.75.0")
        XCTAssertEqual(meta.sourceTagURL?.absoluteString, "https://github.com/tw93/Mole/tree/V1.75.0")
        XCTAssertEqual(meta.sourceTagLabel, "V1.75.0")
        XCTAssertEqual(meta.licenseFileURL, bundled.appendingPathComponent("LICENSE"))
        XCTAssertEqual(meta.sourceFileURL, bundled.appendingPathComponent("SOURCE.txt"))

        // Fallback URL constructed from VERSION when SOURCE.txt has no Source: line
        let fallback = BundledMoleMetadata.parse(
            versionContents: "  1.76.2 \n",
            sourceContents: "License: GPL-3.0\n",
            directory: nil
        )
        XCTAssertEqual(fallback.version, "1.76.2")
        XCTAssertEqual(fallback.sourceTagURL?.absoluteString, "https://github.com/tw93/Mole/tree/V1.76.2")
        XCTAssertEqual(fallback.sourceTagLabel, "V1.76.2")
        XCTAssertNil(fallback.licenseFileURL)

        // Empty inputs produce nil metadata cleanly
        let empty = BundledMoleMetadata.parse(versionContents: "  \n", sourceContents: nil, directory: nil)
        XCTAssertNil(empty.version)
        XCTAssertNil(empty.sourceTagURL)
        XCTAssertNil(empty.sourceTagLabel)
    }
}
