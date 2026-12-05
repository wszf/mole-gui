import Darwin
import Foundation

/// Strict path validator & risk classifier for selective cleanup.
/// Mirrors `UninstallPathAllowlist` with injectable `homeDirectory`, `rootPrefix`,
/// `userCacheVarFolderPrefix`, and `whitelistPatterns` so unit/integration tests can run
/// safely against isolated temporary fixture directories.
public struct CleanPathValidator: Sendable, Equatable {
    public let homeDirectory: String
    public let resolvedHomeDirectory: String
    public let rootPrefix: String
    public let resolvedRootPrefix: String
    public let userCacheVarFolderPrefix: String?
    public let whitelistPatterns: [String]

    public static let allowedLibrarySubdirectories: [String] = [
        "Library/Caches",
        "Library/Logs",
        "Library/Containers",
        "Library/Group Containers",
        "Library/Developer",
        "Library/Application Support",
        "Library/Saved Application State",
        "Library/HTTPStorages",
        "Library/WebKit",
        "Library/Preferences",
    ]

    public static let allowedDotDirectories: [String] = [
        ".npm",
        ".gradle",
        ".cargo",
        ".android",
        ".oh-my-zsh",
        ".cache",
        ".zsh_sessions",
        ".bash_sessions",
    ]

    public static let allowedProjectArtifactNames: Set<String> = [
        "__pycache__",
        ".dart_tool",
        "build",
        "node_modules",
        ".gradle",
        "DerivedData",
    ]

    public static let deniedSystemPrefixes: [String] = [
        "/Volumes",
        "/System",
        "/usr",
        "/bin",
        "/sbin",
        "/etc",
        "/private/etc",
        "/dev",
        "/cores",
        "/opt",
        "/Library",
        "/Applications",
    ]

    public init(
        homeDirectory: String = NSHomeDirectory(),
        rootPrefix: String = "",
        userCacheVarFolderPrefix: String? = CleanPathValidator.detectDarwinUserCacheDir(),
        whitelistPatterns: [String] = []
    ) {
        let normHome = Self.standardizeAbsolute(homeDirectory) ?? homeDirectory
        self.homeDirectory = normHome
        self.resolvedHomeDirectory = Self.canonicalizeExistingPath(normHome)

        let trimmedPrefix = rootPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrefix.isEmpty || trimmedPrefix == "/" {
            self.rootPrefix = ""
            self.resolvedRootPrefix = ""
        } else {
            let normPrefix = Self.standardizeAbsolute(trimmedPrefix) ?? trimmedPrefix
            self.rootPrefix = normPrefix
            self.resolvedRootPrefix = Self.canonicalizeExistingPath(normPrefix)
        }

        if let varPrefix = userCacheVarFolderPrefix,
           let normVar = Self.standardizeAbsolute(varPrefix) {
            self.userCacheVarFolderPrefix = Self.canonicalizeExistingPath(normVar)
        } else {
            self.userCacheVarFolderPrefix = nil
        }

        self.whitelistPatterns = whitelistPatterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Reads macOS per-user `/var/folders/*/*/C` cache directory via `confstr(_CS_DARWIN_USER_CACHE_DIR)`.
    public static func detectDarwinUserCacheDir() -> String? {
        let len = confstr(_CS_DARWIN_USER_CACHE_DIR, nil, 0)
        guard len > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: len)
        let written = confstr(_CS_DARWIN_USER_CACHE_DIR, &buf, len)
        guard written > 0 else { return nil }
        let raw = String(decoding: buf.prefix(while: { $0 != 0 }).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        return standardizeAbsolute(raw)
    }

    /// Loads whitelist patterns from `~/.config/mole/whitelist` (read-only).
    public static func loadWhitelistPatterns(from url: URL) -> [String] {
        guard let content = try? String(contentsOf: url, encoding: .utf8) else {
            return []
        }
        return content
            .replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    // MARK: - Path Validation

    /// Validates a path against structural rules, parent symlink resolution, hard denials,
    /// allowed root rules, and Mole whitelist patterns. Returns `nil` if valid, or a Chinese reason if blocked.
    public func validationFailureReason(for rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "路径为空，已拒绝"
        }
        guard trimmed.hasPrefix("/") else {
            return "非绝对路径，已拒绝"
        }
        guard trimmed != "/" else {
            return "禁止操作根目录 /"
        }

        // Reject explicit traversal components (`.` or `..`) before standardization.
        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        if rawComponents.contains("..") || rawComponents.contains(".") {
            return "路径包含非法目录跳转（. 或 ..），已拒绝"
        }

        guard let standardized = Self.standardizeAbsolute(trimmed), standardized != "/" else {
            return "无效路径，已拒绝"
        }

        // Check standardized path directly against hard denials before resolving parent symlinks.
        if let denied = hardDenialReason(for: standardized, home: homeDirectory, prefix: rootPrefix) {
            return denied
        }

        // Resolve symlinks of the PARENT directory ONLY (never follow final component if final component is a symlink).
        let parentDir = (standardized as NSString).deletingLastPathComponent
        let lastComponent = (standardized as NSString).lastPathComponent
        guard !lastComponent.isEmpty, lastComponent != "/", lastComponent != ".", lastComponent != ".." else {
            return "无效路径末尾组件，已拒绝"
        }

        // Ensure no existing parent component is a symlink escaping outside allowed boundaries.
        let resolvedParent = Self.resolveParentDirectorySymlinks(parentDir)
        let effectivePath = Self.standardizeAbsolute((resolvedParent as NSString).appendingPathComponent(lastComponent)) ?? standardized

        if let denied = hardDenialReason(for: effectivePath, home: resolvedHomeDirectory, prefix: resolvedRootPrefix) {
            return denied
        }

        // Check Mole whitelist patterns (read-only).
        if matchesWhitelist(path: standardized) || matchesWhitelist(path: effectivePath) {
            return "在 Mole 白名单中"
        }

        // Must match allowed roots on BOTH the logical standardized path and the parent-resolved path.
        if !isAllowedDescendant(standardized, home: homeDirectory) {
            return "路径不在允许的安全清理目录白名单内"
        }
        if !isAllowedDescendant(effectivePath, home: resolvedHomeDirectory) {
            return "父目录符号链接指向受限区域，已拒绝"
        }

        return nil
    }

    /// Execution-time validation: must pass `validationFailureReason` AND appear in the dry-run snapshot
    /// (either exact match or strictly inside a directory present in the snapshot).
    public func validateForExecution(path rawPath: String, snapshotPaths: Set<String>) -> String? {
        if let reason = validationFailureReason(for: rawPath) {
            return reason
        }
        guard let normalized = Self.standardizeAbsolute(rawPath) else {
            return "无效路径，已拒绝"
        }
        guard isPathCoveredBySnapshot(normalized, snapshotPaths: snapshotPaths) else {
            return "路径不在本次预览快照中，已拒绝"
        }
        return nil
    }

    public func isPathCoveredBySnapshot(_ normalizedPath: String, snapshotPaths: Set<String>) -> Bool {
        if snapshotPaths.contains(normalizedPath) {
            return true
        }
        // Check if an ancestor directory is in the snapshot (never allow `/` or home itself as wildcard).
        var current = (normalizedPath as NSString).deletingLastPathComponent
        while current.count > 1 && current != homeDirectory && current != resolvedHomeDirectory {
            if snapshotPaths.contains(current) {
                return true
            }
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }
        return false
    }

    // MARK: - Risk Classification

    public func classifyRisk(for rawPath: String, sizeBytes: Int64?) -> (CleanItemRisk, String) {
        if let failure = validationFailureReason(for: rawPath) {
            return (.blocked, failure)
        }
        guard let normalized = Self.standardizeAbsolute(rawPath) else {
            return (.blocked, "无效路径")
        }

        // Check /var/folders/*/*/C/** user cache dir
        if isUnderUserCacheVarFolder(normalized) || isUnderUserCacheVarFolder(Self.resolveParentAndKeepLeaf(normalized)) {
            if sizeBytes == nil {
                return (.caution, "文件大小未知，建议确认后再清理")
            }
            return (.safe, "系统编译或应用临时缓存，可自动重建")
        }

        guard let rel = relativeToHome(normalized, home: homeDirectory) else {
            return (.blocked, "路径不在当前用户主目录下")
        }

        let components = rel.split(separator: "/").map(String.init)
        guard !components.isEmpty else {
            return (.blocked, "禁止操作用户主目录")
        }

        // Caution: ~/Library/Application Support/**
        if rel.hasPrefix("Library/Application Support/") {
            return (.caution, "位于 Application Support 目录，建议确认后再清理")
        }

        // Caution: ~/Library/Preferences/**
        if rel.hasPrefix("Library/Preferences/") {
            return (.caution, "位于偏好设置目录，建议确认后再清理")
        }

        // Safe: ~/Library/Caches/**, ~/Library/Logs/**, Saved Application State, HTTPStorages, WebKit, Developer
        if rel.hasPrefix("Library/Caches/")
            || rel.hasPrefix("Library/Logs/")
            || rel.hasPrefix("Library/Saved Application State/")
            || rel.hasPrefix("Library/HTTPStorages/")
            || rel.hasPrefix("Library/WebKit/")
            || rel.hasPrefix("Library/Developer/")
        {
            if sizeBytes == nil {
                return (.caution, "文件大小未知，建议确认后再清理")
            }
            return (.safe, "系统与应用缓存或日志，清理后可自动重建")
        }

        // Containers: Data/tmp, Data/Library/Caches, Data/Library/Logs, or .../Log/... are safe; other paths are caution
        if rel.hasPrefix("Library/Containers/") {
            let lower = rel.lowercased()
            if lower.contains("/data/tmp/")
                || lower.contains("/data/library/caches/")
                || lower.contains("/data/library/logs/")
                || lower.contains("/log/")
                || lower.contains("/logs/")
                || lower.contains("/cache/")
                || lower.contains("/caches/")
            {
                if sizeBytes == nil {
                    return (.caution, "文件大小未知，建议确认后再清理")
                }
                return (.safe, "沙盒应用临时文件或缓存，可自动重建")
            }
            return (.caution, "沙盒容器内应用数据，建议确认后再清理")
        }

        // Group Containers
        if rel.hasPrefix("Library/Group Containers/") {
            let lower = rel.lowercased()
            if lower.contains("/cache") || lower.contains("/log") || lower.contains("/tmp/") {
                if sizeBytes == nil {
                    return (.caution, "文件大小未知，建议确认后再清理")
                }
                return (.safe, "应用组容器缓存或日志，可自动重建")
            }
            return (.caution, "应用组容器数据，建议确认后再清理")
        }

        // Standard developer dot-cache directories
        if Self.allowedDotDirectories.contains(components[0]) {
            if sizeBytes == nil {
                return (.caution, "文件大小未知，建议确认后再清理")
            }
            return (.safe, "开发工具缓存目录，可自动重新下载或生成")
        }

        // Shell cache dotfiles (~/.zcompdump*, ~/.lesshst)
        if components.count == 1 && Self.isAllowedShellCacheDotfile(components[0]) {
            return (.caution, "Shell 补全或历史记录缓存文件，删除后会自动重建")
        }

        // Project artifacts outside Library (__pycache__, .dart_tool, build, node_modules, .gradle, DerivedData)
        if let last = components.last, Self.allowedProjectArtifactNames.contains(last) {
            return (.caution, "位于个人目录的项目构建/依赖产物，清理后下次构建会重新生成")
        }

        return (.caution, "位于用户个人目录，建议确认后再清理")
    }

    // MARK: - Whitelist Matching

    public func matchesWhitelist(path: String) -> Bool {
        guard !whitelistPatterns.isEmpty else { return false }
        let candidates = [path, Self.canonicalizeExistingPath(path)]
        for rawPattern in whitelistPatterns {
            let expandedPattern: String
            if rawPattern.hasPrefix("~/") {
                expandedPattern = homeDirectory + "/" + String(rawPattern.dropFirst(2))
            } else if rawPattern == "~" {
                expandedPattern = homeDirectory
            } else {
                expandedPattern = rawPattern
            }

            let trimmedPattern = expandedPattern.hasSuffix("/") && expandedPattern.count > 1
                ? String(expandedPattern.dropLast())
                : expandedPattern

            for candidate in candidates {
                if fnmatch(trimmedPattern, candidate, 0) == 0 {
                    return true
                }
                // Prefix match for directory patterns without trailing wildcard
                if !trimmedPattern.contains("*"), !trimmedPattern.contains("?"), !trimmedPattern.contains("[") {
                    if candidate == trimmedPattern || candidate.hasPrefix(trimmedPattern + "/") {
                        return true
                    }
                }
            }
        }
        return false
    }

    // MARK: - Internal Helpers

    private func hardDenialReason(for candidate: String, home: String, prefix: String) -> String? {
        let virtualPath = stripRootPrefix(candidate, prefix: prefix)

        if PathSafety.isExternalVolume(virtualPath) || PathSafety.isExternalVolume(candidate) {
            return "外接磁盘 /Volumes 严格只读，禁止清理"
        }

        for denied in Self.deniedSystemPrefixes {
            if virtualPath == denied || virtualPath.hasPrefix(denied + "/") {
                return "受保护的系统目录（\(denied)），禁止清理"
            }
        }

        // Reject rootPrefix or home itself
        if candidate == "/" || (!prefix.isEmpty && candidate == prefix) || candidate == home {
            return "禁止清理根目录或用户主目录本身"
        }

        // Reject other users' home directories (`/Users/<other>`)
        let usersDir = prefix.isEmpty ? "/Users" : Self.standardizeAbsolute(prefix + "/Users") ?? (prefix + "/Users")
        if candidate == usersDir || candidate.hasPrefix(usersDir + "/") {
            let insideCurrentHome = candidate == home || candidate.hasPrefix(home + "/")
            if !insideCurrentHome {
                return "其他用户的主目录受保护，禁止清理"
            }
        }

        // Reject `~/.config/mole` (Mole config / whitelist / preview file)
        let moleConfigDir = (home as NSString).appendingPathComponent(".config/mole")
        if candidate == moleConfigDir || candidate.hasPrefix(moleConfigDir + "/") {
            return "Mole 配置目录（~/.config/mole）受保护，禁止清理"
        }

        return nil
    }

    private func isAllowedDescendant(_ candidate: String, home: String) -> Bool {
        // 1. Current user's /var/folders/*/*/C/** cache directory (strict descendant)
        if isUnderUserCacheVarFolder(candidate) {
            return true
        }

        guard let rel = relativeToHome(candidate, home: home) else {
            return false
        }
        let components = rel.split(separator: "/").map(String.init)
        guard !components.isEmpty else { return false }

        // 2. Shell cache dotfiles directly in ~ (e.g. ~/.zcompdump*, ~/.lesshst)
        if components.count == 1 {
            return Self.isAllowedShellCacheDotfile(components[0])
        }

        // Never allow first-level home directories themselves (covered by components.count == 1 above,
        // and also explicitly never allow ~/Library/<root> itself below).

        // 3. ~/Library/<AllowedRoot>/** (strict descendant)
        if components[0] == "Library" {
            for allowed in Self.allowedLibrarySubdirectories {
                if rel.hasPrefix(allowed + "/") {
                    // Extra guard: never delete an entire Container or Group Container root (`~/Library/Containers/<bundle>`)
                    if allowed == "Library/Containers" || allowed == "Library/Group Containers" {
                        return components.count >= 4
                    }
                    return true
                }
            }
            return false
        }

        // 4. Allowed developer dot-cache directories (strict descendant, e.g. ~/.npm/..., ~/.gradle/...)
        if Self.allowedDotDirectories.contains(components[0]) {
            return components.count >= 2
        }

        // 5. Project artifacts anywhere under home (depth >= 2, never first-level folder itself,
        //    and never inside ~/.config/mole which was already hard-denied)
        if components.count >= 2, let last = components.last, Self.allowedProjectArtifactNames.contains(last) {
            return true
        }

        return false
    }

    private func isUnderUserCacheVarFolder(_ candidate: String) -> Bool {
        guard let varPrefix = userCacheVarFolderPrefix, !varPrefix.isEmpty else {
            return false
        }
        let normCand = Self.canonicalizeVarPrefix(candidate)
        let normVar = Self.canonicalizeVarPrefix(varPrefix)
        return normCand.hasPrefix(normVar + "/")
    }

    private func stripRootPrefix(_ path: String, prefix: String) -> String {
        guard !prefix.isEmpty else { return path }
        if path == prefix { return "/" }
        if path.hasPrefix(prefix + "/") {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    private func relativeToHome(_ path: String, home: String) -> String? {
        guard path.hasPrefix(home + "/") else { return nil }
        return String(path.dropFirst(home.count + 1))
    }

    public static func isAllowedShellCacheDotfile(_ fileName: String) -> Bool {
        fileName == ".lesshst" || fileName.hasPrefix(".zcompdump")
    }

    public static func standardizeAbsolute(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        var standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    public static func canonicalizeExistingPath(_ path: String) -> String {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return standardizeAbsolute(resolved) ?? path
    }

    /// Resolves symlinks on the parent directory (walking up to the deepest existing ancestor if needed)
    /// without resolving the leaf component itself.
    public static func resolveParentDirectorySymlinks(_ parentDir: String) -> String {
        let fm = FileManager.default
        var current = parentDir
        var trailingComponents: [String] = []

        while current.count > 1 {
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: current, isDirectory: &isDir) {
                break
            }
            // Also check lstat in case current is a broken symlink
            var st = stat()
            if lstat(current, &st) == 0 {
                break
            }
            trailingComponents.append((current as NSString).lastPathComponent)
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }

        var resolved = URL(fileURLWithPath: current).resolvingSymlinksInPath().path
        for comp in trailingComponents.reversed() {
            resolved = (resolved as NSString).appendingPathComponent(comp)
        }
        return standardizeAbsolute(resolved) ?? parentDir
    }

    public static func resolveParentAndKeepLeaf(_ standardizedPath: String) -> String {
        let parent = (standardizedPath as NSString).deletingLastPathComponent
        let leaf = (standardizedPath as NSString).lastPathComponent
        let resolvedParent = resolveParentDirectorySymlinks(parent)
        return standardizeAbsolute((resolvedParent as NSString).appendingPathComponent(leaf)) ?? standardizedPath
    }

    private static func canonicalizeVarPrefix(_ path: String) -> String {
        if path.hasPrefix("/var/") {
            return "/private" + path
        }
        return path
    }
}
