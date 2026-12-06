import Darwin
import Foundation

/// Strict path safety validator for Disk Analysis mark-for-removal & Move to Trash operations (Stage p12).
/// Refuses:
/// - Volume root `/`, empty/relative paths, `.` / `..` traversal
/// - External volumes `/Volumes` and `/Volumes/*`
/// - System directories (`/System`, `/usr`, `/bin`, `/sbin`, `/etc`, `/private/etc`, `/dev`, `/cores`, `/opt`,
///   `/private/var/db`, `/var/db`, `/private/var/vm`, `/private/var/root`, `/private/var/run`, `/Library` system internals)
/// - `com.apple.*` protected items & protected bundles (`SystemAppProtection`, MoleGUI, official Mole)
/// - Home directory root itself (`~`), `/Users` root, other users' home directories (`/Users/<other>`)
/// - `~/Library` root, `~/.Trash` (and contents), `~/.config/mole` (and contents), top-level standard user folder roots
/// - Any ancestor of (or inside) the running app bundle / repo (`protectedSelfPaths`)
/// - Parent symlink escapes into any refused region, or leaf symlinks targeting hard-denied system paths
public struct AnalyzePathValidator: Sendable, Equatable {
    public let homeDirectory: String
    public let resolvedHomeDirectory: String
    public let rootPrefix: String
    public let resolvedRootPrefix: String
    public let protectedSelfPaths: [String]
    public let resolvedProtectedSelfPaths: [String]
    public let whitelistPatterns: [String]

    /// System directories unconditionally refused (the directory itself and all descendants).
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
        "/private/var/db",
        "/var/db",
        "/private/var/vm",
        "/var/vm",
        "/private/var/root",
        "/var/root",
        "/private/var/run",
        "/var/run",
        "/private/var/protected",
        "/Library",
        "/Applications/Utilities",
    ]

    /// Exact system roots that cannot themselves be trashed.
    public static let deniedExactSystemRoots: Set<String> = [
        "/",
        "/private",
        "/var",
        "/private/var",
        "/Users",
        "/Applications",
        "/tmp",
        "/private/tmp",
    ]

    /// Standard top-level user directories whose ROOT cannot be marked/trashed (their children may be marked).
    public static let protectedUserTopLevelRoots: Set<String> = [
        "Library",
        "Desktop",
        "Documents",
        "Downloads",
        "Pictures",
        "Movies",
        "Music",
        "Public",
        "Applications",
    ]

    public init(
        homeDirectory: String = NSHomeDirectory(),
        rootPrefix: String = "",
        protectedSelfPaths: [String]? = nil,
        whitelistPatterns: [String] = []
    ) {
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        self.homeDirectory = normHome
        self.resolvedHomeDirectory = CleanPathValidator.canonicalizeExistingPath(normHome)

        let trimmedPrefix = rootPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrefix.isEmpty || trimmedPrefix == "/" {
            self.rootPrefix = ""
            self.resolvedRootPrefix = ""
        } else {
            let normPrefix = CleanPathValidator.standardizeAbsolute(trimmedPrefix) ?? trimmedPrefix
            self.rootPrefix = normPrefix
            self.resolvedRootPrefix = CleanPathValidator.canonicalizeExistingPath(normPrefix)
        }

        let rawSelfPaths = protectedSelfPaths ?? Self.defaultProtectedSelfPaths(homeDirectory: normHome)
        let normalizedSelf = rawSelfPaths.compactMap { CleanPathValidator.standardizeAbsolute($0) }
            .filter { $0 != "/" }
        self.protectedSelfPaths = normalizedSelf
        self.resolvedProtectedSelfPaths = normalizedSelf.map { CleanPathValidator.canonicalizeExistingPath($0) }

        self.whitelistPatterns = whitelistPatterns
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") }
    }

    /// Computes paths belonging to the running app bundle / executable / repo working directory
    /// so neither MoleGUI nor any ancestor directory containing it can ever be marked or trashed.
    public static func defaultProtectedSelfPaths(homeDirectory: String = NSHomeDirectory()) -> [String] {
        var candidates: [String] = []
        let bundlePath = Bundle.main.bundlePath
        if bundlePath.hasPrefix("/"), bundlePath != "/" {
            candidates.append(bundlePath)
        }
        if let execPath = ProcessInfo.processInfo.arguments.first, execPath.hasPrefix("/"), execPath != "/" {
            candidates.append(execPath)
        }
        let cwd = FileManager.default.currentDirectoryPath
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        if cwd.hasPrefix("/"), cwd != "/", cwd != normHome {
            candidates.append(cwd)
        }
        var seen = Set<String>()
        var unique: [String] = []
        for c in candidates {
            if let std = CleanPathValidator.standardizeAbsolute(c), !seen.contains(std) {
                seen.insert(std)
                unique.append(std)
            }
        }
        return unique
    }

    /// Evaluates whether `rawPath` is allowed to be marked for removal / moved to Trash.
    /// Returns `nil` when safe to mark/trash, or a clear Chinese explanation when refused.
    public func validationFailureReason(for rawPath: String) -> String? {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return "路径为空，无法标记删除"
        }
        guard trimmed.hasPrefix("/") else {
            return "仅支持绝对路径，已拒绝"
        }
        guard trimmed != "/" else {
            return "卷根目录（/）受保护，禁止移至废纸篓"
        }

        // Reject explicit traversal segments before standardization.
        let rawComponents = trimmed.split(separator: "/", omittingEmptySubsequences: true)
        if rawComponents.contains("..") || rawComponents.contains(".") {
            return "路径包含非法目录跳转（. 或 ..），已拒绝"
        }

        guard let standardized = CleanPathValidator.standardizeAbsolute(trimmed), standardized != "/" else {
            return "无效路径，已拒绝"
        }

        // 1. Validate the logical standardized path directly.
        if let denied = evaluateSinglePath(
            standardized,
            home: homeDirectory,
            prefix: rootPrefix,
            selfPaths: protectedSelfPaths
        ) {
            return denied
        }

        // 2. Resolve symlinks along the PARENT directory (never allow parent symlink escape).
        let parentDir = (standardized as NSString).deletingLastPathComponent
        let lastComponent = (standardized as NSString).lastPathComponent
        guard !lastComponent.isEmpty, lastComponent != "/", lastComponent != ".", lastComponent != ".." else {
            return "无效路径末尾组件，已拒绝"
        }
        let resolvedParent = CleanPathValidator.resolveParentDirectorySymlinks(parentDir)
        let effectivePath = CleanPathValidator.standardizeAbsolute(
            (resolvedParent as NSString).appendingPathComponent(lastComponent)
        ) ?? standardized

        if let denied = evaluateSinglePath(
            effectivePath,
            home: resolvedHomeDirectory,
            prefix: resolvedRootPrefix,
            selfPaths: resolvedProtectedSelfPaths
        ) {
            return denied
        }

        // 3. If the leaf itself is an existing symlink whose target escapes into hard-denied zones, refuse it too.
        if let leafTarget = resolvedLeafSymlinkTargetIfSymlink(effectivePath) {
            if let hardDeny = evaluateHardSystemAndExternalDenials(
                leafTarget,
                home: resolvedHomeDirectory,
                prefix: resolvedRootPrefix,
                selfPaths: resolvedProtectedSelfPaths
            ) {
                return "符号链接目标位于受保护区域：\(hardDeny)"
            }
        }

        // 4. Optional read-only Mole whitelist check.
        if matchesWhitelist(path: standardized) || matchesWhitelist(path: effectivePath) {
            return "路径在 Mole 白名单中，受保护"
        }

        return nil
    }

    public func isPathAllowedForRemoval(_ rawPath: String) -> Bool {
        validationFailureReason(for: rawPath) == nil
    }

    // MARK: - Internal Evaluation

    private func evaluateSinglePath(
        _ candidate: String,
        home: String,
        prefix: String,
        selfPaths: [String]
    ) -> String? {
        if let hard = evaluateHardSystemAndExternalDenials(
            candidate,
            home: home,
            prefix: prefix,
            selfPaths: selfPaths
        ) {
            return hard
        }

        let virtualPath = stripRootPrefix(candidate, prefix: prefix)

        // Exact system roots
        if Self.deniedExactSystemRoots.contains(virtualPath) {
            return "系统目录（\(virtualPath)）受保护，禁止移至废纸篓"
        }

        // Reject other users' home directories (`/Users/<other>`)
        let usersDir = prefix.isEmpty ? "/Users" : (CleanPathValidator.standardizeAbsolute(prefix + "/Users") ?? (prefix + "/Users"))
        if candidate == usersDir || candidate.hasPrefix(usersDir + "/") {
            let insideCurrentHome = candidate == home || candidate.hasPrefix(home + "/")
            if !insideCurrentHome {
                return "其他用户的主目录受保护，禁止操作"
            }
        }

        // Reject home directory root itself
        if candidate == home {
            return "用户主目录根目录受保护，禁止移至废纸篓"
        }

        // User-domain specific protections
        if candidate.hasPrefix(home + "/") {
            let rel = String(candidate.dropFirst(home.count + 1))
            let comps = rel.split(separator: "/").map(String.init)
            if let first = comps.first {
                // Refuse ~/.Trash and everything inside ~/.Trash
                if first == ".Trash" {
                    return "废纸篓目录受保护，不能重复移至废纸篓"
                }
                // Refuse ~/.config/mole and everything inside it
                let moleConfig = (home as NSString).appendingPathComponent(".config/mole")
                if candidate == moleConfig || candidate.hasPrefix(moleConfig + "/") {
                    return "Mole 配置目录（~/.config/mole）受保护，禁止移至废纸篓"
                }
                // Refuse ~/Library root and other top-level standard user roots themselves (allow their children)
                if comps.count == 1 && Self.protectedUserTopLevelRoots.contains(first) {
                    if first == "Library" {
                        return "用户资源库（~/Library）根目录受保护，请进入目录后标记具体子项"
                    }
                    return "标准用户目录（~/\(first)）根目录受保护，请进入目录后标记具体子项"
                }
            }
        }

        // Refuse `com.apple.*` items and protected app bundles (Apple / MoleGUI / official Mole)
        let lastComponent = URL(fileURLWithPath: candidate).lastPathComponent
        let lowerBase = lastComponent.lowercased()
        if lowerBase.hasPrefix("com.apple.") {
            return "Apple 系统受保护项（\(lastComponent)），禁止移至废纸篓"
        }
        if lowerBase == "molegui.app" {
            return "MoleGUI 自身受保护，禁止移至废纸篓"
        }
        if lowerBase == "mole.app" && (virtualPath == "/Applications/Mole.app" || virtualPath.hasPrefix("/Applications/")) {
            return "官方 Mole 应用受保护，禁止移至废纸篓"
        }

        if let bundleID = readBundleIdentifierIfBundle(at: candidate) {
            let assessment = SystemAppProtection.assess(
                path: candidate,
                bundleIdentifier: bundleID,
                rootPrefix: prefix
            )
            if assessment.isProtected {
                return assessment.reason ?? "受保护的系统或应用组件，禁止移至废纸篓"
            }
        }

        return nil
    }

    private func evaluateHardSystemAndExternalDenials(
        _ candidate: String,
        home: String,
        prefix: String,
        selfPaths: [String]
    ) -> String? {
        let virtualPath = stripRootPrefix(candidate, prefix: prefix)

        if PathSafety.isExternalVolume(virtualPath) || PathSafety.isExternalVolume(candidate) {
            return "外接磁盘 /Volumes 严格只读，禁止标记或移至废纸篓"
        }

        if candidate == "/" || (!prefix.isEmpty && candidate == prefix) {
            return "卷根目录受保护，禁止移至废纸篓"
        }

        for denied in Self.deniedSystemPrefixes {
            if virtualPath == denied || virtualPath.hasPrefix(denied + "/") {
                return "系统保护目录（\(denied)），禁止移至废纸篓"
            }
        }

        // Refuse running app bundle / repo, any ancestor of it, and anything inside an `.app` bundle in selfPaths.
        for selfPath in selfPaths {
            if candidate == selfPath {
                return "当前运行的 MoleGUI 应用或其所在目录受保护，禁止移至废纸篓"
            }
            if selfPath.hasPrefix(candidate + "/") {
                return "该目录是当前运行 MoleGUI 的上级目录，受保护，禁止移至废纸篓"
            }
            if selfPath.lowercased().hasSuffix(".app") && candidate.hasPrefix(selfPath + "/") {
                return "当前运行 MoleGUI 应用包内部受保护，禁止移至废纸篓"
            }
        }

        return nil
    }

    private func stripRootPrefix(_ path: String, prefix: String) -> String {
        guard !prefix.isEmpty else { return path }
        if path == prefix { return "/" }
        if path.hasPrefix(prefix + "/") {
            return String(path.dropFirst(prefix.count))
        }
        return path
    }

    private func resolvedLeafSymlinkTargetIfSymlink(_ path: String) -> String? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        guard (st.st_mode & S_IFMT) == S_IFLNK else { return nil }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return CleanPathValidator.standardizeAbsolute(resolved)
    }

    private func readBundleIdentifierIfBundle(at path: String) -> String? {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        guard ["app", "bundle", "plugin", "prefpane", "appex", "qlgenerator", "saver", "mdimporter", "framework", "kext", "systemextension"].contains(ext) else {
            return nil
        }
        let infoURL = URL(fileURLWithPath: path)
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Info.plist")
        guard let data = try? Data(contentsOf: infoURL),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let bid = plist["CFBundleIdentifier"] as? String,
              !bid.isEmpty else {
            return nil
        }
        return bid
    }

    private func matchesWhitelist(path: String) -> Bool {
        guard !whitelistPatterns.isEmpty else { return false }
        let cleanValidator = CleanPathValidator(
            homeDirectory: homeDirectory,
            rootPrefix: rootPrefix,
            userCacheVarFolderPrefix: nil,
            whitelistPatterns: whitelistPatterns
        )
        return cleanValidator.matchesWhitelist(path: path)
    }
}
