import Foundation

/// Strict path safety allowlist for native AppCleaner-style uninstaller operations.
/// Every candidate path must be a strict descendant of an explicitly allowed directory,
/// and paths under `/Volumes`, `/System`, `/usr`, system root directories, or other users'
/// home directories are unconditionally rejected.
public struct UninstallPathAllowlist: Sendable, Equatable {
    public let homeDirectory: String
    /// Optional filesystem root prefix for synthetic unit-test fixtures (empty string on live macOS).
    public let rootPrefix: String
    /// Optional extra allowed directories (used only by synthetic tests or DEBUG-only `~/Scratch/` fixture runs).
    public let extraAllowedDirectories: [String]

    public init(
        homeDirectory: String = NSHomeDirectory(),
        rootPrefix: String = "",
        extraAllowedDirectories: [String] = []
    ) {
        self.homeDirectory = Self.normalize(homeDirectory)
        let trimmedPrefix = rootPrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedPrefix.isEmpty || trimmedPrefix == "/" {
            self.rootPrefix = ""
        } else {
            self.rootPrefix = Self.normalize(trimmedPrefix)
        }
        self.extraAllowedDirectories = extraAllowedDirectories.map { Self.normalize($0) }
    }

    /// Relative Library / Application directories allowed in the current user domain.
    public static let userRelativeAllowedRoots: [String] = [
        "Applications",
        "Library/Application Support",
        "Library/Application Support/CrashReporter",
        "Library/Caches",
        "Library/HTTPStorages",
        "Library/WebKit",
        "Library/Cookies",
        "Library/Preferences",
        "Library/Preferences/ByHost",
        "Library/Containers",
        "Library/Group Containers",
        "Library/Saved Application State",
        "Library/Autosave Information",
        "Library/Logs",
        "Library/Logs/DiagnosticReports",
        "Library/CrashReporter",
        "Library/LaunchAgents",
        "Library/Application Scripts",
        "Library/Internet Plug-Ins",
        "Library/PreferencePanes",
        "Library/QuickLook",
        "Library/Screen Savers",
        "Library/Spotlight",
        "Library/Widgets",
        "Library/Audio/Plug-Ins",
        "Library/Contextual Menu Items",
        "Library/Input Methods",
    ]

    /// System/local-domain directories allowed for discovery (and removal only if writable & permitted).
    public static let localDomainRelativeAllowedRoots: [String] = [
        "/Applications",
        "/Library/Application Support",
        "/Library/Application Support/CrashReporter",
        "/Library/Caches",
        "/Library/Preferences",
        "/Library/Logs",
        "/Library/Logs/DiagnosticReports",
        "/Library/LaunchAgents",
        "/Library/LaunchDaemons",
        "/Library/PrivilegedHelperTools",
        "/Library/Internet Plug-Ins",
        "/Library/PreferencePanes",
        "/Library/QuickLook",
        "/Library/Screen Savers",
        "/Library/Spotlight",
        "/Library/Widgets",
        "/Library/Audio/Plug-Ins",
        "/private/var/db/receipts",
    ]

    public var allowedParentDirectories: [String] {
        var roots: [String] = []
        roots.reserveCapacity(Self.userRelativeAllowedRoots.count + Self.localDomainRelativeAllowedRoots.count)

        for rel in Self.userRelativeAllowedRoots {
            roots.append(Self.normalize((homeDirectory as NSString).appendingPathComponent(rel)))
        }
        for abs in Self.localDomainRelativeAllowedRoots {
            roots.append(applyRootPrefix(abs))
        }
        for extra in extraAllowedDirectories {
            roots.append(extra)
        }
        return roots
    }

    public func applyRootPrefix(_ absolutePath: String) -> String {
        guard !rootPrefix.isEmpty else {
            return Self.canonicalizeVarReceipts(Self.normalize(absolutePath), rootPrefix: "")
        }
        let cleaned = absolutePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned == rootPrefix || cleaned.hasPrefix(rootPrefix + "/") {
            return Self.canonicalizeVarReceipts(Self.normalize(cleaned), rootPrefix: rootPrefix)
        }
        let stripped = cleaned.hasPrefix("/") ? String(cleaned.dropFirst()) : cleaned
        let joined = (rootPrefix as NSString).appendingPathComponent(stripped)
        return Self.canonicalizeVarReceipts(Self.normalize(joined), rootPrefix: rootPrefix)
    }

    /// Evaluates whether a path is strictly allowed as a removable/scannable item (never a root folder itself).
    public func validationFailureReason(for rawPath: String) -> String? {
        guard !rawPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return "路径为空，已拒绝"
        }

        // Reject explicit traversal components before standardization as an extra defense-in-depth layer.
        if rawPath.split(separator: "/").contains("..") {
            return "路径包含非法目录跳转（..），已拒绝"
        }

        let normalized = Self.canonicalizeVarReceipts(Self.normalize(rawPath), rootPrefix: rootPrefix)
        let resolved = resolveSymlinkIfExists(normalized)

        // Check both the normalized path and its resolved symlink target against hard denials.
        for candidate in [normalized, resolved] {
            if let hardDeny = hardDenialReason(for: candidate) {
                return hardDeny
            }
        }

        let parents = allowedParentDirectories
        // Never allow deleting an allowed root directory itself or an ancestor of it.
        if parents.contains(normalized) || normalized == homeDirectory || normalized == "/" || normalized == rootPrefix {
            return "禁止操作受保护的系统或资料库根目录"
        }

        let isInsideAllowedParent = parents.contains { parent in
            normalized.hasPrefix(parent + "/")
        }
        guard isInsideAllowedParent else {
            return "路径不在允许的卸载安全白名单目录内"
        }

        // If the item is a symlink, also ensure its target is not escaping into denied zones (checked above).
        return nil
    }

    public func isPathAllowedForRemoval(_ rawPath: String) -> Bool {
        validationFailureReason(for: rawPath) == nil
    }

    // MARK: - Helpers

    private func hardDenialReason(for candidate: String) -> String? {
        let virtualPath: String
        if !rootPrefix.isEmpty && candidate.hasPrefix(rootPrefix + "/") {
            virtualPath = String(candidate.dropFirst(rootPrefix.count))
        } else {
            virtualPath = candidate
        }

        if PathSafety.isExternalVolume(virtualPath) || PathSafety.isExternalVolume(candidate) {
            return "外接磁盘 /Volumes 严格只读，禁止移动或删除"
        }

        let deniedPrefixes = [
            "/System",
            "/usr",
            "/bin",
            "/sbin",
            "/etc",
            "/dev",
            "/cores",
            "/opt",
            "/private/etc",
        ]
        for prefix in deniedPrefixes {
            if virtualPath == prefix || virtualPath.hasPrefix(prefix + "/") {
                return "系统保护目录（\(prefix)），禁止修改或删除"
            }
        }

        // Reject other users' home directories (`/Users/<other>`).
        let usersPrefix = applyRootPrefix("/Users")
        if candidate == usersPrefix || candidate.hasPrefix(usersPrefix + "/") {
            let isCurrentUserHome = candidate == homeDirectory || candidate.hasPrefix(homeDirectory + "/")
            if !isCurrentUserHome {
                return "其他用户的主目录受保护，禁止访问或删除"
            }
        }

        return nil
    }

    private func resolveSymlinkIfExists(_ path: String) -> String {
        let fm = FileManager.default
        guard let attrs = try? fm.attributesOfItem(atPath: path),
              let fileType = attrs[.type] as? FileAttributeType,
              fileType == .typeSymbolicLink else {
            return path
        }
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        return Self.canonicalizeVarReceipts(Self.normalize(resolved), rootPrefix: rootPrefix)
    }

    public static func normalize(_ path: String) -> String {
        let expanded = (path as NSString).expandingTildeInPath
        var standardized = (expanded as NSString).standardizingPath
        while standardized.count > 1 && standardized.hasSuffix("/") {
            standardized.removeLast()
        }
        return standardized
    }

    private static func canonicalizeVarReceipts(_ path: String, rootPrefix: String) -> String {
        let varReceipts = rootPrefix.isEmpty ? "/var/db/receipts" : normalize(rootPrefix + "/var/db/receipts")
        let privateVarReceipts = rootPrefix.isEmpty ? "/private/var/db/receipts" : normalize(rootPrefix + "/private/var/db/receipts")
        if path == varReceipts {
            return privateVarReceipts
        }
        if path.hasPrefix(varReceipts + "/") {
            return privateVarReceipts + String(path.dropFirst(varReceipts.count))
        }
        return path
    }
}

// MARK: - System / Apple / Protected App Guard

public enum SystemAppProtection: Sendable {
    /// Built-in protected bundle identifiers that MoleGUI will never allow uninstalling.
    public static let protectedBundleIDs: Set<String> = [
        "com.wszf.molegui",
        "com.tw93.moleapp",
        "com.apple.finder",
        "com.apple.safari",
        "com.apple.systempreferences",
        "com.apple.systemsettings",
        "com.apple.appstore",
        "com.apple.terminal",
        "com.apple.activitymonitor",
        "com.apple.console",
        "com.apple.diskutility",
        "com.apple.keychainaccess",
        "com.apple.mail",
        "com.apple.notes",
        "com.apple.mobilesms",
        "com.apple.photos",
        "com.apple.music",
        "com.apple.preview",
        "com.apple.textedit",
        "com.apple.calculator",
        "com.apple.calendar",
        "com.apple.addressbook",
        "com.apple.reminders",
        "com.apple.facetime",
        "com.apple.maps",
        "com.apple.weather",
        "com.apple.clock",
        "com.apple.shortcuts",
        "com.apple.timeMachine",
    ]

    public struct Assessment: Sendable, Equatable {
        public let isProtected: Bool
        public let reason: String?

        public init(isProtected: Bool, reason: String?) {
            self.isProtected = isProtected
            self.reason = reason
        }
    }

    /// Evaluates whether an app or bundle is protected against uninstallation.
    /// Protected apps may still be scanned read-only to inspect their related files,
    /// but the Remove/Trash action must remain disabled.
    public static func assess(path: String, bundleIdentifier: String, rootPrefix: String = "") -> Assessment {
        let normalized = UninstallPathAllowlist.normalize(path)
        let virtualPath: String
        let normPrefix = rootPrefix.isEmpty ? "" : UninstallPathAllowlist.normalize(rootPrefix)
        if !normPrefix.isEmpty && normalized.hasPrefix(normPrefix + "/") {
            virtualPath = String(normalized.dropFirst(normPrefix.count))
        } else {
            virtualPath = normalized
        }

        if PathSafety.isExternalVolume(virtualPath) || PathSafety.isExternalVolume(normalized) {
            return Assessment(isProtected: true, reason: "外接磁盘 /Volumes 受只读保护，不能卸载")
        }

        if virtualPath.hasPrefix("/System/") || virtualPath == "/System" {
            return Assessment(isProtected: true, reason: "系统/Apple 应用受保护，不能卸载")
        }

        if virtualPath.hasPrefix("/Applications/Utilities/") {
            let lowerID = bundleIdentifier.lowercased()
            if lowerID.isEmpty || lowerID == "unknown" || lowerID.hasPrefix("com.apple.") {
                return Assessment(isProtected: true, reason: "系统/Apple 应用受保护，不能卸载")
            }
        }

        let lowerID = bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerID == "com.wszf.molegui" {
            return Assessment(isProtected: true, reason: "MoleGUI 自身受保护，不能卸载")
        }
        if lowerID == "com.tw93.moleapp" {
            return Assessment(isProtected: true, reason: "官方 Mole 应用受保护，不能卸载")
        }
        if lowerID.hasPrefix("com.apple.") || protectedBundleIDs.contains(lowerID) {
            return Assessment(isProtected: true, reason: "系统/Apple 应用受保护，不能卸载")
        }

        return Assessment(isProtected: false, reason: nil)
    }
}
