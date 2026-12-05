import Foundation

#if canImport(AppKit)
import AppKit
#endif

// MARK: - Protocols

public protocol RelatedFileScanning: Sendable {
    func inspectBundle(at url: URL, source: String?, measureSize: Bool) async -> InstalledApp?
    func scanRelatedFiles(for app: InstalledApp, includePrimaryBundle: Bool) async -> UninstallScanReport
    func discoverApplications(moleInventory: [UninstallAppItem]) async -> [InstalledApp]
    func discoverExtras(for tab: UninstallTab) async -> [InstalledApp]
    func scanLeftoversForTrashedApp(at trashedAppURL: URL) async -> UninstallScanReport?
}

public extension RelatedFileScanning {
    func inspectBundle(at url: URL) async -> InstalledApp? {
        await inspectBundle(at: url, source: nil, measureSize: true)
    }

    func inspectBundle(at url: URL, source: String?) async -> InstalledApp? {
        await inspectBundle(at: url, source: source, measureSize: true)
    }

    func scanRelatedFiles(for app: InstalledApp) async -> UninstallScanReport {
        await scanRelatedFiles(for: app, includePrimaryBundle: true)
    }
}

// MARK: - Conservative Token Matcher

public struct AppMatchProfile: Sendable, Equatable {
    public let bundleID: String?
    public let vendorToken: String?
    public let productToken: String?
    public let safeAppNames: [String]
    public let safeExecutableNames: [String]

    /// Conservative blocklist of short or generic names that would cause false positives
    /// if matched directly in `~/Library/*` directories.
    public static let genericNameBlocklist: Set<String> = [
        "app", "application", "applications", "agent", "agents", "daemon", "daemons",
        "helper", "helpers", "service", "services", "client", "server", "player", "viewer",
        "editor", "reader", "browser", "music", "photos", "photo", "videos", "video", "audio",
        "books", "maps", "calendar", "contacts", "clock", "weather", "notes", "note", "mail",
        "messages", "message", "finder", "system", "settings", "preferences", "utilities",
        "utility", "tools", "tool", "launcher", "updater", "update", "installer", "uninstaller",
        "sync", "cloud", "drive", "backup", "cache", "caches", "logs", "log", "data", "files",
        "file", "docs", "documents", "downloads", "desktop", "shared", "common", "core", "main",
        "default", "test", "demo", "sample", "pro", "plus", "lite", "free", "mini", "studio",
        "home", "work", "office", "chat", "phone", "voice", "image", "images", "screen",
        "window", "menu", "bar", "dock", "widget", "widgets", "plugin", "plugins", "extension",
        "extensions", "manager", "monitor", "cleaner", "guard", "shield", "safe", "security",
        "vpn", "proxy", "network", "crashreporter", "diagnostics", "diagnostic", "preview",
        "calculator", "reminders", "terminal", "console", "safari", "textedit", "shortcuts",
        "apple", "macos", "osx", "darwin", "library", "support", "container", "containers",
        "group", "groups", "temp", "tmp", "bin", "lib", "var", "etc", "usr",
    ]

    public static let genericVendorBlocklist: Set<String> = [
        "app", "apps", "inc", "llc", "ltd", "dev", "org", "net", "com", "io", "co",
        "mac", "macos", "osx", "software", "studio", "labs", "tech", "group", "team",
        "opensource", "github", "local", "personal", "unknown",
    ]

    public init(app: InstalledApp) {
        let rawID = app.bundleIdentifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !rawID.isEmpty && rawID != "unknown" && rawID.contains(".") {
            self.bundleID = rawID
            let segments = rawID.split(separator: ".").map(String.init)
            if segments.count >= 3 {
                let candidateVendor = segments[1]
                if candidateVendor.count >= 3 && !Self.genericVendorBlocklist.contains(candidateVendor) {
                    self.vendorToken = candidateVendor
                } else {
                    self.vendorToken = nil
                }
                let candidateProduct = segments.last ?? ""
                if Self.isSafeNameToken(candidateProduct) {
                    self.productToken = candidateProduct
                } else {
                    self.productToken = nil
                }
            } else {
                self.vendorToken = nil
                self.productToken = nil
            }
        } else {
            self.bundleID = nil
            self.vendorToken = nil
            self.productToken = nil
        }

        let bundleFileStem = URL(fileURLWithPath: app.path).deletingPathExtension().lastPathComponent
        var nameCandidates: [String] = []
        for raw in [app.name, bundleFileStem] {
            let cleaned = Self.stripKnownBundleSuffix(raw).trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isSafeNameToken(cleaned) && !nameCandidates.contains(where: { $0.caseInsensitiveCompare(cleaned) == .orderedSame }) {
                nameCandidates.append(cleaned)
            }
        }
        self.safeAppNames = nameCandidates

        var execCandidates: [String] = []
        if let exec = app.executableName?.trimmingCharacters(in: .whitespacesAndNewlines),
           Self.isSafeNameToken(exec),
           !nameCandidates.contains(where: { $0.caseInsensitiveCompare(exec) == .orderedSame }) {
            execCandidates.append(exec)
        }
        self.safeExecutableNames = execCandidates
    }

    /// Rejects short (<4 alphanumeric chars) or generic names to prevent false-positive matches.
    public static func isSafeNameToken(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let lower = trimmed.lowercased()
        if genericNameBlocklist.contains(lower) {
            return false
        }
        let collapsed = collapseAlphanumeric(lower)
        guard collapsed.count >= 4 else { return false }
        if genericNameBlocklist.contains(collapsed) {
            return false
        }
        // Reject tokens made exclusively of generic words (e.g. "App Helper", "Mail Client")
        let words = lower
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        if !words.isEmpty && words.allSatisfy({ genericNameBlocklist.contains($0) || $0.count <= 2 }) {
            return false
        }
        return true
    }

    public func matchEntryName(
        _ entryName: String,
        allowNameMatch: Bool,
        allowExecutableMatch: Bool,
        isGroupContainer: Bool = false,
        isReceipt: Bool = false,
        allowPrefixLogMatch: Bool = false
    ) -> RelatedFileMatchReason? {
        let trimmed = entryName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(".") else { return nil }
        let lower = trimmed.lowercased()
        let strippedLower = Self.stripKnownFileSuffix(lower)

        // 1. Bundle Identifier matching (highest confidence)
        if let bid = bundleID {
            if isReceipt {
                if strippedLower == bid || strippedLower.hasPrefix(bid + ".") || strippedLower.hasPrefix(bid + "-") {
                    return .packageReceipt(bid)
                }
                return nil
            }

            if strippedLower == bid || lower == bid {
                return .bundleIdentifier(bid)
            }
            if lower.hasPrefix(bid + ".") || lower.hasPrefix(bid + "-") || lower.hasPrefix(bid + "_") {
                return .bundleIdentifier(bid)
            }
            if isGroupContainer {
                // Match TeamID-prefixed or group-prefixed containers: e.g. `ABC1234567.com.vendor.app` or `group.com.vendor.app`
                if strippedLower.hasSuffix("." + bid)
                    || strippedLower.contains("." + bid + ".")
                    || strippedLower.contains("." + bid + "-") {
                    return .bundleIdentifier(bid)
                }
            }
        } else if isReceipt {
            return nil
        }

        // 2. Conservative Full App Name matching
        if allowNameMatch {
            for candidate in safeAppNames {
                if matchesNameToken(entryStripped: strippedLower, rawLower: lower, token: candidate, allowPrefixLogMatch: allowPrefixLogMatch) {
                    return .appName(candidate)
                }
            }
        }

        // 3. Conservative Executable Name matching
        if allowExecutableMatch {
            for candidate in safeExecutableNames {
                if matchesNameToken(entryStripped: strippedLower, rawLower: lower, token: candidate, allowPrefixLogMatch: allowPrefixLogMatch) {
                    return .executableName(candidate)
                }
            }
        }

        return nil
    }

    /// Checks whether a directory name matches the bundle's vendor segment (for 1-level vendor subfolder inspection).
    public func matchesVendorDirectory(_ entryName: String) -> String? {
        guard let vendor = vendorToken else { return nil }
        let collapsedEntry = Self.collapseAlphanumeric(entryName.lowercased())
        let collapsedVendor = Self.collapseAlphanumeric(vendor)
        guard !collapsedVendor.isEmpty, collapsedEntry == collapsedVendor else { return nil }
        return entryName
    }

    /// Checks whether a child inside a matched vendor directory corresponds to this specific app.
    public func matchVendorChild(_ childName: String, vendorDirName: String) -> RelatedFileMatchReason? {
        let lower = childName.lowercased()
        let stripped = Self.stripKnownFileSuffix(lower)

        if let bid = bundleID, (stripped == bid || lower.hasPrefix(bid + ".")) {
            return .vendorSubpath(vendor: vendorDirName, target: childName)
        }
        if let product = productToken, matchesNameToken(entryStripped: stripped, rawLower: lower, token: product, allowPrefixLogMatch: false) {
            return .vendorSubpath(vendor: vendorDirName, target: childName)
        }
        for candidate in safeAppNames {
            if matchesNameToken(entryStripped: stripped, rawLower: lower, token: candidate, allowPrefixLogMatch: false) {
                return .vendorSubpath(vendor: vendorDirName, target: childName)
            }
        }
        for candidate in safeExecutableNames {
            if matchesNameToken(entryStripped: stripped, rawLower: lower, token: candidate, allowPrefixLogMatch: false) {
                return .vendorSubpath(vendor: vendorDirName, target: childName)
            }
        }
        return nil
    }

    private func matchesNameToken(entryStripped: String, rawLower: String, token: String, allowPrefixLogMatch: Bool) -> Bool {
        let tokenLower = token.lowercased()
        if entryStripped == tokenLower || rawLower == tokenLower {
            return true
        }
        let collapsedEntry = Self.collapseAlphanumeric(entryStripped)
        let collapsedToken = Self.collapseAlphanumeric(tokenLower)
        if collapsedToken.count >= 4 && collapsedEntry == collapsedToken {
            return true
        }
        if allowPrefixLogMatch {
            for sep in ["-", "_", ".", " "] {
                if rawLower.hasPrefix(tokenLower + sep) {
                    return true
                }
            }
        }
        return false
    }

    public static func collapseAlphanumeric(_ text: String) -> String {
        String(text.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
    }

    private static func stripKnownBundleSuffix(_ text: String) -> String {
        let suffixes = [".app", ".prefpane", ".qlgenerator", ".saver", ".mdimporter", ".wdgt", ".appex", ".plugin", ".webplugin"]
        let lower = text.lowercased()
        for suffix in suffixes where lower.hasSuffix(suffix) {
            return String(text.dropLast(suffix.count))
        }
        return text
    }

    private static func stripKnownFileSuffix(_ lower: String) -> String {
        let suffixes = [
            ".lssharedfilelist.plist",
            ".savedstate",
            ".binarycookies",
            ".plist",
            ".bom",
            ".crash",
            ".ips",
            ".diag",
            ".log",
            ".cache",
            ".sqlite",
            ".sqlite-shm",
            ".sqlite-wal",
            ".db",
            ".app",
        ]
        for suffix in suffixes where lower.hasSuffix(suffix) {
            return String(lower.dropLast(suffix.count))
        }
        return lower
    }
}

// MARK: - Live Related File Scanner

public final class LocalRelatedFileScanner: RelatedFileScanning, @unchecked Sendable {
    public typealias RunningBundleIDsProvider = @Sendable () -> Set<String>

    public let allowlist: UninstallPathAllowlist
    private let runningBundleIDsProvider: RunningBundleIDsProvider

    public init(
        allowlist: UninstallPathAllowlist = UninstallPathAllowlist(),
        runningBundleIDsProvider: RunningBundleIDsProvider? = nil
    ) {
        self.allowlist = allowlist
        if let provider = runningBundleIDsProvider {
            self.runningBundleIDsProvider = provider
        } else {
            self.runningBundleIDsProvider = {
                #if canImport(AppKit)
                Set(
                    NSWorkspace.shared.runningApplications
                        .compactMap { $0.bundleIdentifier?.lowercased() }
                )
                #else
                []
                #endif
            }
        }
    }

    // MARK: - Bundle Inspection (supports `.app`, aliases, plugins, widgets, preference panes)

    public func inspectBundle(at url: URL, source: String? = nil, measureSize: Bool = true) async -> InstalledApp? {
        let resolvedURL = resolveAliasSafely(url)
        let path = UninstallPathAllowlist.normalize(resolvedURL.path)
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return nil }

        let ext = resolvedURL.pathExtension
        guard let kind = AppItemKind.fromPathExtension(ext) else { return nil }

        let metadata = readBundleMetadata(at: resolvedURL)
        let displayName = metadata.displayName
            ?? metadata.bundleName
            ?? resolvedURL.deletingPathExtension().lastPathComponent
        let bundleID = metadata.bundleIdentifier ?? "unknown"
        let protection = SystemAppProtection.assess(
            path: path,
            bundleIdentifier: bundleID,
            rootPrefix: allowlist.rootPrefix
        )
        let runningIDs = runningBundleIDsProvider()
        let isRunning = bundleID != "unknown" && runningIDs.contains(bundleID.lowercased())
        let measuredSize: Int64? = measureSize ? measureItemSize(at: path) : nil

        let inferredSource: String
        if let source, !source.isEmpty {
            inferredSource = source
        } else if path.hasPrefix(allowlist.homeDirectory + "/") {
            inferredSource = kind == .application ? "用户应用" : "用户组件"
        } else if path.hasPrefix(allowlist.applyRootPrefix("/System")) {
            inferredSource = "系统内置"
        } else {
            inferredSource = kind == .application ? "应用程序" : "系统级组件"
        }

        return InstalledApp(
            name: displayName,
            bundleIdentifier: bundleID,
            executableName: metadata.executableName,
            version: metadata.version,
            path: path,
            sizeBytes: measuredSize,
            source: inferredSource,
            kind: kind,
            isSystemOrProtected: protection.isProtected,
            protectionReason: protection.reason,
            isRunning: isRunning
        )
    }

    // MARK: - App & Extras Discovery

    public func discoverApplications(moleInventory: [UninstallAppItem]) async -> [InstalledApp] {
        let fm = FileManager.default
        let runningIDs = runningBundleIDsProvider()
        var byPath: [String: InstalledApp] = [:]

        // 1. Seed from Mole inventory (already has precomputed sizes + Homebrew source tags)
        for item in moleInventory {
            let normPath = UninstallPathAllowlist.normalize(item.path)
            guard fm.fileExists(atPath: normPath) else { continue }
            let url = URL(fileURLWithPath: normPath)
            let metadata = readBundleMetadata(at: url)
            let bundleID = (item.bundleId != "unknown" && !item.bundleId.isEmpty)
                ? item.bundleId
                : (metadata.bundleIdentifier ?? "unknown")
            let protection = SystemAppProtection.assess(
                path: normPath,
                bundleIdentifier: bundleID,
                rootPrefix: allowlist.rootPrefix
            )
            let isRunning = bundleID != "unknown" && runningIDs.contains(bundleID.lowercased())
            byPath[normPath] = InstalledApp(
                name: item.name,
                bundleIdentifier: bundleID,
                executableName: metadata.executableName,
                version: metadata.version,
                path: normPath,
                sizeBytes: item.sizeBytes,
                source: item.source.isEmpty ? "应用程序" : item.source,
                kind: .application,
                isSystemOrProtected: protection.isProtected,
                protectionReason: protection.reason,
                isRunning: isRunning,
                uninstallName: item.uninstallName
            )
        }

        // 2. Supplement with direct scan of `/Applications` and `~/Applications`
        let appRoots: [(path: String, source: String)] = [
            (allowlist.applyRootPrefix("/Applications"), "应用程序"),
            (UninstallPathAllowlist.normalize((allowlist.homeDirectory as NSString).appendingPathComponent("Applications")), "用户应用"),
        ]

        for root in appRoots {
            guard let entries = try? fm.contentsOfDirectory(atPath: root.path) else { continue }
            for entry in entries {
                guard entry.lowercased().hasSuffix(".app") else { continue }
                let fullPath = UninstallPathAllowlist.normalize((root.path as NSString).appendingPathComponent(entry))
                if byPath[fullPath] != nil { continue }
                if let inspected = await inspectBundle(at: URL(fileURLWithPath: fullPath), source: root.source) {
                    byPath[fullPath] = inspected
                }
            }
        }

        return Array(byPath.values).sorted {
            ($0.sizeBytes ?? -1) > ($1.sizeBytes ?? -1)
        }
    }

    public func discoverExtras(for tab: UninstallTab) async -> [InstalledApp] {
        guard tab != .applications else { return [] }
        let fm = FileManager.default
        let scanSpecs = extraScanLocations(for: tab)
        var byPath: [String: InstalledApp] = [:]

        for spec in scanSpecs {
            guard let entries = try? fm.contentsOfDirectory(atPath: spec.directory) else { continue }
            for entry in entries where !entry.hasPrefix(".") {
                let fullPath = UninstallPathAllowlist.normalize((spec.directory as NSString).appendingPathComponent(entry))
                let url = URL(fileURLWithPath: fullPath)
                let ext = url.pathExtension.lowercased()
                guard spec.allowedExtensions.contains(ext) else { continue }
                if byPath[fullPath] != nil { continue }

                let metadata = readBundleMetadata(at: url)
                let bundleID = metadata.bundleIdentifier ?? "unknown"
                let displayName = metadata.displayName
                    ?? metadata.bundleName
                    ?? url.deletingPathExtension().lastPathComponent
                let protection = SystemAppProtection.assess(
                    path: fullPath,
                    bundleIdentifier: bundleID,
                    rootPrefix: allowlist.rootPrefix
                )
                let size = measureItemSize(at: fullPath)
                byPath[fullPath] = InstalledApp(
                    name: displayName,
                    bundleIdentifier: bundleID,
                    executableName: metadata.executableName,
                    version: metadata.version,
                    path: fullPath,
                    sizeBytes: size,
                    source: spec.sourceLabel,
                    kind: spec.kind,
                    isSystemOrProtected: protection.isProtected,
                    protectionReason: protection.reason,
                    isRunning: false
                )
            }
        }

        return Array(byPath.values).sorted {
            ($0.sizeBytes ?? -1) > ($1.sizeBytes ?? -1)
        }
    }

    // MARK: - Related File Discovery (AppCleaner-style)

    public func scanRelatedFiles(for app: InstalledApp, includePrimaryBundle: Bool = true) async -> UninstallScanReport {
        let fm = FileManager.default
        let profile = AppMatchProfile(app: app)
        var foundByPath: [String: RelatedFile] = [:]
        var warnings: [String] = []

        if app.isSystemOrProtected, let reason = app.protectionReason {
            warnings.append(reason)
        }
        if app.isRunning {
            warnings.append("应用「\(app.name)」当前正在运行，建议先退出再执行扫描或卸载。")
        }

        // 1. Primary bundle itself
        if includePrimaryBundle && fm.fileExists(atPath: app.path) {
            let bundleSize = app.sizeBytes ?? measureItemSize(at: app.path)
            let needsAdmin = requiresAdminPrivilege(for: app.path, forceSystemAdminCheck: false)
            let allowFailure = allowlist.validationFailureReason(for: app.path)
            let isProtected = app.isSystemOrProtected || allowFailure != nil
            let protectionReason = app.protectionReason ?? allowFailure

            foundByPath[app.path] = RelatedFile(
                path: app.path,
                name: URL(fileURLWithPath: app.path).lastPathComponent,
                category: .appBundle,
                sizeBytes: bundleSize,
                isDirectory: isDirectoryPath(app.path),
                matchReason: .primaryBundle,
                needsAdmin: needsAdmin,
                isProtected: isProtected,
                protectionReason: protectionReason
            )
        }

        // 2. Scan all allowed user & local-domain Library locations + receipts
        let locations = relatedScanLocations()
        for loc in locations {
            if Task.isCancelled { break }
            guard let entries = try? fm.contentsOfDirectory(atPath: loc.directory) else { continue }

            for entry in entries {
                if Task.isCancelled { break }
                guard !entry.hasPrefix(".") else { continue }
                let fullPath = UninstallPathAllowlist.normalize((loc.directory as NSString).appendingPathComponent(entry))
                if fullPath == app.path || foundByPath[fullPath] != nil { continue }

                var matchedReason = profile.matchEntryName(
                    entry,
                    allowNameMatch: loc.allowNameMatch,
                    allowExecutableMatch: loc.allowExecutableMatch,
                    isGroupContainer: loc.isGroupContainer,
                    isReceipt: loc.isReceipt,
                    allowPrefixLogMatch: loc.allowPrefixLogMatch
                )

                // LaunchAgents / LaunchDaemons plist content fallback check (for helper plists referencing app path or bundle ID)
                if matchedReason == nil && loc.inspectLaunchPlist && entry.lowercased().hasSuffix(".plist") {
                    if let label = matchLaunchAgentPlist(at: fullPath, app: app, profile: profile) {
                        matchedReason = .launchAgentReference(label)
                    }
                }

                if let reason = matchedReason {
                    appendValidatedRelatedFile(
                        path: fullPath,
                        category: loc.category,
                        reason: reason,
                        forceSystemAdminCheck: loc.isSystemDomain,
                        appProtected: app.isSystemOrProtected,
                        appProtectionReason: app.protectionReason,
                        into: &foundByPath
                    )
                    continue
                }

                // 1-level vendor subfolder scan (e.g. `Application Support/<Vendor>/<AppName>`)
                // Never selects the whole `<Vendor>` directory; only selects clearly tied child items.
                if loc.allowVendorSubfolder,
                   isDirectoryPath(fullPath),
                   let vendorName = profile.matchesVendorDirectory(entry),
                   let subEntries = try? fm.contentsOfDirectory(atPath: fullPath) {
                    for subEntry in subEntries where !subEntry.hasPrefix(".") {
                        let subPath = UninstallPathAllowlist.normalize((fullPath as NSString).appendingPathComponent(subEntry))
                        if foundByPath[subPath] != nil { continue }
                        if let subReason = profile.matchVendorChild(subEntry, vendorDirName: vendorName) {
                            appendValidatedRelatedFile(
                                path: subPath,
                                category: loc.category,
                                reason: subReason,
                                forceSystemAdminCheck: loc.isSystemDomain,
                                appProtected: app.isSystemOrProtected,
                                appProtectionReason: app.protectionReason,
                                into: &foundByPath
                            )
                        }
                    }
                }
            }
        }

        let sortedFiles = Array(foundByPath.values).sorted {
            if $0.category.sortOrder != $1.category.sortOrder {
                return $0.category.sortOrder < $1.category.sortOrder
            }
            if $0.sizeBytes != $1.sizeBytes {
                return $0.sizeBytes > $1.sizeBytes
            }
            return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }

        return UninstallScanReport(
            app: app,
            relatedFiles: sortedFiles,
            scannedAt: Date(),
            warnings: warnings
        )
    }

    // MARK: - SmartDelete Helper (pure discovery for a `.app` already inside Trash)

    public func scanLeftoversForTrashedApp(at trashedAppURL: URL) async -> UninstallScanReport? {
        guard let inspected = await inspectBundle(at: trashedAppURL, source: "废纸篓") else {
            return nil
        }
        // Exclude the already-trashed `.app` itself; return only remaining leftovers.
        let report = await scanRelatedFiles(for: inspected, includePrimaryBundle: false)
        return report
    }

    // MARK: - Internal Helpers

    private struct ScanLocation {
        let directory: String
        let category: RelatedFileCategory
        let allowNameMatch: Bool
        let allowExecutableMatch: Bool
        let allowVendorSubfolder: Bool
        let isGroupContainer: Bool
        let isReceipt: Bool
        let isSystemDomain: Bool
        let inspectLaunchPlist: Bool
        let allowPrefixLogMatch: Bool
    }

    private func relatedScanLocations() -> [ScanLocation] {
        let userLib = { (sub: String) -> String in
            UninstallPathAllowlist.normalize((self.allowlist.homeDirectory as NSString).appendingPathComponent("Library/\(sub)"))
        }
        let sysLib = { (sub: String) -> String in
            self.allowlist.applyRootPrefix("/Library/\(sub)")
        }

        return [
            // User domain
            ScanLocation(directory: userLib("Application Support"), category: .applicationSupport, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: true, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Application Support/CrashReporter"), category: .logs, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: true),
            ScanLocation(directory: userLib("Caches"), category: .caches, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: true, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("HTTPStorages"), category: .caches, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("WebKit"), category: .caches, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Cookies"), category: .caches, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Preferences"), category: .preferences, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Preferences/ByHost"), category: .preferences, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Containers"), category: .containers, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Group Containers"), category: .containers, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: true, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Saved Application State"), category: .savedState, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Autosave Information"), category: .savedState, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Logs"), category: .logs, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: true),
            ScanLocation(directory: userLib("Logs/DiagnosticReports"), category: .logs, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: true),
            ScanLocation(directory: userLib("CrashReporter"), category: .logs, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: true),
            ScanLocation(directory: userLib("LaunchAgents"), category: .launchAgents, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: true, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Application Scripts"), category: .scriptsAndPlugins, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: true, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Internet Plug-Ins"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("PreferencePanes"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("QuickLook"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Screen Savers"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Spotlight"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: userLib("Widgets"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: false, inspectLaunchPlist: false, allowPrefixLogMatch: false),

            // Local/System domain (read-only listed; marked needsAdmin when not writable)
            ScanLocation(directory: sysLib("Application Support"), category: .applicationSupport, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: true, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Caches"), category: .caches, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Preferences"), category: .preferences, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Logs"), category: .logs, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: true),
            ScanLocation(directory: sysLib("Logs/DiagnosticReports"), category: .logs, allowNameMatch: true, allowExecutableMatch: true, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: true),
            ScanLocation(directory: sysLib("LaunchAgents"), category: .launchAgents, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: true, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("LaunchDaemons"), category: .launchAgents, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: true, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("PrivilegedHelperTools"), category: .launchAgents, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Internet Plug-Ins"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("PreferencePanes"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("QuickLook"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Screen Savers"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Spotlight"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: sysLib("Widgets"), category: .scriptsAndPlugins, allowNameMatch: true, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: false, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
            ScanLocation(directory: allowlist.applyRootPrefix("/private/var/db/receipts"), category: .receipts, allowNameMatch: false, allowExecutableMatch: false, allowVendorSubfolder: false, isGroupContainer: false, isReceipt: true, isSystemDomain: true, inspectLaunchPlist: false, allowPrefixLogMatch: false),
        ]
    }

    private struct ExtraScanLocation {
        let directory: String
        let allowedExtensions: Set<String>
        let kind: AppItemKind
        let sourceLabel: String
    }

    private func extraScanLocations(for tab: UninstallTab) -> [ExtraScanLocation] {
        let userLib = { (sub: String) -> String in
            UninstallPathAllowlist.normalize((self.allowlist.homeDirectory as NSString).appendingPathComponent("Library/\(sub)"))
        }
        let sysLib = { (sub: String) -> String in
            self.allowlist.applyRootPrefix("/Library/\(sub)")
        }

        switch tab {
        case .applications:
            return []
        case .plugins:
            return [
                ExtraScanLocation(directory: userLib("Internet Plug-Ins"), allowedExtensions: ["plugin", "webplugin", "bundle"], kind: .internetPlugin, sourceLabel: "用户浏览器插件"),
                ExtraScanLocation(directory: sysLib("Internet Plug-Ins"), allowedExtensions: ["plugin", "webplugin", "bundle"], kind: .internetPlugin, sourceLabel: "系统级浏览器插件"),
                ExtraScanLocation(directory: userLib("QuickLook"), allowedExtensions: ["qlgenerator"], kind: .quickLook, sourceLabel: "用户快速查看"),
                ExtraScanLocation(directory: sysLib("QuickLook"), allowedExtensions: ["qlgenerator"], kind: .quickLook, sourceLabel: "系统级快速查看"),
                ExtraScanLocation(directory: userLib("Screen Savers"), allowedExtensions: ["saver"], kind: .screenSaver, sourceLabel: "用户屏保"),
                ExtraScanLocation(directory: sysLib("Screen Savers"), allowedExtensions: ["saver"], kind: .screenSaver, sourceLabel: "系统级屏保"),
                ExtraScanLocation(directory: userLib("Spotlight"), allowedExtensions: ["mdimporter"], kind: .spotlightImporter, sourceLabel: "用户聚焦索引"),
                ExtraScanLocation(directory: sysLib("Spotlight"), allowedExtensions: ["mdimporter"], kind: .spotlightImporter, sourceLabel: "系统级聚焦索引"),
                ExtraScanLocation(directory: userLib("Audio/Plug-Ins/Components"), allowedExtensions: ["component"], kind: .plugin, sourceLabel: "用户音频组件"),
                ExtraScanLocation(directory: sysLib("Audio/Plug-Ins/Components"), allowedExtensions: ["component"], kind: .plugin, sourceLabel: "系统级音频组件"),
                ExtraScanLocation(directory: userLib("Audio/Plug-Ins/VST3"), allowedExtensions: ["vst3"], kind: .plugin, sourceLabel: "用户 VST3 插件"),
                ExtraScanLocation(directory: sysLib("Audio/Plug-Ins/VST3"), allowedExtensions: ["vst3"], kind: .plugin, sourceLabel: "系统级 VST3 插件"),
                ExtraScanLocation(directory: userLib("Contextual Menu Items"), allowedExtensions: ["plugin", "bundle"], kind: .plugin, sourceLabel: "右键菜单插件"),
                ExtraScanLocation(directory: userLib("Input Methods"), allowedExtensions: ["app"], kind: .plugin, sourceLabel: "用户输入法"),
            ]
        case .widgets:
            return [
                ExtraScanLocation(directory: userLib("Widgets"), allowedExtensions: ["wdgt", "appex"], kind: .widget, sourceLabel: "用户小组件"),
                ExtraScanLocation(directory: sysLib("Widgets"), allowedExtensions: ["wdgt", "appex"], kind: .widget, sourceLabel: "系统级小组件"),
            ]
        case .preferencePanes:
            return [
                ExtraScanLocation(directory: userLib("PreferencePanes"), allowedExtensions: ["prefpane"], kind: .preferencePane, sourceLabel: "用户偏好面板"),
                ExtraScanLocation(directory: sysLib("PreferencePanes"), allowedExtensions: ["prefpane"], kind: .preferencePane, sourceLabel: "系统级偏好面板"),
            ]
        }
    }

    private func appendValidatedRelatedFile(
        path: String,
        category: RelatedFileCategory,
        reason: RelatedFileMatchReason,
        forceSystemAdminCheck: Bool,
        appProtected: Bool,
        appProtectionReason: String?,
        into dict: inout [String: RelatedFile]
    ) {
        // Strict safety net: refuse anything outside the allowlist.
        guard allowlist.isPathAllowedForRemoval(path) else { return }

        let needsAdmin = requiresAdminPrivilege(for: path, forceSystemAdminCheck: forceSystemAdminCheck)
        let size = measureItemSize(at: path)

        dict[path] = RelatedFile(
            path: path,
            name: URL(fileURLWithPath: path).lastPathComponent,
            category: category,
            sizeBytes: size,
            isDirectory: isDirectoryPath(path),
            matchReason: reason,
            needsAdmin: needsAdmin,
            isProtected: appProtected,
            protectionReason: appProtectionReason
        )
    }

    private func requiresAdminPrivilege(for path: String, forceSystemAdminCheck: Bool) -> Bool {
        let fm = FileManager.default
        let parentDir = (path as NSString).deletingLastPathComponent
        let writable = fm.isWritableFile(atPath: path) && fm.isWritableFile(atPath: parentDir)
        if !writable {
            return true
        }
        if forceSystemAdminCheck {
            // Even in synthetic tests or loose ACLs, receipts and LaunchDaemons/PrivilegedHelperTools
            // under system domains require elevated privileges on real macOS.
            let receiptsRoot = allowlist.applyRootPrefix("/private/var/db/receipts")
            let daemonsRoot = allowlist.applyRootPrefix("/Library/LaunchDaemons")
            let helpersRoot = allowlist.applyRootPrefix("/Library/PrivilegedHelperTools")
            if path.hasPrefix(receiptsRoot + "/")
                || path.hasPrefix(daemonsRoot + "/")
                || path.hasPrefix(helpersRoot + "/") {
                return true
            }
        }
        return false
    }

    private func matchLaunchAgentPlist(at path: String, app: InstalledApp, profile: AppMatchProfile) -> String? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let fileSize = attrs[.size] as? NSNumber,
              fileSize.intValue <= 65_536,
              let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            return nil
        }

        let label = (plist["Label"] as? String) ?? URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        if let bid = profile.bundleID {
            let lowerLabel = label.lowercased()
            if lowerLabel == bid || lowerLabel.hasPrefix(bid + ".") {
                return label
            }
            if let associated = plist["AssociatedBundleIdentifiers"] as? [String],
               associated.contains(where: { $0.lowercased() == bid }) {
                return label
            }
            if let singleAssoc = plist["AssociatedBundleIdentifiers"] as? String,
               singleAssoc.lowercased() == bid {
                return label
            }
        }
        if let program = plist["Program"] as? String, program.hasPrefix(app.path + "/") {
            return label
        }
        if let args = plist["ProgramArguments"] as? [String],
           args.contains(where: { $0.hasPrefix(app.path + "/") }) {
            return label
        }
        return nil
    }

    private struct BundleMetadata {
        let bundleIdentifier: String?
        let displayName: String?
        let bundleName: String?
        let executableName: String?
        let version: String?
    }

    private func readBundleMetadata(at url: URL) -> BundleMetadata {
        let candidatePlists = [
            url.appendingPathComponent("Contents/Info.plist"),
            url.appendingPathComponent("Info.plist"),
        ]
        for plistURL in candidatePlists {
            guard let data = try? Data(contentsOf: plistURL),
                  let dict = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
                continue
            }
            let bid = (dict["CFBundleIdentifier"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let display = (dict["CFBundleDisplayName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (dict["CFBundleName"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let exec = (dict["CFBundleExecutable"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let version = ((dict["CFBundleShortVersionString"] as? String) ?? (dict["CFBundleVersion"] as? String))?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return BundleMetadata(
                bundleIdentifier: (bid?.isEmpty == false) ? bid : nil,
                displayName: (display?.isEmpty == false) ? display : nil,
                bundleName: (name?.isEmpty == false) ? name : nil,
                executableName: (exec?.isEmpty == false) ? exec : nil,
                version: (version?.isEmpty == false) ? version : nil
            )
        }
        return BundleMetadata(bundleIdentifier: nil, displayName: nil, bundleName: nil, executableName: nil, version: nil)
    }

    private func resolveAliasSafely(_ url: URL) -> URL {
        // Resolve Finder alias files without UI prompts and without mounting external volumes.
        if let resolved = try? URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting]) {
            return resolved
        }
        return url.resolvingSymlinksInPath()
    }

    private func isDirectoryPath(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir) else { return false }
        return isDir.boolValue
    }

    private func measureItemSize(at path: String, maxEntries: Int = 25_000) -> Int64 {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: path, isDirectory: &isDir) else { return 0 }

        if !isDir.boolValue {
            if let values = try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) {
                let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
                return Int64(max(0, bytes))
            }
            return 0
        }

        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey],
            options: []
        ) else {
            return 0
        }

        var total: Int64 = 0
        var count = 0
        while let child = enumerator.nextObject() as? URL {
            count += 1
            if count > maxEntries {
                break
            }
            guard let values = try? child.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .fileSizeKey]) else {
                continue
            }
            if values.isSymbolicLink == true {
                continue
            }
            if values.isRegularFile == true {
                let bytes = values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0
                total += Int64(max(0, bytes))
            }
        }
        return total
    }
}
