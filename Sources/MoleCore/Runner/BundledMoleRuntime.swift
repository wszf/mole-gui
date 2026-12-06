import Darwin
import Foundation

/// Metadata parsed from `VERSION` and `SOURCE.txt` inside the bundled Mole runtime directory.
public struct BundledMoleMetadata: Sendable, Equatable {
    public let version: String?
    public let sourceTagURL: URL?
    public let sourceTagLabel: String?
    public let licenseFileURL: URL?
    public let sourceFileURL: URL?

    public init(
        version: String?,
        sourceTagURL: URL?,
        sourceTagLabel: String?,
        licenseFileURL: URL?,
        sourceFileURL: URL?
    ) {
        self.version = version
        self.sourceTagURL = sourceTagURL
        self.sourceTagLabel = sourceTagLabel
        self.licenseFileURL = licenseFileURL
        self.sourceFileURL = sourceFileURL
    }

    public static func load(from directory: URL, fileManager: FileManager = .default) -> BundledMoleMetadata {
        let versionURL = directory.appendingPathComponent("VERSION")
        let sourceURL = directory.appendingPathComponent("SOURCE.txt")
        let versionText = try? String(contentsOf: versionURL, encoding: .utf8)
        let sourceText = try? String(contentsOf: sourceURL, encoding: .utf8)
        return parse(
            versionContents: versionText,
            sourceContents: sourceText,
            directory: directory,
            fileManager: fileManager
        )
    }

    public static func parse(
        versionContents: String?,
        sourceContents: String?,
        directory: URL? = nil,
        fileManager: FileManager = .default
    ) -> BundledMoleMetadata {
        let cleanedVersion: String? = versionContents?
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { !$0.isEmpty })

        var parsedSourceTagURL: URL?
        if let sourceContents {
            for rawLine in sourceContents.components(separatedBy: .newlines) {
                let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.lowercased().hasPrefix("source:") {
                    let remainder = line.dropFirst("source:".count)
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    let token = remainder.split(whereSeparator: { $0.isWhitespace }).first.map(String.init) ?? ""
                    if let url = URL(string: token),
                       let scheme = url.scheme?.lowercased(),
                       scheme == "https" || scheme == "http" {
                        parsedSourceTagURL = url
                        break
                    }
                }
            }
        }

        if parsedSourceTagURL == nil, let cleanedVersion {
            let tag = cleanedVersion.hasPrefix("V") || cleanedVersion.hasPrefix("v")
                ? cleanedVersion
                : "V\(cleanedVersion)"
            parsedSourceTagURL = URL(string: "https://github.com/tw93/Mole/tree/\(tag)")
        }

        let tagLabel: String? = {
            if let url = parsedSourceTagURL, url.path.contains("/tree/") {
                let candidate = url.lastPathComponent
                if !candidate.isEmpty, candidate != "tree" {
                    return candidate
                }
            }
            if let cleanedVersion {
                return cleanedVersion.hasPrefix("V") || cleanedVersion.hasPrefix("v")
                    ? cleanedVersion
                    : "V\(cleanedVersion)"
            }
            return nil
        }()

        var licenseFileURL: URL?
        var sourceFileURL: URL?
        if let directory {
            let lic = directory.appendingPathComponent("LICENSE")
            if isRegularOrSymlinkFile(atPath: lic.path, fileManager: fileManager) {
                licenseFileURL = lic
            }
            let src = directory.appendingPathComponent("SOURCE.txt")
            if isRegularOrSymlinkFile(atPath: src.path, fileManager: fileManager) {
                sourceFileURL = src
            }
        }

        return BundledMoleMetadata(
            version: cleanedVersion,
            sourceTagURL: parsedSourceTagURL,
            sourceTagLabel: tagLabel,
            licenseFileURL: licenseFileURL,
            sourceFileURL: sourceFileURL
        )
    }

    private static func isRegularOrSymlinkFile(atPath path: String, fileManager: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fileManager.fileExists(atPath: path, isDirectory: &isDir) && !isDir.boolValue
    }
}

/// Outcome of preparing the bundled Mole runtime for execution.
public struct BundledMolePreparationResult: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case available(directory: URL, usedFallbackCopy: Bool)
        case unavailable(reason: String)
    }

    public let status: Status
    public let metadata: BundledMoleMetadata?

    public init(status: Status, metadata: BundledMoleMetadata?) {
        self.status = status
        self.metadata = metadata
    }

    public var directory: URL? {
        if case .available(let dir, _) = status {
            return dir
        }
        return nil
    }

    public var isAvailable: Bool {
        directory != nil
    }

    public var usedFallbackCopy: Bool {
        if case .available(_, let fallback) = status {
            return fallback
        }
        return false
    }

    public var unavailableReason: String? {
        if case .unavailable(let reason) = status {
            return reason
        }
        return nil
    }
}

/// Prepares the bundled Mole runtime (`MoleGUI.app/Contents/Resources/mole`) so that its shell scripts
/// and Mach-O helpers (`bin/analyze-go`, `bin/status-go`) can run without Gatekeeper quarantine blocks,
/// falling back to a clean copy under `~/Library/Application Support/MoleGUI/mole-runtime/<VERSION>-<BUILD>/`
/// if the app bundle is read-only or AppTranslocated.
public final class BundledMoleRuntime: @unchecked Sendable {
    public static let shared = BundledMoleRuntime()

    public static let quarantineAttribute = "com.apple.quarantine"
    public static let readyMarkerFilename = ".ready"

    public static let requiredRelativePaths: [String] = [
        "mo",
        "mole",
        "lib/core/common.sh",
        "bin/analyze-go",
        "bin/status-go",
    ]

    public static let requiredExecutableRelativePaths: [String] = [
        "mo",
        "mole",
        "bin/analyze-go",
        "bin/status-go",
    ]

    private let lock = NSLock()
    private let sourceDirectory: URL?
    private let supportBaseDirectory: URL?
    private let bundleVersion: String?
    private let removeQuarantine: (@Sendable (String) -> Bool)?

    private var cachedResult: BundledMolePreparationResult?
    private var inFlightTask: Task<BundledMolePreparationResult, Never>?

    public init(
        sourceDirectory: URL? = BundledMoleRuntime.defaultSourceDirectory(),
        supportBaseDirectory: URL? = nil,
        bundleVersion: String? = nil,
        removeQuarantine: (@Sendable (String) -> Bool)? = nil
    ) {
        self.sourceDirectory = sourceDirectory
        self.supportBaseDirectory = supportBaseDirectory
        self.bundleVersion = bundleVersion
        self.removeQuarantine = removeQuarantine
    }

    public static func defaultSourceDirectory(bundle: Bundle = .main) -> URL? {
        bundle.resourceURL?.appendingPathComponent("mole", isDirectory: true)
    }

    public static func defaultSupportBaseDirectory(fileManager: FileManager = .default) -> URL {
        if let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            return appSupport.appendingPathComponent("MoleGUI", isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/MoleGUI", isDirectory: true)
    }

    public static func defaultBundleVersion(bundle: Bundle = .main) -> String {
        if let raw = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return "1"
    }

    public var cachedPreparation: BundledMolePreparationResult? {
        lock.withLock { cachedResult }
    }

    public var cachedDirectory: URL? {
        lock.withLock { cachedResult?.directory }
    }

    /// Thread-safe, idempotent, off-main-actor preparation with result caching.
    public func prepare(forceRefresh: Bool = false) async -> BundledMolePreparationResult {
        enum Action {
            case cached(BundledMolePreparationResult)
            case awaitExisting(Task<BundledMolePreparationResult, Never>)
            case runNew(Task<BundledMolePreparationResult, Never>)
        }

        let sourceDir = self.sourceDirectory
        let supportDir = self.supportBaseDirectory
        let buildVer = self.bundleVersion
        let remover = self.removeQuarantine

        let action: Action = lock.withLock {
            if !forceRefresh, let cached = cachedResult {
                return .cached(cached)
            }
            if !forceRefresh, let existing = inFlightTask {
                return .awaitExisting(existing)
            }
            let task = Task.detached(priority: .userInitiated) {
                Self.prepareSync(
                    sourceDirectory: sourceDir,
                    supportBaseDirectory: supportDir,
                    bundleVersion: buildVer,
                    fileManager: FileManager.default,
                    removeQuarantine: remover
                )
            }
            inFlightTask = task
            return .runNew(task)
        }

        switch action {
        case .cached(let result):
            return result
        case .awaitExisting(let task):
            return await task.value
        case .runNew(let task):
            let result = await task.value
            lock.withLock {
                cachedResult = result
                inFlightTask = nil
            }
            return result
        }
    }

    /// One-shot async helper that runs preparation off the main actor.
    public static func prepare(
        sourceDirectory: URL? = defaultSourceDirectory(),
        supportBaseDirectory: URL? = nil,
        bundleVersion: String? = nil,
        removeQuarantine: (@Sendable (String) -> Bool)? = nil
    ) async -> BundledMolePreparationResult {
        await Task.detached(priority: .userInitiated) {
            Self.prepareSync(
                sourceDirectory: sourceDirectory,
                supportBaseDirectory: supportBaseDirectory,
                bundleVersion: bundleVersion,
                fileManager: FileManager.default,
                removeQuarantine: removeQuarantine
            )
        }.value
    }

    // MARK: - Layout & Quarantine Checks

    public static func hasRequiredFiles(at directory: URL, fileManager: FileManager = .default) -> Bool {
        missingRequiredFiles(at: directory, fileManager: fileManager).isEmpty
    }

    public static func missingRequiredFiles(at directory: URL, fileManager: FileManager = .default) -> [String] {
        var missing: [String] = []
        for rel in requiredRelativePaths {
            let url = directory.appendingPathComponent(rel)
            var isDir: ObjCBool = false
            if !fileManager.fileExists(atPath: url.path, isDirectory: &isDir) || isDir.boolValue {
                missing.append(rel)
            }
        }
        return missing
    }

    public static func hasExecutableLayout(at directory: URL, fileManager: FileManager = .default) -> Bool {
        guard hasRequiredFiles(at: directory, fileManager: fileManager) else { return false }
        for rel in requiredExecutableRelativePaths {
            let path = directory.appendingPathComponent(rel).path
            var isDir: ObjCBool = false
            guard fileManager.fileExists(atPath: path, isDirectory: &isDir),
                  !isDir.boolValue,
                  fileManager.isExecutableFile(atPath: path)
            else {
                return false
            }
        }
        return true
    }

    public static func hasQuarantineAttribute(atPath path: String) -> Bool {
        Darwin.getxattr(path, quarantineAttribute, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    @Sendable
    public static func defaultRemoveQuarantineAttribute(atPath path: String) -> Bool {
        guard hasQuarantineAttribute(atPath: path) else { return true }
        return Darwin.removexattr(path, quarantineAttribute, XATTR_NOFOLLOW) == 0
    }

    public static func anyQuarantinedFile(in directory: URL, fileManager: FileManager = .default) -> Bool {
        for path in enumeratePaths(in: directory, fileManager: fileManager) {
            if hasQuarantineAttribute(atPath: path) {
                return true
            }
        }
        return false
    }

    // MARK: - Core Synchronous Preparation Engine

    public static func prepareSync(
        sourceDirectory: URL?,
        supportBaseDirectory: URL? = nil,
        bundleVersion: String? = nil,
        fileManager: FileManager = .default,
        removeQuarantine: (@Sendable (String) -> Bool)? = nil
    ) -> BundledMolePreparationResult {
        guard let sourceDirectory else {
            return BundledMolePreparationResult(
                status: .unavailable(reason: "未找到应用内置 Mole 资源目录"),
                metadata: nil
            )
        }

        let missing = missingRequiredFiles(at: sourceDirectory, fileManager: fileManager)
        guard missing.isEmpty else {
            let metadata = BundledMoleMetadata.load(from: sourceDirectory, fileManager: fileManager)
            return BundledMolePreparationResult(
                status: .unavailable(reason: "内置 Mole 运行时不完整，缺少：\(missing.joined(separator: "、"))"),
                metadata: metadata
            )
        }

        let sourceMetadata = BundledMoleMetadata.load(from: sourceDirectory, fileManager: fileManager)
        let remover: @Sendable (String) -> Bool = removeQuarantine ?? Self.defaultRemoveQuarantineAttribute

        // Fast path: no quarantine attribute anywhere inside the bundled runtime.
        if !anyQuarantinedFile(in: sourceDirectory, fileManager: fileManager) {
            return BundledMolePreparationResult(
                status: .available(directory: sourceDirectory, usedFallbackCopy: false),
                metadata: sourceMetadata
            )
        }

        // Try removing `com.apple.quarantine` in place first.
        _ = stripQuarantineRecursively(in: sourceDirectory, fileManager: fileManager, removeQuarantine: remover)
        if !anyQuarantinedFile(in: sourceDirectory, fileManager: fileManager) {
            return BundledMolePreparationResult(
                status: .available(directory: sourceDirectory, usedFallbackCopy: false),
                metadata: sourceMetadata
            )
        }

        // In-place removal failed (read-only app bundle / AppTranslocation).
        // Copy only to ~/Library/Application Support/MoleGUI/mole-runtime/<VERSION>-<CFBundleVersion>/
        let baseDir = supportBaseDirectory ?? defaultSupportBaseDirectory(fileManager: fileManager)
        let runtimeRoot = baseDir.appendingPathComponent("mole-runtime", isDirectory: true)
        let versionPart = sanitizeDirectoryToken(sourceMetadata.version ?? "unknown")
        let buildPart = sanitizeDirectoryToken(bundleVersion ?? defaultBundleVersion())
        let destDir = runtimeRoot.appendingPathComponent("\(versionPart)-\(buildPart)", isDirectory: true)

        guard isStrictlyContained(destDir, within: runtimeRoot) else {
            return BundledMolePreparationResult(
                status: .unavailable(reason: "内置 Mole 副本目标路径安全校验失败"),
                metadata: sourceMetadata
            )
        }

        let readyMarker = destDir.appendingPathComponent(readyMarkerFilename)

        // Reuse existing validated copy if `.ready` is present, layout is intact, and no quarantine remains.
        if fileManager.fileExists(atPath: readyMarker.path),
           hasExecutableLayout(at: destDir, fileManager: fileManager),
           !anyQuarantinedFile(in: destDir, fileManager: fileManager) {
            let copyMetadata = BundledMoleMetadata.load(from: destDir, fileManager: fileManager)
            return BundledMolePreparationResult(
                status: .available(directory: destDir, usedFallbackCopy: true),
                metadata: copyMetadata
            )
        }

        do {
            try fileManager.createDirectory(at: runtimeRoot, withIntermediateDirectories: true)

            // Only ever remove `destDir` itself (strictly inside `runtimeRoot`) when `.ready` is missing or invalid.
            if fileManager.fileExists(atPath: destDir.path) {
                guard isStrictlyContained(destDir, within: runtimeRoot) else {
                    return BundledMolePreparationResult(
                        status: .unavailable(reason: "内置 Mole 副本清理路径安全校验失败"),
                        metadata: sourceMetadata
                    )
                }
                try fileManager.removeItem(at: destDir)
            }

            try fileManager.copyItem(at: sourceDirectory, to: destDir)
            ensureWritableForCleanup(in: destDir, fileManager: fileManager)
            _ = stripQuarantineRecursively(in: destDir, fileManager: fileManager, removeQuarantine: remover)

            guard !anyQuarantinedFile(in: destDir, fileManager: fileManager) else {
                return BundledMolePreparationResult(
                    status: .unavailable(reason: "无法移除内置 Mole 副本的隔离属性（com.apple.quarantine）"),
                    metadata: sourceMetadata
                )
            }

            ensureExecutablePermissions(in: destDir, fileManager: fileManager)

            guard hasExecutableLayout(at: destDir, fileManager: fileManager) else {
                return BundledMolePreparationResult(
                    status: .unavailable(reason: "内置 Mole 副本缺少必需文件或可执行权限"),
                    metadata: sourceMetadata
                )
            }

            let markerContent = "version=\(versionPart)\nbuild=\(buildPart)\n"
            try markerContent.write(to: readyMarker, atomically: true, encoding: .utf8)

            let copyMetadata = BundledMoleMetadata.load(from: destDir, fileManager: fileManager)
            return BundledMolePreparationResult(
                status: .available(directory: destDir, usedFallbackCopy: true),
                metadata: copyMetadata
            )
        } catch {
            return BundledMolePreparationResult(
                status: .unavailable(reason: "准备内置 Mole 运行时副本失败：\(error.localizedDescription)"),
                metadata: sourceMetadata
            )
        }
    }

    // MARK: - Helpers

    private static func enumeratePaths(in directory: URL, fileManager: FileManager) -> [String] {
        var paths: [String] = [directory.path]
        if let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: nil,
            options: []
        ) {
            while let item = enumerator.nextObject() as? URL {
                paths.append(item.path)
            }
        }
        return paths
    }

    @discardableResult
    private static func stripQuarantineRecursively(
        in directory: URL,
        fileManager: FileManager,
        removeQuarantine: (String) -> Bool
    ) -> Bool {
        var allSucceeded = true
        for path in enumeratePaths(in: directory, fileManager: fileManager) {
            if hasQuarantineAttribute(atPath: path) {
                if !removeQuarantine(path) {
                    allSucceeded = false
                }
            }
        }
        return allSucceeded
    }

    private static func ensureWritableForCleanup(in directory: URL, fileManager: FileManager) {
        for path in enumeratePaths(in: directory, fileManager: fileManager) {
            var st = stat()
            if lstat(path, &st) == 0 {
                let mode = st.st_mode & 0o7777
                if (st.st_mode & S_IFMT) == S_IFDIR {
                    if (mode & 0o700) != 0o700 {
                        _ = Darwin.chmod(path, mode | 0o700)
                    }
                } else if (st.st_mode & S_IFMT) == S_IFREG {
                    if (mode & 0o200) == 0 {
                        _ = Darwin.chmod(path, mode | 0o200)
                    }
                }
            }
        }
    }

    private static func ensureExecutablePermissions(in directory: URL, fileManager: FileManager) {
        for name in ["mo", "mole"] {
            let path = directory.appendingPathComponent(name).path
            if fileManager.fileExists(atPath: path) {
                _ = Darwin.chmod(path, 0o755)
            }
        }
        let binDir = directory.appendingPathComponent("bin", isDirectory: true)
        if let entries = try? fileManager.contentsOfDirectory(at: binDir, includingPropertiesForKeys: nil) {
            for entry in entries {
                var isDir: ObjCBool = false
                if fileManager.fileExists(atPath: entry.path, isDirectory: &isDir), !isDir.boolValue {
                    _ = Darwin.chmod(entry.path, 0o755)
                }
            }
        }
    }

    private static func sanitizeDirectoryToken(_ raw: String) -> String {
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let filtered = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(filtered).trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return str.isEmpty ? "unknown" : str
    }

    private static func isStrictlyContained(_ child: URL, within parent: URL) -> Bool {
        let parentPath = parent.standardizedFileURL.path
        let childPath = child.standardizedFileURL.path
        let prefix = parentPath.hasSuffix("/") ? parentPath : parentPath + "/"
        return childPath.hasPrefix(prefix) && childPath.count > prefix.count
    }
}
