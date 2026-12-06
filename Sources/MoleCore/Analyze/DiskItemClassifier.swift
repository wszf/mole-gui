import Foundation

// MARK: - Disk Item Category (Stage p16 — Display-Only Classification)

/// Display-only category assigned to disk analysis entries (treemap tiles, tooltips,
/// inspector details, and list rows).
///
/// **Safety invariant**: Classification is purely visual/informational and MUST NEVER
/// alter `AnalyzePathValidator`, marking eligibility, or any deletion behavior.
public enum DiskItemCategory: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case codeRepo = "code_repo"
    case gitObjects = "git_objects"
    case cache = "cache"
    case buildArtifacts = "build_artifacts"
    case dependencies = "dependencies"
    case toolchains = "toolchains"
    case media = "media"
    case archives = "archives"
    case documents = "documents"
    case applications = "applications"
    case system = "system"
    case other = "other"

    public var id: String { rawValue }

    /// Concise Chinese category name shown in badges, legends, filter chips, and tooltips.
    public var displayName: String {
        switch self {
        case .codeRepo: return "代码仓库"
        case .gitObjects: return "Git 对象"
        case .cache: return "缓存"
        case .buildArtifacts: return "构建产物"
        case .dependencies: return "依赖"
        case .toolchains: return "工具链"
        case .media: return "媒体"
        case .archives: return "压缩包与安装包"
        case .documents: return "文档"
        case .applications: return "应用"
        case .system: return "系统"
        case .other: return "其他"
        }
    }

    /// Shorter label for compact treemap tile pills.
    public var shortLabel: String {
        switch self {
        case .archives: return "压缩/安装包"
        default: return displayName
        }
    }

    /// Standard macOS 14+ SF Symbol name representing this category.
    public var symbolName: String {
        switch self {
        case .codeRepo: return "chevron.left.forwardslash.chevron.right"
        case .gitObjects: return "arrow.triangle.branch"
        case .cache: return "bolt.circle.fill"
        case .buildArtifacts: return "hammer.fill"
        case .dependencies: return "shippingbox.fill"
        case .toolchains: return "wrench.and.screwdriver.fill"
        case .media: return "photo.on.rectangle.angled"
        case .archives: return "doc.zipper"
        case .documents: return "doc.text.fill"
        case .applications: return "app.badge.fill"
        case .system: return "gearshape.2.fill"
        case .other: return "square.grid.2x2.fill"
        }
    }

    /// Brief Chinese description for accessibility / tooltips.
    public var subtitle: String {
        switch self {
        case .codeRepo: return "含 .git 的项目仓库或源代码目录/文件"
        case .gitObjects: return ".git 元数据、对象库与包文件"
        case .cache: return "应用缓存、编译缓存与临时加速数据"
        case .buildArtifacts: return "编译输出目录（build / dist / target / DerivedData 等）"
        case .dependencies: return "第三方依赖包（node_modules / Pods / .venv / vendor 等）"
        case .toolchains: return "开发工具链、SDK、模拟器与包管理器"
        case .media: return "图片、视频、音频与媒体资料库"
        case .archives: return "压缩归档与系统安装包（zip / dmg / pkg / iso 等）"
        case .documents: return "办公文档、PDF、表格与笔记文件"
        case .applications: return "macOS 应用程序与系统插件"
        case .system: return "macOS 系统目录、底层服务与保护路径"
        case .other: return "其他未归类文件或聚合项"
        }
    }
}

// MARK: - Category Breakdown Summary

public struct DiskCategoryBreakdown: Identifiable, Sendable, Equatable {
    public var id: String { category.id }
    public let category: DiskItemCategory
    public let itemCount: Int
    public let totalMetricValue: Int64
    public let totalBytes: Int64
    public let share: Double

    public init(
        category: DiskItemCategory,
        itemCount: Int,
        totalMetricValue: Int64,
        totalBytes: Int64,
        share: Double
    ) {
        self.category = category
        self.itemCount = itemCount
        self.totalMetricValue = totalMetricValue
        self.totalBytes = totalBytes
        self.share = share.isFinite ? min(max(share, 0), 1) : 0
    }
}

// MARK: - Pure Classifier

/// Pure, deterministic, side-effect-free classifier for disk entries.
/// Inspired by DiskTree's path-based categorization (`src/disk.ts`) and extended with
/// macOS-native categories, archive/installer recognition, and direct-child hints (such as `.git`).
public enum DiskItemClassifier: Sendable {
    /// Marker direct-child names inspected by `NativeDiskScanTree` when projecting directory hints.
    public static let significantDirectoryHintNames: Set<String> = [
        ".git",
        "head",
        "objects",
        "refs",
        "package.swift",
        "cargo.toml",
        "go.mod",
        "pyproject.toml",
        "package.json",
        "pom.xml",
        "build.gradle",
        "build.gradle.kts",
    ]

    // MARK: Lookup Tables

    private static let cacheExactNames: Set<String> = [
        "caches",
        "cache",
        ".cache",
        "cacheddata",
        "gpucache",
        "code cache",
        "shadercache",
        "httpstorages",
        "webkit",
        ".parcel-cache",
        ".eslintcache",
        ".stylelintcache",
        ".sass-cache",
        ".turbo",
        ".vite",
        ".nx",
        "__pycache__",
        ".pytest_cache",
        ".mypy_cache",
        ".ruff_cache",
        "pip-cache",
        "user caches",
        "system caches",
        "app caches",
        "browser caches",
    ]

    private static let cachePathComponents: Set<String> = [
        "caches",
        ".cache",
        "cacheddata",
        "gpucache",
        "code cache",
        "shadercache",
        "httpstorages",
        "__pycache__",
        ".pytest_cache",
        ".mypy_cache",
        ".ruff_cache",
        ".parcel-cache",
        ".turbo",
        ".vite",
        ".nx",
    ]

    private static let buildExactNames: Set<String> = [
        "deriveddata",
        "build",
        "dist",
        "target",
        ".build",
        ".next",
        ".nuxt",
        ".svelte-kit",
        ".output",
        ".astro",
        ".docusaurus",
        "storybook-static",
        ".dart_tool",
        "bazel-out",
        "bazel-bin",
        "intermediates.noindex",
        "precompiledheaders",
        "xcuserdata",
    ]

    private static let buildAncestorComponents: Set<String> = [
        "deriveddata",
        ".build",
        ".next",
        ".nuxt",
        ".svelte-kit",
        ".dart_tool",
        "bazel-out",
        "bazel-bin",
        "intermediates.noindex",
        "build",
        "dist",
        "target",
    ]

    private static let buildExtensions: Set<String> = [
        "o", "obj", "a", "lo", "la",
        "pyc", "pyo", "class", "dex", "wasm",
        "xcarchive", "dsym", "ipa", "apk", "aab", "map",
    ]

    private static let dependencyNames: Set<String> = [
        "node_modules",
        "pods",
        ".venv",
        "venv",
        "virtualenv",
        "vendor",
        "bower_components",
        "jspm_packages",
        ".pnpm-store",
        "carthage",
        "site-packages",
        ".pub-cache",
        ".yarn",
    ]

    private static let toolchainNames: Set<String> = [
        ".rustup",
        ".cargo",
        "toolchains",
        "sdks",
        "xcode",
        "xcode.app",
        "coresimulator",
        "xctestdevices",
        "ios devicesupport",
        "watchos devicesupport",
        "tvos devicesupport",
        "visionos devicesupport",
        "homebrew",
        "cellar",
        "linuxbrew",
        ".nvm",
        ".pyenv",
        ".rbenv",
        ".asdf",
        ".mise",
        ".volta",
        ".bun",
        ".deno",
        ".goenv",
        ".sdkman",
        ".jenv",
        ".android",
        "android",
        "commandlinetools",
        "miniconda",
        "miniconda3",
        "anaconda",
        "anaconda3",
        "conda",
        "xcode simulators",
    ]

    private static let toolchainExtensions: Set<String> = [
        "sdk", "xctoolchain", "simruntime",
    ]

    private static let applicationExtensions: Set<String> = [
        "app", "prefpane", "qlgenerator", "saver", "mdimporter",
        "plugin", "component", "vst", "vst3", "au", "appex",
        "action", "workflow",
    ]

    private static let archiveAndInstallerBundleExtensions: Set<String> = [
        "dmg", "pkg", "mpkg", "iso", "img", "xip", "ipsw",
        "sparseimage", "sparsebundle", "msi", "exe", "deb", "rpm", "appimage",
    ]

    private static let archiveFileExtensions: Set<String> = [
        "zip", "tar", "gz", "tgz", "bz2", "tbz2", "xz", "txz",
        "zst", "lz4", "lzma", "7z", "rar", "cab", "cpio",
        "jar", "war", "ear", "whl", "nupkg", "crate",
    ]

    private static let archiveDirNames: Set<String> = [
        "installers", "archives", "安装包",
    ]

    private static let mediaImageExtensions: Set<String> = [
        "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif",
        "bmp", "tiff", "tif", "svg", "ico", "icns", "psd", "ai", "eps",
        "raw", "cr2", "cr3", "nef", "arw", "dng", "orf", "rw2",
        "exr", "hdr", "jxl",
    ]

    private static let mediaVideoExtensions: Set<String> = [
        "mp4", "mov", "mkv", "avi", "wmv", "flv", "webm", "m4v",
        "mpg", "mpeg", "m2ts", "mts", "3gp", "ogv", "vob", "rmvb", "f4v",
    ]

    private static let mediaAudioExtensions: Set<String> = [
        "mp3", "wav", "flac", "aac", "m4a", "ogg", "oga", "opus",
        "wma", "aiff", "aif", "alac", "mid", "midi", "caf", "amr", "ape",
    ]

    private static let mediaBundleExtensions: Set<String> = [
        "photoslibrary", "musiclibrary", "tvlibrary", "fcpbundle",
        "imovielibrary", "logicx", "band",
    ]

    private static let mediaDirNames: Set<String> = [
        "pictures", "photos", "movies", "videos", "music", "audio",
        "media", "screenshots", "dcim", "podcasts",
        "图片", "影片", "视频", "音乐",
    ]

    private static let documentExtensions: Set<String> = [
        "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx",
        "pages", "numbers", "key", "keynote",
        "odt", "ods", "odp", "rtf", "rtfd",
        "txt", "md", "markdown", "mdx", "rst", "adoc", "tex",
        "epub", "mobi", "azw3", "csv", "tsv", "org", "xmind", "opml",
    ]

    private static let documentDirNames: Set<String> = [
        "documents", "docs", "books", "ebooks", "notes", "papers", "manuals",
        "文档", "文稿",
    ]

    private static let codeFileExtensions: Set<String> = [
        "swift", "rs", "ts", "tsx", "js", "jsx", "mjs", "cjs",
        "py", "pyi", "go", "rb", "java", "kt", "kts",
        "c", "cc", "cpp", "cxx", "h", "hh", "hpp", "m", "mm",
        "cs", "fs", "php", "sh", "zsh", "bash", "fish",
        "sql", "graphql", "gql", "proto", "vue", "svelte", "astro",
        "dart", "zig", "lua", "scala", "ex", "exs", "erl",
        "clj", "cljs", "hs", "ml", "mli", "r", "jl", "nim", "sol",
        "html", "htm", "css", "scss", "sass", "less",
        "toml", "yaml", "yml", "json", "jsonc", "xml", "gradle", "cmake",
    ]

    private static let codeConfigFileNames: Set<String> = [
        "makefile", "dockerfile", "cmakelists.txt",
        "package.json", "cargo.toml", "package.swift", "go.mod",
        "pyproject.toml", "gemfile", "podfile", "rakefile",
        "justfile", "project.yml", ".gitignore", ".gitattributes", ".editorconfig",
    ]

    private static let codeDirNames: Set<String> = [
        "src", "sources", "tests", "scripts",
        "projects", "repos", "repositories", "github", "gitlab",
        "code", "workspace", "workspaces",
    ]

    private static let projectManifestChildHints: Set<String> = [
        "package.swift", "cargo.toml", "go.mod", "pyproject.toml",
        "package.json", "pom.xml", "build.gradle", "build.gradle.kts",
    ]

    // MARK: Public Classification API

    /// Pure classification function based on path, name, file/dir kind, and optional direct child names.
    public static func classify(
        path: String,
        name: String = "",
        isDir: Bool = false,
        directChildNames: Set<String> = [],
        isAggregate: Bool = false
    ) -> DiskItemCategory {
        if isAggregate {
            return .other
        }

        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedPath: String
        if trimmedPath.isEmpty {
            normalizedPath = ""
        } else if trimmedPath.hasPrefix("/") && !trimmedPath.contains("/..") && !trimmedPath.contains("/./") && !trimmedPath.contains("//") && !trimmedPath.hasPrefix("/private/var/") && !trimmedPath.hasPrefix("/private/tmp/") && !trimmedPath.hasPrefix("/private/etc/") {
            normalizedPath = (trimmedPath.count > 1 && trimmedPath.hasSuffix("/")) ? String(trimmedPath.dropLast()) : trimmedPath
        } else {
            normalizedPath = NativeDiskScanTree.normalizePath(trimmedPath)
        }
        let lowerPath = normalizedPath.lowercased()
        let components = lowerPath.split(separator: "/").map(String.init)

        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveName: String
        if !trimmedName.isEmpty {
            effectiveName = trimmedName
        } else if normalizedPath.isEmpty || normalizedPath == "/" {
            effectiveName = normalizedPath
        } else if let slash = normalizedPath.lastIndex(of: "/") {
            effectiveName = String(normalizedPath[normalizedPath.index(after: slash)...])
        } else {
            effectiveName = normalizedPath
        }
        let lowerName = effectiveName.lowercased()
        let ext: String = {
            guard let dot = lowerName.lastIndex(of: "."), dot != lowerName.startIndex else { return "" }
            let after = lowerName.index(after: dot)
            guard after < lowerName.endIndex else { return "" }
            return String(lowerName[after...])
        }()
        let lowerHints = directChildNames.isEmpty ? Set<String>() : Set(directChildNames.map { $0.lowercased() })

        // 1. Git objects (.git directory, anything inside .git/*, bare *.git repos)
        if lowerName == ".git" || components.contains(".git") {
            return .gitObjects
        }
        if isDir && lowerName.hasSuffix(".git") && lowerName.count > 4 {
            return .gitObjects
        }
        if isDir && lowerHints.contains("head") && lowerHints.contains("objects") && lowerHints.contains("refs") {
            return .gitObjects
        }
        if !isDir && ["pack", "idx", "rev", "bitmap"].contains(ext) && components.contains("objects") {
            return .gitObjects
        }

        // 2. Caches (specific descendants beat dependencies, toolchains, and system ancestors:
        //    e.g., node_modules/.cache, ~/Library/Caches, /Library/Caches, Homebrew/downloads)
        if cacheExactNames.contains(lowerName)
            || components.contains(where: { cachePathComponents.contains($0) })
            || (components.contains("cache") && !components.contains("src") && !components.contains("sources"))
            || lowerPath.contains("/homebrew/downloads")
            || lowerPath.contains("/org.swift.swiftpm")
            || (isDir && (lowerName.hasSuffix("-cache") || lowerName.hasSuffix("_cache")))
        {
            return .cache
        }

        // 3. macOS System internals (checked before buildArtifacts so /bin, /usr/bin, /System
        //    are never mistaken for project build directories; preserves /opt/homebrew & /System/Applications/*.app)
        if isSystemPath(lowerPath: lowerPath, components: components, lowerName: lowerName, ext: ext) {
            return .system
        }

        // 4. Build artifacts (DerivedData, build, dist, target, .next, .build, .xcarchive, .dSYM, ...)
        if isBuildArtifact(
            lowerName: lowerName,
            ext: ext,
            isDir: isDir,
            components: components
        ) {
            return .buildArtifacts
        }

        // 5. Dependencies (node_modules, Pods, .venv, vendor, pkg/mod, ...)
        if dependencyNames.contains(lowerName)
            || components.contains(where: { dependencyNames.contains($0) })
            || lowerPath.contains("/pkg/mod")
            || lowerPath.contains("/.nuget/packages")
        {
            return .dependencies
        }

        // 6. Toolchains (.rustup, .cargo, Xcode, CoreSimulator, SDKs, Homebrew, ...)
        if isToolchain(lowerPath: lowerPath, components: components, lowerName: lowerName, ext: ext) {
            return .toolchains
        }

        // 7. Code repository detected directly via `.git` child hint
        if isDir && lowerHints.contains(".git") {
            return .codeRepo
        }

        // 8. Applications (.app, .prefPane, plugins, /Applications, ~/Applications)
        if applicationExtensions.contains(ext)
            || lowerPath == "/applications"
            || (components.count == 3 && components[0] == "users" && components[2] == "applications")
            || (isDir && (lowerName == "applications" || lowerName == "应用程序"))
        {
            return .applications
        }

        // 9. Archives & Installers (dmg, pkg, iso, zip, tar.gz, xip, ...)
        if archiveAndInstallerBundleExtensions.contains(ext)
            || (!isDir && archiveFileExtensions.contains(ext))
            || (isDir && archiveDirNames.contains(lowerName))
        {
            return .archives
        }

        // 10. Media (images / video / audio by extension, media bundles, or media directories)
        if mediaBundleExtensions.contains(ext)
            || (!isDir && (mediaImageExtensions.contains(ext) || mediaVideoExtensions.contains(ext) || mediaAudioExtensions.contains(ext)))
            || (isDir && mediaDirNames.contains(lowerName))
        {
            return .media
        }

        // 11. Documents (office / PDF / markdown / text by extension, or document directories)
        if documentExtensions.contains(ext)
            || (isDir && documentDirNames.contains(lowerName))
        {
            return .documents
        }

        // 12. Code files, source directories, and project manifest directories
        if (!isDir && (codeFileExtensions.contains(ext) || codeConfigFileNames.contains(lowerName)))
            || (isDir && codeDirNames.contains(lowerName))
            || (isDir && !lowerHints.isDisjoint(with: projectManifestChildHints))
        {
            return .codeRepo
        }

        // 13. Broad ancestor fallbacks for files without recognized extensions
        if components.contains(where: { mediaDirNames.contains($0) }) {
            return .media
        }
        if components.contains(where: { documentDirNames.contains($0) }) {
            return .documents
        }

        return .other
    }

    /// Convenience overload classifying an `AnalyzeEntry` (prefers precomputed `entry.category`).
    public static func classify(entry: AnalyzeEntry) -> DiskItemCategory {
        if let precomputed = entry.category {
            return precomputed
        }
        return classify(
            path: entry.path,
            name: entry.name,
            isDir: entry.isDir,
            directChildNames: [],
            isAggregate: entry.isAggregate
        )
    }

    /// Aggregates entries into a sorted category breakdown for legend and filter chips.
    /// Excludes aggregate buckets (`其他 N 项`) and zero-item categories.
    public static func summarize(
        entries: [AnalyzeEntry],
        measureMode: DiskMeasureMode
    ) -> [DiskCategoryBreakdown] {
        var counts: [DiskItemCategory: Int] = [:]
        var metrics: [DiskItemCategory: Int64] = [:]
        var bytes: [DiskItemCategory: Int64] = [:]
        var totalMetric: Int64 = 0

        for entry in entries where !entry.isAggregate {
            let category = classify(entry: entry)
            let metric = max(0, entry.metricValue(for: measureMode))
            let byteVal = max(0, entry.size)
            counts[category, default: 0] += 1
            metrics[category, default: 0] += metric
            bytes[category, default: 0] += byteVal
            totalMetric += metric
        }

        let allOrder = Dictionary(uniqueKeysWithValues: DiskItemCategory.allCases.enumerated().map { ($1, $0) })

        return counts.keys
            .map { cat in
                let metric = metrics[cat, default: 0]
                let share = totalMetric > 0 ? Double(metric) / Double(totalMetric) : 0
                return DiskCategoryBreakdown(
                    category: cat,
                    itemCount: counts[cat, default: 0],
                    totalMetricValue: metric,
                    totalBytes: bytes[cat, default: 0],
                    share: share
                )
            }
            .sorted { lhs, rhs in
                if lhs.totalMetricValue != rhs.totalMetricValue {
                    return lhs.totalMetricValue > rhs.totalMetricValue
                }
                if lhs.totalBytes != rhs.totalBytes {
                    return lhs.totalBytes > rhs.totalBytes
                }
                if lhs.itemCount != rhs.itemCount {
                    return lhs.itemCount > rhs.itemCount
                }
                return (allOrder[lhs.category] ?? 0) < (allOrder[rhs.category] ?? 0)
            }
    }

    // MARK: Private Helpers

    private static func isSystemPath(
        lowerPath: String,
        components: [String],
        lowerName: String,
        ext: String
    ) -> Bool {
        if components.contains(".trash") || lowerName == ".trash" {
            return true
        }

        if let first = components.first {
            if first == "system" {
                // Keep macOS bundled apps under /System/Applications classified as Applications
                if components.count >= 3 && components[1] == "applications" && applicationExtensions.contains(ext) {
                    return false
                }
                return true
            }

            if ["bin", "sbin", "etc", "dev", "cores"].contains(first) {
                return true
            }

            if first == "usr" {
                // Preserve Homebrew installs under /usr/local/Cellar or /usr/local/Homebrew
                if lowerPath.hasPrefix("/usr/local/cellar")
                    || lowerPath.hasPrefix("/usr/local/homebrew")
                    || lowerPath.hasPrefix("/usr/local/opt")
                {
                    return false
                }
                return true
            }

            if first == "private" {
                if lowerPath == "/private"
                    || lowerPath.hasPrefix("/private/etc")
                    || lowerPath.hasPrefix("/private/var")
                {
                    return true
                }
            }

            if first == "var" {
                // macOS `standardizingPath` collapses `/private/var/*` -> `/var/*`.
                if lowerPath == "/var"
                    || lowerPath.hasPrefix("/var/db")
                    || lowerPath.hasPrefix("/var/vm")
                    || lowerPath.hasPrefix("/var/root")
                    || lowerPath.hasPrefix("/var/run")
                    || lowerPath.hasPrefix("/var/protected")
                    || lowerPath.hasPrefix("/var/log")
                    || lowerPath.hasPrefix("/var/spool")
                    || lowerPath.hasPrefix("/var/audit")
                {
                    return true
                }
            }

            if first == "library" {
                if lowerPath == "/library"
                    || lowerPath.hasPrefix("/library/apple")
                    || lowerPath.hasPrefix("/library/extensions")
                    || lowerPath.hasPrefix("/library/systemextensions")
                    || lowerPath.hasPrefix("/library/launchdaemons")
                    || lowerPath.hasPrefix("/library/privilegedhelpertools")
                    || lowerPath.hasPrefix("/library/updates")
                {
                    return true
                }
            }
        }

        if lowerPath.isEmpty || lowerPath == "/" {
            if ["system", "system data", "macos", "系统", "系统数据"].contains(lowerName) {
                return true
            }
        }

        return false
    }

    private static func isBuildArtifact(
        lowerName: String,
        ext: String,
        isDir: Bool,
        components: [String]
    ) -> Bool {
        if buildExactNames.contains(lowerName) {
            return true
        }
        if isDir && (lowerName.hasPrefix("target-") || lowerName.hasPrefix("cmake-build-")) {
            return true
        }
        if isDir && lowerName == "out" && components.count >= 2 {
            return true
        }
        if components.contains(where: { comp in
            buildAncestorComponents.contains(comp)
                || comp.hasPrefix("target-")
                || comp.hasPrefix("cmake-build-")
        }) {
            return true
        }
        if buildExtensions.contains(ext) {
            return true
        }
        return false
    }

    private static func isToolchain(
        lowerPath: String,
        components: [String],
        lowerName: String,
        ext: String
    ) -> Bool {
        if toolchainNames.contains(lowerName) {
            return true
        }
        if toolchainExtensions.contains(ext) {
            return true
        }
        if lowerPath.hasPrefix("/opt/homebrew")
            || lowerPath.hasPrefix("/usr/local/cellar")
            || lowerPath.hasPrefix("/usr/local/homebrew")
            || lowerPath.contains("/library/developer")
        {
            return true
        }
        if components.contains(where: { toolchainNames.contains($0) }) {
            return true
        }
        return false
    }
}
