import Foundation

public struct MoleBinaryInfo: Sendable, Equatable {
    public let path: String
    public let version: String?

    public init(path: String, version: String? = nil) {
        self.path = path
        self.version = version
    }
}

public enum MoleRuntimeSource: String, CaseIterable, Sendable, Equatable, Codable {
    case custom
    case bundled
    case system

    /// Compact badge label shown next to the version capsule in Settings.
    public var badgeTitle: String {
        switch self {
        case .bundled: return "内置"
        case .system: return "Homebrew"
        case .custom: return "自定义"
        }
    }

    /// Descriptive Chinese label used in fallback warnings and status summaries.
    public var displayName: String {
        switch self {
        case .bundled: return "内置 Mole"
        case .system: return "Homebrew / 系统版"
        case .custom: return "自定义路径"
        }
    }
}

public enum MoleRuntimePreference: String, CaseIterable, Identifiable, Sendable, Equatable, Codable {
    case automatic
    case bundled
    case system
    case custom

    public var id: String { rawValue }

    /// Segmented control label in Settings -> "Mole CLI 配置".
    public var displayName: String {
        switch self {
        case .automatic: return "自动"
        case .bundled: return "内置"
        case .system: return "Homebrew·系统"
        case .custom: return "自定义"
        }
    }

    public static let defaultsKey = "MoleGUI.moleRuntimePreference"
    public static let legacyCustomPathDefaultsKey = "MoleGUI.customMolePath"

    /// Migration: if the user previously configured `MoleGUI.customMolePath` and has no stored
    /// `MoleGUI.moleRuntimePreference` yet, preserve their intent as `.custom`.
    /// Users who never set a preference default to `.automatic`.
    public static func migratedPreference(
        storedRawValue: String?,
        savedCustomPath: String?
    ) -> MoleRuntimePreference {
        if let raw = storedRawValue, let parsed = MoleRuntimePreference(rawValue: raw) {
            return parsed
        }
        if let custom = savedCustomPath?.trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return .custom
        }
        return .automatic
    }
}

public struct MoleRuntimeResolution: Sendable, Equatable {
    public let path: String
    public let source: MoleRuntimeSource
    public let fellBackFrom: MoleRuntimePreference?

    public init(
        path: String,
        source: MoleRuntimeSource,
        fellBackFrom: MoleRuntimePreference? = nil
    ) {
        self.path = path
        self.source = source
        self.fellBackFrom = fellBackFrom
    }
}

public enum MoleBinaryLocator {
    public static let defaultSearchPATH = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
    public static let sanitizedSystemlessPATH = "/usr/bin:/bin:/usr/sbin:/sbin"

    public static func defaultSystemCandidates(homeDirectory: String = NSHomeDirectory()) -> [String] {
        [
            "/opt/homebrew/bin/mo",
            "/usr/local/bin/mo",
            "\(homeDirectory)/.local/bin/mo",
        ]
    }

    public static func isExecutableFile(atPath path: String, fileManager: FileManager = .default) -> Bool {
        var isDir: ObjCBool = false
        guard fileManager.fileExists(atPath: path, isDirectory: &isDir), !isDir.boolValue else {
            return false
        }
        return fileManager.isExecutableFile(atPath: path)
    }

    public static func resolveCustomBinary(
        customPath: String?,
        fileManager: FileManager = .default
    ) -> String? {
        guard let raw = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        let expanded = raw.hasPrefix("~") ? (raw as NSString).expandingTildeInPath : raw
        return isExecutableFile(atPath: expanded, fileManager: fileManager) ? expanded : nil
    }

    public static func resolveBundledBinary(
        bundledDirectory: URL?,
        fileManager: FileManager = .default
    ) -> String? {
        guard let bundledDirectory else { return nil }
        guard BundledMoleRuntime.hasExecutableLayout(at: bundledDirectory, fileManager: fileManager) else {
            return nil
        }
        let moPath = bundledDirectory.appendingPathComponent("mo").path
        return isExecutableFile(atPath: moPath, fileManager: fileManager) ? moPath : nil
    }

    public static func resolveSystemBinary(
        systemCandidates: [String]? = nil,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        disableSystem: Bool = false,
        fileManager: FileManager = .default
    ) -> String? {
        guard !disableSystem else { return nil }
        var candidates: [String] = systemCandidates ?? defaultSystemCandidates()

        if let pathEnv, !pathEnv.isEmpty {
            for dir in pathEnv.split(separator: ":") where !dir.isEmpty {
                candidates.append("\(dir)/mo")
            }
        }

        var seen = Set<String>()
        for candidate in candidates {
            guard seen.insert(candidate).inserted else { continue }
            if isExecutableFile(atPath: candidate, fileManager: fileManager) {
                return candidate
            }
        }
        return nil
    }

    /// Resolves the Mole executable according to the user's preference and available sources.
    ///
    /// Automatic priority: non-empty executable custom path > bundled > system (`/opt/homebrew/bin/mo`,
    /// `/usr/local/bin/mo`, `~/.local/bin/mo`, then `PATH`).
    /// Explicit preferences (`bundled`, `system`, `custom`) select only that source; if it is
    /// unavailable, resolution falls back to the automatic order and records `fellBackFrom`.
    public static func resolve(
        preference: MoleRuntimePreference = .automatic,
        customPath: String? = nil,
        bundledDirectory: URL? = nil,
        systemCandidates: [String]? = nil,
        pathEnv: String? = ProcessInfo.processInfo.environment["PATH"],
        disableSystem: Bool = false,
        fileManager: FileManager = .default
    ) -> MoleRuntimeResolution? {
        let customResolved = resolveCustomBinary(customPath: customPath, fileManager: fileManager)
        let bundledResolved = resolveBundledBinary(bundledDirectory: bundledDirectory, fileManager: fileManager)
        let systemResolved = resolveSystemBinary(
            systemCandidates: systemCandidates,
            pathEnv: pathEnv,
            disableSystem: disableSystem,
            fileManager: fileManager
        )

        func automaticFallback(fellBackFrom: MoleRuntimePreference?) -> MoleRuntimeResolution? {
            if let customResolved {
                return MoleRuntimeResolution(path: customResolved, source: .custom, fellBackFrom: fellBackFrom)
            }
            if let bundledResolved {
                return MoleRuntimeResolution(path: bundledResolved, source: .bundled, fellBackFrom: fellBackFrom)
            }
            if let systemResolved {
                return MoleRuntimeResolution(path: systemResolved, source: .system, fellBackFrom: fellBackFrom)
            }
            return nil
        }

        switch preference {
        case .automatic:
            return automaticFallback(fellBackFrom: nil)
        case .bundled:
            if let bundledResolved {
                return MoleRuntimeResolution(path: bundledResolved, source: .bundled, fellBackFrom: nil)
            }
            return automaticFallback(fellBackFrom: .bundled)
        case .system:
            if let systemResolved {
                return MoleRuntimeResolution(path: systemResolved, source: .system, fellBackFrom: nil)
            }
            return automaticFallback(fellBackFrom: .system)
        case .custom:
            if let customResolved {
                return MoleRuntimeResolution(path: customResolved, source: .custom, fellBackFrom: nil)
            }
            return automaticFallback(fellBackFrom: .custom)
        }
    }

    /// Backwards-compatible convenience wrapper returning only the resolved binary path.
    public static func locate(
        preferredPath: String? = nil,
        bundledDirectory: URL? = nil,
        fileManager: FileManager = .default
    ) -> String? {
        resolve(
            preference: .automatic,
            customPath: preferredPath,
            bundledDirectory: bundledDirectory,
            fileManager: fileManager
        )?.path
    }
}
