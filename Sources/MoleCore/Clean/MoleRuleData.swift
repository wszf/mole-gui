import Darwin
import Foundation

// MARK: - Rule Source & Runtime Parser

/// Locates Mole 1.75.0 runtime shell scripts so protection & default-whitelist rules
/// are loaded dynamically from the bundled runtime rather than diverging on upgrades.
public struct MoleRuleSource: Sendable, Equatable {
    public let runtimeRootDirectory: String?

    public init(runtimeRootDirectory: String?) {
        self.runtimeRootDirectory = runtimeRootDirectory
    }

    public var appProtectionDataURL: URL? {
        runtimeRootDirectory.map {
            URL(fileURLWithPath: $0).appendingPathComponent("lib/core/app_protection_data.sh")
        }
    }

    public var baseScriptURL: URL? {
        runtimeRootDirectory.map {
            URL(fileURLWithPath: $0).appendingPathComponent("lib/core/base.sh")
        }
    }

    public var purgeSharedURL: URL? {
        runtimeRootDirectory.map {
            URL(fileURLWithPath: $0).appendingPathComponent("lib/clean/purge_shared.sh")
        }
    }

    /// Resolves the bundled Mole runtime directory if present (app bundle, staged support dir, or repo vendor/).
    public static func defaultBundled(
        searchPaths: [String] = [],
        bundle: Bundle = .main
    ) -> MoleRuleSource {
        var candidates: [String] = searchPaths
        if let resURL = bundle.resourceURL {
            candidates.append(resURL.appendingPathComponent("mole").path)
        }
        let fm = FileManager.default
        let cwd = fm.currentDirectoryPath
        candidates.append((cwd as NSString).appendingPathComponent("vendor/mole-runtime"))

        for dir in candidates {
            let probe = (dir as NSString).appendingPathComponent("lib/core/app_protection_data.sh")
            if fm.isReadableFile(atPath: probe) {
                return MoleRuleSource(runtimeRootDirectory: dir)
            }
        }
        return MoleRuleSource(runtimeRootDirectory: nil)
    }
}

/// Errors raised when loading Mole's protection or whitelist files fails closed.
public enum MoleRuleLoadError: Error, Sendable, Equatable, LocalizedError {
    case unreadableWhitelist(path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .unreadableWhitelist(let path, let reason):
            return "无法读取白名单文件 \(path)（\(reason)），为防止误清理已停止扫描"
        }
    }
}

/// Parsed data from Mole's shell data files (`lib/core/app_protection_data.sh`,
/// `lib/core/base.sh`, `lib/clean/purge_shared.sh`) plus the user's whitelist.
public struct MoleProtectionRules: Sendable, Equatable {
    public let systemCriticalBundles: [String]
    public let appleUninstallableApps: [String]
    public let endpointSecurityBundlePrefixes: [String]
    public let dataProtectedBundles: [String]
    public let defaultWhitelistPatterns: [String]
    public let safetyWhitelistPatterns: [String]
    public let activeWhitelistPatterns: [String]
    public let whitelistWarnings: [String]
    public let defaultProjectSearchPaths: [String]
    public let projectIndicators: [String]
    public let loadedFromRuntime: Bool

    public var protectFinderMetadata: Bool {
        activeWhitelistPatterns.contains(Self.finderMetadataSentinel)
    }

    public static let finderMetadataSentinel = "FINDER_METADATA"

    public init(
        systemCriticalBundles: [String],
        appleUninstallableApps: [String],
        endpointSecurityBundlePrefixes: [String],
        dataProtectedBundles: [String],
        defaultWhitelistPatterns: [String],
        safetyWhitelistPatterns: [String],
        activeWhitelistPatterns: [String],
        whitelistWarnings: [String] = [],
        defaultProjectSearchPaths: [String],
        projectIndicators: [String],
        loadedFromRuntime: Bool
    ) {
        self.systemCriticalBundles = systemCriticalBundles
        self.appleUninstallableApps = appleUninstallableApps
        self.endpointSecurityBundlePrefixes = endpointSecurityBundlePrefixes
        self.dataProtectedBundles = dataProtectedBundles
        self.defaultWhitelistPatterns = defaultWhitelistPatterns
        self.safetyWhitelistPatterns = safetyWhitelistPatterns
        self.activeWhitelistPatterns = activeWhitelistPatterns
        self.whitelistWarnings = whitelistWarnings
        self.defaultProjectSearchPaths = defaultProjectSearchPaths
        self.projectIndicators = projectIndicators
        self.loadedFromRuntime = loadedFromRuntime
    }

    /// Loads rule arrays from `ruleSource` (falling back to minimal embedded safety defaults
    /// only when no runtime directory is available) and resolves user whitelist semantics
    /// mirroring `load_mole_whitelist` (`vendor/mole-runtime/lib/core/base.sh:473-559`).
    public static func load(
        homeDirectory: String,
        ruleSource: MoleRuleSource,
        whitelistURL: URL? = nil
    ) throws -> MoleProtectionRules {
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory

        var systemCritical: [String] = []
        var appleUninstallable: [String] = []
        var endpointSecurity: [String] = []
        var dataProtected: [String] = []
        var defaultWhitelist: [String] = []
        var safetyWhitelist: [String] = []
        var searchPaths: [String] = []
        var projectIndicators: [String] = []
        var loadedFromRuntime = false

        if let protURL = ruleSource.appProtectionDataURL,
           let content = try? String(contentsOf: protURL, encoding: .utf8) {
            systemCritical = MoleShellArrayParser.parseArray(named: "SYSTEM_CRITICAL_BUNDLES", in: content)
            appleUninstallable = MoleShellArrayParser.parseArray(named: "APPLE_UNINSTALLABLE_APPS", in: content)
            endpointSecurity = MoleShellArrayParser.parseArray(named: "ENDPOINT_SECURITY_BUNDLE_PREFIXES", in: content)
            dataProtected = MoleShellArrayParser.parseArray(named: "DATA_PROTECTED_BUNDLES", in: content)
            loadedFromRuntime = !systemCritical.isEmpty && !dataProtected.isEmpty
        }

        if let baseURL = ruleSource.baseScriptURL,
           let content = try? String(contentsOf: baseURL, encoding: .utf8) {
            defaultWhitelist = MoleShellArrayParser.parseArray(named: "DEFAULT_WHITELIST_PATTERNS", in: content)
                .map { expandShellVars($0, home: normHome) }
            safetyWhitelist = MoleShellArrayParser.parseArray(named: "SAFETY_WHITELIST_PATTERNS", in: content)
                .map { expandShellVars($0, home: normHome) }
        }

        if let purgeURL = ruleSource.purgeSharedURL,
           let content = try? String(contentsOf: purgeURL, encoding: .utf8) {
            searchPaths = MoleShellArrayParser.parseArray(named: "MOLE_PURGE_DEFAULT_SEARCH_PATHS", in: content)
                .map { expandShellVars($0, home: normHome) }
            projectIndicators = MoleShellArrayParser.parseArray(named: "MOLE_PURGE_PROJECT_INDICATORS", in: content)
        }

        if systemCritical.isEmpty {
            systemCritical = Self.fallbackSystemCriticalBundles
        }
        if endpointSecurity.isEmpty {
            endpointSecurity = Self.fallbackEndpointSecurityPrefixes
        }
        if dataProtected.isEmpty {
            dataProtected = Self.fallbackDataProtectedBundles
        }
        if defaultWhitelist.isEmpty {
            defaultWhitelist = Self.fallbackDefaultWhitelistPatterns.map { expandShellVars($0, home: normHome) }
        }
        if safetyWhitelist.isEmpty {
            safetyWhitelist = Self.fallbackSafetyWhitelistPatterns.map { expandShellVars($0, home: normHome) }
        }
        if searchPaths.isEmpty {
            searchPaths = Self.fallbackProjectSearchPaths.map { expandShellVars($0, home: normHome) }
        }
        if projectIndicators.isEmpty {
            projectIndicators = Self.fallbackProjectIndicators
        }

        let effectiveWhitelistURL = whitelistURL ?? CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: normHome)
        let (activePatterns, warnings) = try resolveActiveWhitelist(
            whitelistURL: effectiveWhitelistURL,
            home: normHome,
            defaults: defaultWhitelist,
            safety: safetyWhitelist
        )

        return MoleProtectionRules(
            systemCriticalBundles: systemCritical,
            appleUninstallableApps: appleUninstallable,
            endpointSecurityBundlePrefixes: endpointSecurity,
            dataProtectedBundles: dataProtected,
            defaultWhitelistPatterns: defaultWhitelist,
            safetyWhitelistPatterns: safetyWhitelist,
            activeWhitelistPatterns: activePatterns,
            whitelistWarnings: warnings,
            defaultProjectSearchPaths: searchPaths,
            projectIndicators: projectIndicators,
            loadedFromRuntime: loadedFromRuntime
        )
    }

    /// Mirrors `mole_whitelist_file_state` (`base.sh:418-465`) and `load_mole_whitelist` (`base.sh:473-559`):
    /// - Missing file (confirmed ENOENT): use `defaults` + `safety`.
    /// - Readable file: parse & validate user entries (replacing `defaults`), then unconditionally merge `safety`.
    /// - Present but unreadable / broken symlink / directory: fail closed by throwing `MoleRuleLoadError`.
    private static func resolveActiveWhitelist(
        whitelistURL: URL,
        home: String,
        defaults: [String],
        safety: [String]
    ) throws -> ([String], [String]) {
        let state = inspectWhitelistFileState(at: whitelistURL.path)
        var patterns: [String] = []
        var warnings: [String] = []

        switch state {
        case .missing:
            patterns = defaults
        case .unreadable(let reason):
            throw MoleRuleLoadError.unreadableWhitelist(path: whitelistURL.path, reason: reason)
        case .readable:
            let content: String
            do {
                content = try String(contentsOf: whitelistURL, encoding: .utf8)
            } catch {
                throw MoleRuleLoadError.unreadableWhitelist(
                    path: whitelistURL.path,
                    reason: error.localizedDescription
                )
            }
            var seen = Set<String>()
            for rawLine in content.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") {
                var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if line.isEmpty || line.hasPrefix("#") { continue }

                line = expandShellVars(line, home: home)

                if line.contains("..") {
                    warnings.append("Path traversal not allowed: \(line)")
                    continue
                }
                if line != finderMetadataSentinel {
                    if line.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                        warnings.append("Invalid path format: \(line)")
                        continue
                    }
                    if !line.hasPrefix("/") {
                        warnings.append("Must be absolute path: \(line)")
                        continue
                    }
                }
                if line.contains("//") {
                    warnings.append("Consecutive slashes: \(line)")
                    continue
                }
                if isRejectedSystemWhitelistPath(line) {
                    warnings.append("Protected system path: \(line)")
                    continue
                }
                if seen.insert(line).inserted {
                    patterns.append(line)
                }
            }
        }

        // Expand any leading ~ and unconditionally merge SAFETY_WHITELIST_PATTERNS (`base.sh:348-381, 546-558`).
        var finalPatterns: [String] = []
        var seenFinal = Set<String>()
        for raw in patterns + safety {
            let expanded = expandShellVars(raw, home: home)
            if seenFinal.insert(expanded).inserted {
                finalPatterns.append(expanded)
            }
        }
        return (finalPatterns, warnings)
    }

    private enum WhitelistFileState {
        case readable
        case missing
        case unreadable(String)
    }

    /// Mirrors `mole_whitelist_file_state` (`vendor/mole-runtime/lib/core/base.sh:418-465`).
    private static func inspectWhitelistFileState(at path: String) -> WhitelistFileState {
        guard path.hasPrefix("/") else {
            return .unreadable("invalid path")
        }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        var current = ""
        for (idx, part) in parts.enumerated() {
            current += "/" + part
            var st = Darwin.stat()
            if Darwin.lstat(current, &st) != 0 {
                let err = errno
                if err == ENOENT {
                    return .missing
                }
                return .unreadable("errno \(err)")
            }
            let isLink = (st.st_mode & S_IFMT) == S_IFLNK
            if isLink {
                if stat(current, &st) != 0 {
                    let err = errno
                    if err == ENOENT {
                        return .unreadable("broken symlink")
                    }
                    return .unreadable("errno \(err)")
                }
            }
            let isLast = idx == parts.count - 1
            let modeType = st.st_mode & S_IFMT
            if !isLast {
                if modeType != S_IFDIR {
                    return .unreadable("non-directory parent")
                }
                if Darwin.access(current, X_OK) != 0 {
                    return .unreadable("inaccessible parent directory")
                }
            } else {
                if modeType != S_IFREG {
                    return .unreadable("not a regular file")
                }
            }
        }
        if Darwin.access(path, R_OK) != 0 {
            return .unreadable("permission denied")
        }
        return .readable
    }

    private static func isRejectedSystemWhitelistPath(_ line: String) -> Bool {
        // Mirrors `vendor/mole-runtime/lib/core/base.sh:522-527`
        let prefixes = ["/System", "/bin", "/sbin", "/usr/bin", "/usr/sbin", "/etc", "/var/db"]
        if line == "/" { return true }
        for p in prefixes where line == p || line.hasPrefix(p + "/") {
            return true
        }
        return false
    }

    static func expandShellVars(_ raw: String, home: String) -> String {
        var value = raw
        if value == "~" {
            value = home
        } else if value.hasPrefix("~/") {
            value = home + String(value.dropFirst(1))
        }
        value = value.replacingOccurrences(of: "${HOME}", with: home)
        value = value.replacingOccurrences(of: "$HOME", with: home)
        value = value.replacingOccurrences(of: "$FINDER_METADATA_SENTINEL", with: finderMetadataSentinel)
        value = value.replacingOccurrences(of: "${FINDER_METADATA_SENTINEL}", with: finderMetadataSentinel)
        return value
    }

    // Minimal embedded fallbacks used ONLY when runtime files are absent (e.g. isolated unit tests).
    private static let fallbackSystemCriticalBundles: [String] = [
        "com.apple.finder", "com.apple.dock", "com.apple.Safari", "com.apple.mail",
        "com.apple.systempreferences", "com.apple.SystemSettings", "com.apple.Settings*",
        "com.apple.controlcenter*", "com.apple.Notes", "com.apple.Photos",
        "com.apple.keychain*", "com.apple.security*", "com.apple.cloudd*", "com.apple.iCloud*",
        "com.apple.inputmethod.*", "GlobalPreferences", ".GlobalPreferences",
    ]
    private static let fallbackEndpointSecurityPrefixes: [String] = [
        "com.crowdstrike.", "com.sentinelone.", "com.sentinel-labs.", "com.eset.",
        "com.jamf.", "com.jamfsoftware.", "com.paloaltonetworks.",
        "com.cisco.anyconnect", "com.cisco.secureclient", "com.alibaba.security.",
    ]
    private static let fallbackDataProtectedBundles: [String] = [
        "com.1password.*", "com.agilebits.*", "com.bitwarden.*", "com.jetbrains.*", "JetBrains*",
        "com.microsoft.VSCode", "com.apple.dt.Xcode", "Cursor", "Claude", "ChatGPT",
        "com.openai.codex", "Codex", "codex-runtimes", "Ollama", "com.lmstudio.lmstudio",
        "com.docker.docker", "dev.orbstack.*", "com.tencent.xinWeChat", "com.nssurge.surge-mac",
        "mihomo*", "org.mozilla.*", "Firefox", "com.spotify.client", "com.adobe.*",
    ]
    private static let fallbackDefaultWhitelistPatterns: [String] = [
        "$HOME/Library/Caches/ms-playwright*",
        "$HOME/Library/Caches/camoufox*",
        "$HOME/Library/Caches/Cypress*",
        "$HOME/.gradle/caches/*",
        "$HOME/.gradle/daemon/*",
        "$HOME/.ollama/models/*",
        "$HOME/Library/Caches/com.nssurge.surge-mac/*",
        "$HOME/Library/Application Support/com.nssurge.surge-mac/*",
        "$HOME/Library/Caches/org.R-project.R/R/renv/*",
        "$HOME/Library/Caches/JetBrains*",
        "$HOME/Library/Caches/com.jetbrains.toolbox*",
        "$HOME/Library/Caches/tealdeer/tldr-pages",
        "$HOME/Library/Application Support/JetBrains*",
        "$HOME/Library/Caches/com.apple.finder",
        "$HOME/Library/Mobile Documents*",
        "FINDER_METADATA",
    ]
    private static let fallbackSafetyWhitelistPatterns: [String] = [
        "FINDER_METADATA",
        "$HOME/Library/Caches/com.apple.FontRegistry*",
        "$HOME/Library/Caches/com.apple.spotlight*",
        "$HOME/Library/Caches/com.apple.Spotlight*",
        "$HOME/Library/Caches/CloudKit*",
        "$HOME/Library/Caches/kitty",
        "$HOME/Library/Caches/pypoetry/virtualenvs*",
        "$HOME/Library/Caches/org.R-project.R/R/renv/*",
        "$HOME/Library/Caches/pnpm/dlx*",
        "$HOME/Library/Caches/llama.cpp",
        "$HOME/Library/Caches/Buzz",
    ]
    private static let fallbackProjectSearchPaths: [String] = [
        "$HOME/www", "$HOME/dev", "$HOME/Projects", "$HOME/GitHub", "$HOME/Code",
        "$HOME/Workspace", "$HOME/Repos", "$HOME/Development", "$HOME/Developer",
        "$HOME/Library/CloudStorage", "$HOME/.codex/worktrees", "$HOME/.claude/worktrees",
        "$HOME/.t3/worktrees",
    ]
    private static let fallbackProjectIndicators: [String] = [
        "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "requirements.txt",
        "pom.xml", "build.gradle", "terragrunt.hcl", "Gemfile", "composer.json",
        "pubspec.yaml", "Package.swift", "Makefile", "build.zig", "build.zig.zon", ".git",
    ]
}

// MARK: - Bash Array Parser (for Mole data files)

/// Parses simple bash `readonly NAME=( ... )` and `declare -a NAME=( ... )` array declarations
/// from Mole's shell scripts without executing any shell code.
public enum MoleShellArrayParser {
    public static func parseArray(named name: String, in script: String) -> [String] {
        let lines = script.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        var collecting = false
        var results: [String] = []

        let startToken = "\(name)=("
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !collecting {
                if trimmed.hasPrefix("#") { continue }
                if let range = line.range(of: startToken) {
                    let prefix = line[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
                    if prefix.isEmpty || prefix == "readonly" || prefix == "declare -a" || prefix == "local -a" {
                        collecting = true
                        let remainder = String(line[range.upperBound...])
                        let (items, closed) = extractQuotedTokens(from: remainder)
                        results.append(contentsOf: items)
                        if closed { break }
                    }
                }
                continue
            }

            if trimmed.hasPrefix("#") { continue }
            let (items, closed) = extractQuotedTokens(from: line)
            results.append(contentsOf: items)
            if closed { break }
        }
        return results
    }

    private static func extractQuotedTokens(from line: String) -> ([String], Bool) {
        var tokens: [String] = []
        var i = line.startIndex
        let end = line.endIndex

        while i < end {
            let ch = line[i]
            if ch == "#" {
                return (tokens, false)
            }
            if ch == ")" {
                return (tokens, true)
            }
            if ch == "\"" || ch == "'" {
                let quote = ch
                i = line.index(after: i)
                var value = ""
                while i < end {
                    let c = line[i]
                    if quote == "\"" && c == "\\" {
                        let next = line.index(after: i)
                        if next < end {
                            value.append(line[next])
                            i = line.index(after: next)
                            continue
                        }
                    }
                    if c == quote {
                        i = line.index(after: i)
                        break
                    }
                    value.append(c)
                    i = line.index(after: i)
                }
                tokens.append(value)
                continue
            }
            i = line.index(after: i)
        }
        return (tokens, false)
    }
}

// MARK: - Compiled Glob Matcher

/// Fast in-memory matcher for Bash glob patterns (`*`, `?`, `[...]`) used in Mole's
/// `DATA_PROTECTED_BUNDLES`, `SYSTEM_CRITICAL_BUNDLES`, and `WHITELIST_PATTERNS`.
public struct CompiledGlobSet: Sendable {
    private let exactLiterals: Set<String>
    private let prefixPatterns: [String]       // "foo*"
    private let suffixPatterns: [String]       // "*bar"
    private let containsPatterns: [String]     // "*baz*"
    private let complexPatterns: [String]      // fallback fnmatch (e.g. "a*b*c", "?", "[...]")

    public init(patterns: [String]) {
        var exact = Set<String>()
        var prefixes: [String] = []
        var suffixes: [String] = []
        var contains: [String] = []
        var complex: [String] = []

        for raw in patterns where !raw.isEmpty {
            if !raw.contains("*") && !raw.contains("?") && !raw.contains("[") {
                exact.insert(raw)
                continue
            }
            if raw.contains("?") || raw.contains("[") {
                complex.append(raw)
                continue
            }
            // Only `*` wildcards remain.
            let starCount = raw.reduce(0) { $0 + ($1 == "*" ? 1 : 0) }
            if starCount == 1 {
                if raw.hasSuffix("*") {
                    prefixes.append(String(raw.dropLast()))
                } else if raw.hasPrefix("*") {
                    suffixes.append(String(raw.dropFirst()))
                } else {
                    complex.append(raw)
                }
            } else if starCount == 2 && raw.hasPrefix("*") && raw.hasSuffix("*") {
                let inner = String(raw.dropFirst().dropLast())
                if !inner.isEmpty {
                    contains.append(inner)
                } else {
                    complex.append(raw)
                }
            } else {
                complex.append(raw)
            }
        }

        self.exactLiterals = exact
        self.prefixPatterns = prefixes
        self.suffixPatterns = suffixes
        self.containsPatterns = contains
        self.complexPatterns = complex
    }

    public func matches(_ value: String) -> Bool {
        if exactLiterals.contains(value) { return true }
        for p in prefixPatterns where value.hasPrefix(p) { return true }
        for s in suffixPatterns where value.hasSuffix(s) { return true }
        for c in containsPatterns where value.contains(c) { return true }
        for pat in complexPatterns {
            if fnmatch(pat, value, 0) == 0 {
                return true
            }
        }
        return false
    }
}

// MARK: - In-Memory Protection & Whitelist Engine

/// Direct native port of Mole 1.75.0's path protection and whitelist semantics
/// (`vendor/mole-runtime/lib/core/app_protection.sh` + `lib/core/app_protection_data.sh`
/// + `lib/core/file_ops.sh`).
public struct MolePathProtectionEngine: Sendable {
    public let homeDirectory: String
    public let rules: MoleProtectionRules

    private let dataProtectedMatcher: CompiledGlobSet
    private let cleanProtectedMatcher: CompiledGlobSet
    private let endpointSecurityPrefixesLower: [String]
    private let normalizedWhitelistPatterns: [(pattern: String, hasGlob: Bool)]

    public init(homeDirectory: String, rules: MoleProtectionRules) {
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        self.homeDirectory = normHome
        self.rules = rules
        self.dataProtectedMatcher = CompiledGlobSet(patterns: rules.dataProtectedBundles)
        self.cleanProtectedMatcher = CompiledGlobSet(
            patterns: rules.systemCriticalBundles + rules.dataProtectedBundles
        )
        self.endpointSecurityPrefixesLower = rules.endpointSecurityBundlePrefixes.map { $0.lowercased() }

        self.normalizedWhitelistPatterns = rules.activeWhitelistPatterns.map { raw in
            let norm = Self.normalizeSlashesAndTrimTrailing(raw)
            let hasGlob = norm.contains("*") || norm.contains("?") || norm.contains("[")
            return (norm, hasGlob)
        }
    }

    // MARK: - is_critical_system_component (app_protection.sh:70-89)

    public func isCriticalSystemComponent(_ token: String) -> Bool {
        guard !token.isEmpty else { return false }
        let lower = token.lowercased()
        for keyword in Self.criticalSystemKeywords {
            if lower.contains(keyword) {
                return true
            }
        }
        return false
    }

    private static let criticalSystemKeywords: [String] = [
        "backgroundtaskmanagement", "loginitems", "systempreferences", "systemsettings",
        "settings", "preferences", "controlcenter", "biometrickit", "sfl", "tcc",
    ]

    // MARK: - should_protect_data (app_protection.sh:199-258)

    public func shouldProtectData(_ bundleID: String) -> Bool {
        guard !bundleID.isEmpty else { return false }

        // Fast case-switch prefixes mirroring `app_protection.sh:202-248`.
        if bundleID.hasPrefix("com.apple.")
            || bundleID == "loginwindow"
            || bundleID == "dock"
            || bundleID == "systempreferences"
            || bundleID == "finder"
            || bundleID == "safari"
            || bundleID.hasPrefix("org.cups.")
            || bundleID == "tcc"
            || bundleID == "GlobalPreferences"
            || bundleID == ".GlobalPreferences"
            || bundleID.hasPrefix("org.pqrs.Karabiner")
            || bundleID == "Cursor"
            || bundleID == "Claude"
            || bundleID == "ChatGPT"
            || bundleID == "com.openai.codex"
            || bundleID == "Codex"
            || bundleID == "codex-runtimes"
            || bundleID == "Ollama"
            || bundleID == "com.clash.app"
        {
            return true
        }

        for prefix in Self.dataProtectedFastPrefixes {
            if bundleID.hasPrefix(prefix) {
                return true
            }
        }

        if bundleID.contains("inputmethod")
            || bundleID.contains("InputMethod")
            || bundleID.hasSuffix("IME")
            || bundleID.hasSuffix("-clash")
            || bundleID.hasSuffix("-Clash")
            || bundleID.contains("clash-verge")
            || bundleID.contains("Clash-Verge")
        {
            return true
        }

        // Note: `com.tencent.*`, `com.sogou.*`, `com.baidu.*`, `com.googlecode.*`, `im.rime.*`
        // fall through to DATA_PROTECTED_BUNDLES glob check (`app_protection.sh:249-257`).
        return dataProtectedMatcher.matches(bundleID)
    }

    private static let dataProtectedFastPrefixes: [String] = [
        "backgroundtaskmanagement", "keychain", "security", "bluetooth", "wifi", "network",
        "notification", "accessibility", "universalaccess", "HIToolbox",
        "textinput", "TextInput", "keyboard", "Keyboard", "inputsource", "InputSource",
        "keylayout", "KeyLayout",
        "com.1password.", "com.agilebits.", "com.lastpass.", "com.dashlane.", "com.bitwarden.",
        "com.jetbrains.", "JetBrains", "com.microsoft.", "com.visualstudio.",
        "com.sublimetext.", "com.sublimehq.",
        "com.nssurge.", "com.v2ray.", "com.clash.", "ClashX", "Surge", "Shadowrocket", "Quantumult",
        "clash-", "Clash-", "clash.", "Clash.", "clash_", "clashverge", "ClashVerge",
        "com.docker.", "com.getpostman.", "com.insomnia.",
    ]

    // MARK: - is_endpoint_security_cache_path (app_protection.sh:271-299)

    public func isEndpointSecurityCachePath(_ path: String) -> Bool {
        let inVarFolders = path.hasPrefix("/private/var/folders/") || path.hasPrefix("/var/folders/")
        guard inVarFolders else { return false }
        let lower = path.lowercased()
        for prefix in endpointSecurityPrefixesLower where lower.contains(prefix) {
            return true
        }
        return false
    }

    // MARK: - is_orbstack_runtime_path (app_protection.sh:301-318)

    public func isOrbstackRuntimePath(_ path: String) -> Bool {
        let lower = path.lowercased()
        if lower.contains("/.orbstack/") || lower.hasSuffix("/.orbstack") {
            return true
        }
        if let range = lower.range(of: "/library/group containers/") {
            let rest = String(lower[range.upperBound...])
            let first = rest.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            if first.hasSuffix("dev.orbstack") {
                return true
            }
        }
        return false
    }

    // MARK: - holds_compiled_model_cache (app_protection.sh:330-340)

    public func holdsCompiledModelCache(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        if trimmed.hasSuffix("/com.apple.e5rt.e5bundlecache") {
            return true
        }
        var st = Darwin.stat()
        let child = trimmed + "/com.apple.e5rt.e5bundlecache"
        if stat(child, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR {
            return true
        }
        return false
    }

    // MARK: - _mole_is_shared_home_state_root (app_protection.sh:347-362)

    public func isSharedHomeStateRoot(_ path: String) -> Bool {
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        guard trimmed.hasPrefix(homeDirectory + "/") else { return false }
        let rel = String(trimmed.dropFirst(homeDirectory.count + 1))
        let relLower = rel.lowercased()
        switch relLower {
        case ".cache", ".config", ".local", ".local/bin", ".local/lib", ".local/share", ".local/state":
            return true
        default:
            break
        }
        return rel == "Library/Unity" || rel == "Library/Application Support/Epic"
    }

    // MARK: - _is_wechat_web_profile_cache_child (app_protection.sh:385-396)

    public func isWeChatWebProfileCacheChild(_ path: String) -> Bool {
        let root = homeDirectory + "/Library/Containers/com.tencent.xinWeChat/Data/Documents/app_data/radium/web/profiles/"
        guard path.hasPrefix(root) else { return false }
        let relative = String(path.dropFirst(root.count))
        guard let slash = relative.firstIndex(of: "/") else { return false }
        let profile = relative[..<slash]
        guard !profile.isEmpty else { return false }
        let afterProfile = String(relative[relative.index(after: slash)...])
        if afterProfile.hasPrefix("Cache/") && afterProfile.count > "Cache/".count {
            return true
        }
        if afterProfile.hasPrefix("Service Worker/CacheStorage/")
            && afterProfile.count > "Service Worker/CacheStorage/".count
        {
            return true
        }
        return false
    }

    // MARK: - should_protect_path (app_protection.sh:406-732, cleanup mode)

    public func shouldProtectPath(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty else { return false }
        let path = rawPath
        let trimmed = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path

        // 0. Non-rebuildable local state & Chromium extension storage (`app_protection.sh:412-438`)
        let nonRebuildableHomeExactOrPrefix = [
            homeDirectory + "/.prometheus/data",
            homeDirectory + "/.jupyter/runtime",
            homeDirectory + "/.yarn/berry/cache",
        ]
        for p in nonRebuildableHomeExactOrPrefix where trimmed == p || trimmed.hasPrefix(p + "/") {
            return true
        }
        if trimmed == homeDirectory + "/.gitconfig.lock"
            || trimmed.hasPrefix(homeDirectory + "/.gitconfig.bak")
            || trimmed.hasPrefix(homeDirectory + "/.config/fish/fish_history.bak")
            || trimmed.hasPrefix(homeDirectory + "/.bash_history.bak")
            || trimmed.hasPrefix(homeDirectory + "/.zsh_history.bak")
        {
            return true
        }

        for extSeg in Self.protectedChromiumExtensionSegments {
            if trimmed.hasSuffix("/" + extSeg) || trimmed.contains("/" + extSeg + "/") {
                return true
            }
        }

        if isSharedHomeStateRoot(trimmed) {
            return true
        }

        // Known rebuildable Codex Chromium leaves (`app_protection.sh:454-470`)
        var isKnownRebuildableCachePath = false
        let codexCacheRoot = homeDirectory + "/Library/Caches/Codex/"
        if path.hasPrefix(codexCacheRoot) {
            let sub = String(path.dropFirst(codexCacheRoot.count))
            if sub.hasPrefix("Default/Cache/")
                || sub.hasPrefix("Default/Code Cache/")
                || sub.hasPrefix("codex-browser-app/Cache/")
                || sub.hasPrefix("codex-browser-app/Code Cache/")
            {
                isKnownRebuildableCachePath = true
            } else if sub.hasPrefix("Default/Partitions/") {
                let rest = String(sub.dropFirst("Default/Partitions/".count))
                if let slash = rest.firstIndex(of: "/") {
                    let afterPart = String(rest[rest.index(after: slash)...])
                    if afterPart.hasPrefix("Cache/") || afterPart.hasPrefix("Code Cache/") {
                        isKnownRebuildableCachePath = true
                    }
                }
            }
        }

        if isOrbstackRuntimePath(trimmed) {
            return true
        }

        // 1. Keyword-based matching for system components (`app_protection.sh:476-487`)
        let lower = trimmed.lowercased()
        if lower.contains("systemsettings")
            || lower.contains("systempreferences")
            || lower.contains("controlcenter")
            || lower.contains("com.apple.settings")
            || lower.contains("com.apple.notes")
        {
            return true
        }

        // 2. System UI rendering caches (`app_protection.sh:491-515`)
        if trimmed.contains("com.apple.systempreferences.cache")
            || trimmed.contains("com.apple.Settings.cache")
            || trimmed.contains("com.apple.controlcenter.cache")
            || trimmed.contains("com.apple.finder.cache")
            || trimmed.contains("com.apple.dock.cache")
            || trimmed.contains("/Library/Containers/com.apple.Settings")
            || trimmed.contains("/Library/Containers/com.apple.SystemSettings")
            || trimmed.contains("/Library/Containers/com.apple.controlcenter")
            || trimmed.contains("/Library/Group Containers/com.apple.systempreferences")
            || trimmed.contains("/Library/Group Containers/com.apple.Settings")
        {
            return true
        }
        if trimmed.contains("/com.apple.sharedfilelist/") {
            if trimmed.contains("com.apple.Settings")
                || trimmed.contains("com.apple.SystemSettings")
                || trimmed.contains("systempreferences")
            {
                return true
            }
        }

        // 3. Sandbox container bundle ID extraction (`app_protection.sh:517-533`)
        var isContainerCachePath = false
        if let bundleID = extractSandboxBundleID(from: trimmed) {
            let wechatLogPrefix = homeDirectory + "/Library/Containers/com.tencent.xinWeChat/Data/Documents/app_data/log/"
            let wechatWmpfPrefix = homeDirectory + "/Library/Containers/com.tencent.xinWeChat/Data/.wxapplet/WMPF/"
            if path.contains("/Data/Library/Caches/")
                || path.contains("/Data/tmp/")
                || path.hasPrefix(wechatLogPrefix)
                || path.hasPrefix(wechatWmpfPrefix)
                || isWeChatWebProfileCacheChild(path)
            {
                isContainerCachePath = true
            } else if shouldProtectData(bundleID) {
                return true
            }
        }

        // 4. Hardcoded critical patterns (`app_protection.sh:536-540`)
        if trimmed.contains("com.apple.Settings")
            || trimmed.contains("com.apple.SystemSettings")
            || trimmed.contains("com.apple.controlcenter")
            || trimmed.contains("com.apple.finder")
            || trimmed.contains("com.apple.dock")
        {
            return true
        }

        // 4b. Endpoint security / EDR agent caches (`app_protection.sh:545-547`)
        if isEndpointSecurityCachePath(trimmed) {
            return true
        }

        // 5. Critical preference files, Mole logs, AI state, high-risk denylist (`app_protection.sh:550-692`)
        if matchesSection5Denylist(trimmed: trimmed, lower: lower) {
            return true
        }

        // 6 & 7. Full path & filename against protected bundles (`app_protection.sh:698-729`)
        if !isContainerCachePath && !isKnownRebuildableCachePath {
            if cleanProtectedMatcher.matches(path) {
                return true
            }
            let filename = (trimmed as NSString).lastPathComponent
            if shouldProtectData(filename) {
                return true
            }
        }

        return false
    }

    private static let protectedChromiumExtensionSegments: [String] = [
        "Local Extension Settings",
        "Sync Extension Settings",
        "Managed Extension Settings",
        "Extension State",
        "Extension Rules",
        "Extension Scripts",
        "Service Worker/ScriptCache",
        "Service Worker/Database",
    ]

    private func extractSandboxBundleID(from path: String) -> String? {
        for marker in ["/Library/Containers/", "/Library/Group Containers/"] {
            if let range = path.range(of: marker) {
                let rest = path[range.upperBound...]
                if let slash = rest.firstIndex(of: "/") {
                    let bid = String(rest[..<slash])
                    if !bid.isEmpty { return bid }
                } else if !rest.isEmpty {
                    return String(rest)
                }
            }
        }
        return nil
    }

    private func matchesSection5Denylist(trimmed: String, lower: String) -> Bool {
        if trimmed.hasSuffix("/Library/Preferences/com.apple.dock.plist")
            || trimmed.hasSuffix("/Library/Preferences/com.apple.finder.plist")
        {
            return true
        }
        if trimmed.hasSuffix("/Library/Logs/mole") || trimmed.contains("/Library/Logs/mole/") {
            return true
        }

        // Codex Crashpad/pending direct children exemption (`app_protection.sh:567-581`)
        if let pendingRange = trimmed.range(of: "/Library/Application Support/Codex/Crashpad/pending/") {
            let afterPending = String(trimmed[pendingRange.upperBound...])
            if afterPending.contains("/") {
                return true
            }
            // Direct child of Crashpad/pending falls through (not blocked by blanket Codex rule below).
        } else {
            if trimmed.hasSuffix("/Library/Application Support/Codex")
                || trimmed.contains("/Library/Application Support/Codex/")
                || trimmed.hasSuffix("/Library/Logs/com.openai.codex")
                || trimmed.contains("/Library/Logs/com.openai.codex/")
                || trimmed.hasSuffix("/.codex/sessions")
                || trimmed.contains("/.codex/sessions/")
                || trimmed.hasSuffix("/.codex/auth.json")
                || trimmed.hasSuffix("/.codex/history.jsonl")
                || trimmed.hasSuffix("/.codex/session_index.jsonl")
                || trimmed.hasSuffix("/.codex/cache/session_index.jsonl")
                || trimmed.hasSuffix("/.codex/cache/codex_app_directory")
                || trimmed.contains("/.codex/cache/codex_app_directory/")
                || (trimmed.contains("/.codex/state_") && trimmed.hasSuffix(".sqlite"))
                || (trimmed.contains("/.codex/logs_") && trimmed.hasSuffix(".sqlite"))
            {
                return true
            }
        }

        // Claude Code & AI agent user data (`app_protection.sh:589-611`)
        let claudeHomeLower = (homeDirectory + "/.claude").lowercased()
        if lower == claudeHomeLower
            || lower.hasSuffix("/.claude/projects") || lower.contains("/.claude/projects/")
            || lower.hasSuffix("/.claude/file-history") || lower.contains("/.claude/file-history/")
            || lower.hasSuffix("/.claude/history.jsonl")
        {
            return true
        }
        for aiSeg in Self.protectedAIDataSegments {
            if trimmed.hasSuffix(aiSeg) || trimmed.contains(aiSeg + "/") {
                return true
            }
        }

        // Bluetooth / WiFi / NetworkExtension / iCloud Drive (`app_protection.sh:613-623`)
        if trimmed.contains("/ByHost/com.apple.bluetooth.")
            || trimmed.contains("/ByHost/com.apple.wifi.")
            || (trimmed.contains("/Library/Preferences/com.apple.networkextension") && trimmed.hasSuffix(".plist"))
            || trimmed.contains("/Library/Mobile Documents")
            || trimmed.contains("/Mobile Documents")
        {
            return true
        }

        // Accounts / Keychains / Mail / Calendars / Contacts (`app_protection.sh:628-634`)
        for sensitive in ["/Library/Accounts", "/Library/Keychains", "/Library/Mail", "/Library/Calendars", "/Library/Contacts"] {
            if trimmed.hasSuffix(sensitive) || trimmed.contains(sensitive + "/") {
                return true
            }
        }

        // Audio plugins & creative license data (`app_protection.sh:635-654`)
        for audioPrefix in [
            "/Library/Audio/Plug-Ins/Components",
            "/Library/Audio/Plug-Ins/VST",
            "/Library/Audio/Plug-Ins/VST3",
            "/Library/Application Support/iZotope",
            "/Library/Application Support/LaserSoft Imaging",
        ] {
            if trimmed == audioPrefix || trimmed.hasPrefix(audioPrefix + "/") {
                return true
            }
        }
        if trimmed.hasSuffix("/Library/Application Support/iZotope")
            || trimmed.contains("/Library/Application Support/iZotope/")
            || trimmed.contains("/Library/Preferences/com.native-instruments")
            || (trimmed.contains("/Library/Preferences/com.avid.mediacomposer") && trimmed.hasSuffix(".plist"))
            || (trimmed.contains("/Library/Preferences/com.paceap.") && trimmed.hasSuffix(".plist"))
            || (trimmed.contains("/Library/Preferences/com.fabfilter.") && trimmed.hasSuffix(".plist"))
        {
            return true
        }
        if trimmed.hasPrefix("/private/var/folders/") || trimmed.hasPrefix("/var/folders/") {
            if trimmed.contains("/C/com.native-instruments")
                || trimmed.contains("/C/com.avid.mediacomposer")
                || trimmed.contains("/C/com.paceap.eden.iLokLicenseManager")
            {
                return true
            }
        }

        // Specific protected Library/Caches & ~/.cache/puppeteer (`app_protection.sh:655-686`)
        for cacheDenylist in Self.protectedCacheSuffixes {
            if trimmed.hasSuffix(cacheDenylist) || trimmed.contains(cacheDenylist + "/") {
                return true
            }
        }
        if trimmed.contains("/Library/Caches/Adobe ") || trimmed.contains("/Library/Caches/") && trimmed.contains(" Adobe") {
            return true
        }

        // CoreAudio (`app_protection.sh:689-691`)
        if trimmed.contains("com.apple.coreaudio")
            || trimmed.contains("com.apple.audio.")
            || trimmed.contains("coreaudiod")
        {
            return true
        }

        return false
    }

    private static let protectedAIDataSegments: [String] = [
        "/.claude/plans", "/.claude/tasks", "/.claude/plugins", "/.claude/skills",
        "/.claude/backups", "/.claude/paste-cache",
        "/.codex/archived_sessions", "/.codex/sqlite", "/.codex/memories",
        "/.codex/attachments", "/.codex/generated_images", "/.codex/computer-use", "/.codex/plugins",
        "/.grok/sessions",
        "/.gemini/antigravity", "/.gemini/tmp",
    ]

    private static let protectedCacheSuffixes: [String] = [
        "/Library/Caches/ms-playwright",
        "/Library/Caches/camoufox",
        "/Library/Caches/Cypress",
        "/.cache/puppeteer",
        "/Library/Caches/app.cotypist.Cotypist",
        "/Library/Caches/com.displaylink.DisplayLinkUserAgent",
        "/Library/Caches/com.lasersoft-imaging.SilverFast9",
        "/Library/Caches/com.lasersoft-imaging.SilverFast-9-Installer",
        "/Library/Caches/com.apple.containermanagerd",
        "/Library/Caches/com.apple.homed",
        "/Library/Caches/com.apple.ap.adprivacyd",
        "/Library/Caches/FamilyCircle",
        "/Library/Caches/com.apple.HomeKit",
        "/Library/Caches/com.apple.WorkflowKit.BackgroundShortcutRunner.ShortcutsSandboxCache",
        "/Library/Caches/com.apple.siriactionsd.ShortcutsSandboxCache",
        "/Library/Caches/GIPPseudonymousID",
        "/Library/Caches/CCTClearcutLogger",
        "/Library/Application Support/com.apple.idleassetsd",
        "/Library/Application Support/com.apple.wallpaper",
    ]

    // MARK: - is_path_whitelisted (app_protection.sh:737-793)

    public func isPathWhitelisted(_ rawPath: String) -> Bool {
        guard !rawPath.isEmpty, !normalizedWhitelistPatterns.isEmpty else { return false }
        let normalizedTarget = Self.normalizeSlashesAndTrimTrailing(rawPath)

        for (pattern, hasGlob) in normalizedWhitelistPatterns {
            if normalizedTarget == pattern {
                return true
            }
            if hasGlob && fnmatch(pattern, normalizedTarget, 0) == 0 {
                return true
            }
            // Target is an ancestor of a whitelisted path (`app_protection.sh:782-784`)
            if pattern.hasPrefix(normalizedTarget + "/") {
                return true
            }
            // Target is a descendant of a non-glob whitelisted directory (`app_protection.sh:787-789`)
            if !hasGlob && normalizedTarget.hasPrefix(pattern + "/") {
                return true
            }
        }
        return false
    }

    // MARK: - _mole_is_sqlite_database_path (file_ops.sh:253-274)

    public static func isSQLiteDatabasePath(_ path: String) -> Bool {
        var lower = path.lowercased()
        for suffix in ["-wal", "-shm", "-journal"] {
            if lower.hasSuffix(suffix) {
                lower = String(lower.dropLast(suffix.count))
                break
            }
        }
        return lower.hasSuffix(".db") || lower.hasSuffix(".sqlite") || lower.hasSuffix(".sqlite3")
    }

    // MARK: - Helpers

    private static func normalizeSlashesAndTrimTrailing(_ raw: String) -> String {
        var s = raw
        while s.contains("//") {
            s = s.replacingOccurrences(of: "//", with: "/")
        }
        while s.count > 1 && s.hasSuffix("/") {
            s.removeLast()
        }
        return s
    }
}
