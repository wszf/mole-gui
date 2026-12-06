import Foundation
import MoleCore
import XCTest

final class DiskClassificationTests: XCTestCase {
    // MARK: - 1. Code Repository (`.git` child hint, manifests, source code)

    func testCodeRepositoryFromGitChildHint() {
        let cat = DiskItemClassifier.classify(
            path: "/Users/dev/Scratch/my-cool-app",
            name: "my-cool-app",
            isDir: true,
            directChildNames: [".git", "README.md", "Sources"]
        )
        XCTAssertEqual(cat, .codeRepo)
    }

    func testCodeRepositoryFromSourceFilesAndDirs() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/app/Sources/Main.swift", name: "Main.swift", isDir: false),
            .codeRepo
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/app/src/index.ts", name: "index.ts", isDir: false),
            .codeRepo
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/app/src", name: "src", isDir: true),
            .codeRepo
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(
                path: "/Users/dev/Scratch/swift-pkg",
                name: "swift-pkg",
                isDir: true,
                directChildNames: ["Package.swift", "Sources"]
            ),
            .codeRepo
        )
    }

    // MARK: - 2. Git Objects

    func testGitObjectsClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/mole-gui/.git", name: ".git", isDir: true),
            .gitObjects
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(
                path: "/Users/dev/Projects/mole-gui/.git/objects/pack/pack-1a2b.pack",
                name: "pack-1a2b.pack",
                isDir: false
            ),
            .gitObjects
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Mirrors/kernel.git", name: "kernel.git", isDir: true),
            .gitObjects
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(
                path: "/Users/dev/Mirrors/bare-mirror",
                name: "bare-mirror",
                isDir: true,
                directChildNames: ["HEAD", "objects", "refs"]
            ),
            .gitObjects
        )
    }

    // MARK: - 3. Cache (including nested precedence over dependencies & toolchains)

    func testCacheClassificationAndPrecedence() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Library/Caches/com.apple.Safari", name: "com.apple.Safari", isDir: true),
            .cache
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/.cache", name: ".cache", isDir: true),
            .cache
        )
        // node_modules/.cache must classify as cache (not dependencies)
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/web/node_modules/.cache", name: ".cache", isDir: true),
            .cache
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/web/node_modules/.cache/babel-loader", name: "babel-loader", isDir: true),
            .cache
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/app/__pycache__", name: "__pycache__", isDir: true),
            .cache
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Library/Caches/Homebrew/downloads", name: "downloads", isDir: true),
            .cache
        )
    }

    // MARK: - 4. Build Artifacts (precedence over toolchains & code repos)

    func testBuildArtifactsClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/app/build", name: "build", isDir: true),
            .buildArtifacts
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/app/dist", name: "dist", isDir: true),
            .buildArtifacts
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/rust-app/target", name: "target", isDir: true),
            .buildArtifacts
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/next-app/.next", name: ".next", isDir: true),
            .buildArtifacts
        )
        // DerivedData inside ~/Library/Developer/Xcode must be buildArtifacts, not toolchains
        XCTAssertEqual(
            DiskItemClassifier.classify(
                path: "/Users/dev/Library/Developer/Xcode/DerivedData",
                name: "DerivedData",
                isDir: true
            ),
            .buildArtifacts
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Archives/App.xcarchive", name: "App.xcarchive", isDir: true),
            .buildArtifacts
        )
    }

    // MARK: - 5. Dependencies

    func testDependenciesClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/web/node_modules", name: "node_modules", isDir: true),
            .dependencies
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/ios/Pods", name: "Pods", isDir: true),
            .dependencies
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/ml/.venv", name: ".venv", isDir: true),
            .dependencies
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/go-service/vendor", name: "vendor", isDir: true),
            .dependencies
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/go/pkg/mod/github.com", name: "github.com", isDir: true),
            .dependencies
        )
    }

    // MARK: - 6. Toolchains

    func testToolchainsClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/.rustup", name: ".rustup", isDir: true),
            .toolchains
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/.cargo", name: ".cargo", isDir: true),
            .toolchains
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Applications/Xcode.app", name: "Xcode.app", isDir: true),
            .toolchains
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(
                path: "/Users/dev/Library/Developer/CoreSimulator",
                name: "CoreSimulator",
                isDir: true
            ),
            .toolchains
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/opt/homebrew", name: "homebrew", isDir: true),
            .toolchains
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/SDKs/MacOSX15.sdk", name: "MacOSX15.sdk", isDir: true),
            .toolchains
        )
    }

    // MARK: - 7. Media (Images, Video, Audio, Media Libraries)

    func testMediaClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Desktop/photo.heic", name: "photo.heic", isDir: false),
            .media
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/demo/recording.mp4", name: "recording.mp4", isDir: false),
            .media
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Desktop/master.flac", name: "master.flac", isDir: false),
            .media
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Pictures/Photos Library.photoslibrary", name: "Photos Library.photoslibrary", isDir: true),
            .media
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Movies", name: "Movies", isDir: true),
            .media
        )
    }

    // MARK: - 8. Archives & Installers

    func testArchivesAndInstallersClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Downloads/MoleGUI.dmg", name: "MoleGUI.dmg", isDir: false),
            .archives
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Downloads/CommandLineTools.pkg", name: "CommandLineTools.pkg", isDir: false),
            .archives
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Downloads/ubuntu-24.04.iso", name: "ubuntu-24.04.iso", isDir: false),
            .archives
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Documents/backup-2026.zip", name: "backup-2026.zip", isDir: false),
            .archives
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Downloads/dataset.tar.gz", name: "dataset.tar.gz", isDir: false),
            .archives
        )
    }

    // MARK: - 9. Documents

    func testDocumentsClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Desktop/quarterly-report.pdf", name: "quarterly-report.pdf", isDir: false),
            .documents
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Desktop/roadmap.docx", name: "roadmap.docx", isDir: false),
            .documents
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Projects/mole-gui/README.md", name: "README.md", isDir: false),
            .documents
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Documents", name: "Documents", isDir: true),
            .documents
        )
    }

    // MARK: - 10. Applications

    func testApplicationsClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Applications/Visual Studio Code.app", name: "Visual Studio Code.app", isDir: true),
            .applications
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Applications", name: "Applications", isDir: true),
            .applications
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Library/PreferencePanes/Custom.prefPane", name: "Custom.prefPane", isDir: true),
            .applications
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/System/Applications/Safari.app", name: "Safari.app", isDir: true),
            .applications
        )
    }

    // MARK: - 11. System

    func testSystemClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/System/Library/CoreServices", name: "CoreServices", isDir: true),
            .system
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/usr/bin", name: "bin", isDir: true),
            .system
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/bin", name: "bin", isDir: true),
            .system
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/private/var/db", name: "db", isDir: true),
            .system
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Library/Apple", name: "Apple", isDir: true),
            .system
        )
    }

    // MARK: - 12. Other & Aggregate Tiles

    func testOtherAndAggregateClassification() {
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "/Users/dev/Scratch/random-blob.bin", name: "random-blob.bin", isDir: false),
            .other
        )
        XCTAssertEqual(
            DiskItemClassifier.classify(path: "", name: "其他 14 项", isDir: false, isAggregate: true),
            .other
        )
    }

    // MARK: - 13. NativeDiskScanTree Propagates `.git` Child Hint Automatically

    func testNativeDiskScanTreeDetectsGitRepoChildHint() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("molegui-p16-git-hint-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        let repoDir = root.appendingPathComponent("opaque-folder-name", isDirectory: true)
        let gitDir = repoDir.appendingPathComponent(".git", isDirectory: true)
        let plainDir = root.appendingPathComponent("plain-folder", isDirectory: true)
        try fm.createDirectory(at: gitDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: plainDir, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 4096).write(to: gitDir.appendingPathComponent("HEAD"))
        try Data(repeating: 0x42, count: 4096).write(to: plainDir.appendingPathComponent("blob.bin"))

        let scanner = LiveNativeDiskScanner()
        let handle = scanner.startScan(rootPath: root.path)
        let tree = try await handle.resultTask.value

        let snap = try XCTUnwrap(tree.snapshot(at: root.path, mode: .allocated))
        let repoEntry = try XCTUnwrap(snap.entries.first(where: { $0.name == "opaque-folder-name" }))
        let plainEntry = try XCTUnwrap(snap.entries.first(where: { $0.name == "plain-folder" }))

        XCTAssertEqual(repoEntry.category, .codeRepo)
        XCTAssertEqual(repoEntry.resolvedCategory, .codeRepo)
        XCTAssertEqual(plainEntry.category, .other)

        // Drilling into the repo classifies `.git` itself as `.gitObjects`
        let innerSnap = try XCTUnwrap(tree.snapshot(at: repoDir.path, mode: .allocated))
        let gitEntry = try XCTUnwrap(innerSnap.entries.first(where: { $0.name == ".git" }))
        XCTAssertEqual(gitEntry.category, .gitObjects)
    }

    // MARK: - 14. Category Breakdown Summary

    func testCategoryBreakdownSummaryOrdersByMetricAndExcludesAggregate() {
        let entries: [AnalyzeEntry] = [
            AnalyzeEntry(scanStatus: .complete, name: "dist", path: "/Users/dev/app/dist", size: 500, isDir: true, fileCount: 5),
            AnalyzeEntry(scanStatus: .complete, name: "build", path: "/Users/dev/app/build", size: 300, isDir: true, fileCount: 3),
            AnalyzeEntry(scanStatus: .complete, name: "video.mp4", path: "/Users/dev/video.mp4", size: 1200, isDir: false, fileCount: 1),
            AnalyzeEntry(scanStatus: .complete, name: "其他 5 项", path: "", size: 9999, isDir: false, isAggregate: true, fileCount: 50),
        ]

        let byBytes = DiskItemClassifier.summarize(entries: entries, measureMode: .allocated)
        XCTAssertEqual(byBytes.map(\.category), [.media, .buildArtifacts])
        XCTAssertEqual(byBytes[0].totalBytes, 1200)
        XCTAssertEqual(byBytes[0].itemCount, 1)
        XCTAssertEqual(byBytes[0].share, 1200.0 / 2000.0, accuracy: 0.0001)
        XCTAssertEqual(byBytes[1].totalBytes, 800)
        XCTAssertEqual(byBytes[1].itemCount, 2)

        // Switching measureMode to fileCount re-ranks buildArtifacts (8 files) ahead of media (1 file)
        let byFiles = DiskItemClassifier.summarize(entries: entries, measureMode: .fileCount)
        XCTAssertEqual(byFiles.map(\.category), [.buildArtifacts, .media])
        XCTAssertEqual(byFiles[0].totalMetricValue, 8)
    }

    // MARK: - 15. List Pagination with Category Filter + Text Query Combined

    func testListPaginationFiltersByCategoryAndQuery() {
        let entries: [AnalyzeEntry] = [
            AnalyzeEntry(scanStatus: .complete, name: "alpha-dist", path: "/Users/dev/a/dist", size: 1000, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "beta-build", path: "/Users/dev/b/build", size: 900, isDir: true),
            AnalyzeEntry(scanStatus: .complete, name: "clip.mp4", path: "/Users/dev/clip.mp4", size: 800, isDir: false),
            AnalyzeEntry(scanStatus: .complete, name: "poster.png", path: "/Users/dev/poster.png", size: 700, isDir: false),
            AnalyzeEntry(scanStatus: .complete, name: "其他 2 项", path: "", size: 500, isDir: false, isAggregate: true),
        ]

        let mediaOnly = AnalyzeListPagination.paginate(
            entries: entries,
            filterQuery: "",
            pageIndex: 0,
            categoryFilter: .media
        )
        XCTAssertTrue(mediaOnly.isFiltered)
        XCTAssertEqual(mediaOnly.categoryFilter, .media)
        XCTAssertEqual(mediaOnly.totalMatchingCount, 2)
        XCTAssertEqual(mediaOnly.entries.map(\.name), ["clip.mp4", "poster.png"])

        let combined = AnalyzeListPagination.paginate(
            entries: entries,
            filterQuery: "poster",
            pageIndex: 0,
            categoryFilter: .media
        )
        XCTAssertEqual(combined.totalMatchingCount, 1)
        XCTAssertEqual(combined.entries.map(\.name), ["poster.png"])
    }

    // MARK: - 16. Safety Invariant: Classification Is Display-Only & Never Alters Removal Validation

    func testClassificationNeverAltersPathValidation() {
        let validator = AnalyzePathValidator(homeDirectory: "/Users/tester")

        // Protected paths remain strictly refused regardless of their display category
        let protectedCases: [(path: String, name: String, isDir: Bool, expectedCategory: DiskItemCategory)] = [
            ("/System/Library/CoreServices", "CoreServices", true, .system),
            ("/Volumes/ExternalSSD/build", "build", true, .buildArtifacts),
            ("/Volumes/ExternalSSD/Caches", "Caches", true, .cache),
            ("/Applications/Xcode.app", "Xcode.app", true, .toolchains),
            ("/usr/bin", "bin", true, .system),
            ("/Users/tester/Library", "Library", true, .other),
        ]

        for item in protectedCases {
            let cat = DiskItemClassifier.classify(path: item.path, name: item.name, isDir: item.isDir)
            XCTAssertEqual(cat, item.expectedCategory, "Unexpected category for \(item.path)")
            if item.path != "/Applications/Xcode.app" {
                XCTAssertNotNil(
                    validator.validationFailureReason(for: item.path),
                    "Protected path \(item.path) MUST remain refused regardless of category \(cat.displayName)"
                )
            }
        }
    }
}
