import Foundation

// MARK: - App Bundle Name Resolution (Pure & Injectable)

public protocol AppBundleNameResolving: Sendable {
    func appName(forBundleID bundleID: String) -> String?
}

public struct StaticAppBundleNameResolver: AppBundleNameResolving {
    private let map: [String: String]

    public init(_ map: [String: String] = [:]) {
        var lower: [String: String] = [:]
        for (k, v) in map {
            lower[k.lowercased()] = v
        }
        self.map = lower
    }

    public func appName(forBundleID bundleID: String) -> String? {
        map[bundleID.lowercased()]
    }
}

/// Scans `/Applications`, `~/Applications`, and `/System/Applications` shallowly (Info.plist only)
/// to resolve sandbox container bundle IDs to friendly app names.
public struct LiveAppBundleNameResolver: AppBundleNameResolving {
    private let cache: [String: String]

    public init(
        applicationDirectories: [String] = [
            "/Applications",
            "/System/Applications",
            "/System/Applications/Utilities",
            (NSHomeDirectory() as NSString).appendingPathComponent("Applications"),
        ]
    ) {
        var resolved: [String: String] = [:]
        let fm = FileManager.default
        for dir in applicationDirectories {
            guard let entries = try? fm.contentsOfDirectory(atPath: dir) else { continue }
            for entry in entries where entry.hasSuffix(".app") {
                let appPath = (dir as NSString).appendingPathComponent(entry)
                let plistPath = (appPath as NSString).appendingPathComponent("Contents/Info.plist")
                guard let dict = NSDictionary(contentsOfFile: plistPath) else { continue }
                guard let bid = dict["CFBundleIdentifier"] as? String, !bid.isEmpty else { continue }
                let displayName = (dict["CFBundleDisplayName"] as? String)
                    ?? (dict["CFBundleName"] as? String)
                    ?? (entry as NSString).deletingPathExtension
                if !displayName.isEmpty {
                    resolved[bid.lowercased()] = displayName
                }
            }
        }
        self.cache = resolved
    }

    public func appName(forBundleID bundleID: String) -> String? {
        cache[bundleID.lowercased()]
    }
}

/// Thread-safe, lazy-loading TTL cache around `LiveAppBundleNameResolver`.
/// Avoids scanning `/Applications` `Info.plist` files on `@MainActor` or repeating the scan
/// across fast preview and background Mole verification within the same scan window.
public final class CachedAppBundleNameResolver: AppBundleNameResolving, @unchecked Sendable {
    public static let shared = CachedAppBundleNameResolver()

    private let lock = NSLock()
    private let ttl: TimeInterval
    private let loader: @Sendable () -> LiveAppBundleNameResolver
    private var cachedResolver: LiveAppBundleNameResolver?
    private var cachedAt: Date?

    public init(
        ttl: TimeInterval = 60.0,
        loader: @escaping @Sendable () -> LiveAppBundleNameResolver = { LiveAppBundleNameResolver() }
    ) {
        self.ttl = max(0, ttl)
        self.loader = loader
    }

    public func appName(forBundleID bundleID: String) -> String? {
        let resolver = currentResolver()
        return resolver.appName(forBundleID: bundleID)
    }

    /// Captures a frozen per-scan snapshot of the resolver (populating the cache if expired)
    /// so all sections in a scan and its background verification share one consistent map.
    public func snapshotForScan() -> LiveAppBundleNameResolver {
        currentResolver()
    }

    public func invalidate() {
        lock.withLock {
            cachedResolver = nil
            cachedAt = nil
        }
    }

    private func currentResolver() -> LiveAppBundleNameResolver {
        let now = Date()
        if let existing = lock.withLock({ () -> LiveAppBundleNameResolver? in
            if let r = cachedResolver, let at = cachedAt, now.timeIntervalSince(at) <= ttl {
                return r
            }
            return nil
        }) {
            return existing
        }
        let fresh = loader()
        lock.withLock {
            cachedResolver = fresh
            cachedAt = now
        }
        return fresh
    }
}

// MARK: - Structured Raw Record (Shared by CleanListParser & FastCleanScanner)

public struct CleanRawRecord: Sendable, Equatable {
    public let section: String
    public let rawPath: String
    public let sizeBytes: Int64?
    public let sizeText: String
    public let itemCount: Int?
    public let coveredBy: String?
    public let targetKind: FastCleanTargetKind

    public init(
        section: String,
        rawPath: String,
        sizeBytes: Int64?,
        sizeText: String? = nil,
        itemCount: Int? = nil,
        coveredBy: String? = nil,
        targetKind: FastCleanTargetKind = .unclassified
    ) {
        self.section = section
        self.rawPath = rawPath
        self.sizeBytes = sizeBytes
        if let sizeText {
            self.sizeText = sizeText
        } else if let sizeBytes {
            self.sizeText = ByteSizeParser.formatDecimal(sizeBytes)
        } else {
            self.sizeText = "大小未知"
        }
        self.itemCount = itemCount
        self.coveredBy = coveredBy
        self.targetKind = targetKind
    }
}

// MARK: - CleanListParser

public enum CleanListParser {
    /// Parses a snapshot of `~/.config/mole/clean-list.txt` into grouped, risk-classified sections.
    public static func parse(
        _ raw: String,
        homeDirectory: String = NSHomeDirectory(),
        validator: CleanPathValidator? = nil,
        report: CleanPreviewReport? = nil,
        appNameResolver: AppBundleNameResolving = StaticAppBundleNameResolver(),
        scannedAt: Date = Date(),
        sourceFileMtime: Date? = nil
    ) -> CleanSnapshot {
        let cleaned = ANSIStripper.clean(raw)
        let lines = cleaned.components(separatedBy: "\n")

        var sectionOrder: [String] = []
        var rawRecords: [CleanRawRecord] = []
        var currentSection: String?

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }

            if trimmed.hasPrefix("===") && trimmed.hasSuffix("===") && trimmed.count > 6 {
                let secName = String(trimmed.dropFirst(3).dropLast(3)).trimmingCharacters(in: .whitespaces)
                if !secName.isEmpty {
                    currentSection = secName
                    if !sectionOrder.contains(secName) {
                        sectionOrder.append(secName)
                    }
                }
                continue
            }

            guard let parsedLine = parseItemLine(trimmed) else { continue }
            let sectionName = currentSection ?? "Other"
            if !sectionOrder.contains(sectionName) {
                sectionOrder.append(sectionName)
            }
            rawRecords.append(
                CleanRawRecord(
                    section: sectionName,
                    rawPath: parsedLine.path,
                    sizeBytes: parsedLine.sizeBytes,
                    sizeText: parsedLine.sizeText,
                    itemCount: parsedLine.itemCount,
                    coveredBy: parsedLine.coveredBy
                )
            )
        }

        return buildSnapshot(
            sectionOrder: sectionOrder,
            rawRecords: rawRecords,
            homeDirectory: homeDirectory,
            validator: validator,
            report: report,
            appNameResolver: appNameResolver,
            scannedAt: scannedAt,
            sourceFileMtime: sourceFileMtime,
            rawSnapshotText: cleaned
        )
    }

    /// Builds a grouped, deduplicated, risk-classified `CleanSnapshot` from structured raw records.
    /// Used by both `CleanListParser.parse` and `FastCleanScanner` so both paths share identical
    /// grouping, sorting, localization, and `CleanPathValidator` classification.
    public static func buildSnapshot(
        sectionOrder: [String],
        rawRecords: [CleanRawRecord],
        homeDirectory: String = NSHomeDirectory(),
        validator: CleanPathValidator? = nil,
        report: CleanPreviewReport? = nil,
        appNameResolver: AppBundleNameResolving = StaticAppBundleNameResolver(),
        scannedAt: Date = Date(),
        sourceFileMtime: Date? = nil,
        rawSnapshotText: String = ""
    ) -> CleanSnapshot {
        let effectiveValidator = validator ?? CleanPathValidator(homeDirectory: homeDirectory)
        let normHome = effectiveValidator.homeDirectory

        // Deduplicate paths: if the same normalized path appears twice, prefer non-covered over covered.
        var bestRecordByPath: [String: CleanRawRecord] = [:]
        var orderedUniquePaths: [String] = []

        for rec in rawRecords {
            let normPath = CleanPathValidator.standardizeAbsolute(rec.rawPath) ?? rec.rawPath
            if let existing = bestRecordByPath[normPath] {
                if existing.coveredBy != nil && rec.coveredBy == nil {
                    bestRecordByPath[normPath] = rec
                }
            } else {
                bestRecordByPath[normPath] = rec
                orderedUniquePaths.append(normPath)
            }
        }

        // Build CleanPathItem objects grouped by section & groupKey.
        struct GroupBucket {
            let section: String
            let groupKey: String
            let title: String
            let subtitle: String?
            let symbol: String
            var primaryItems: [CleanPathItem] = []
            var coveredItems: [CleanPathItem] = []
        }

        var bucketsBySection: [String: [String: GroupBucket]] = [:]
        var groupOrderBySection: [String: [String]] = [:]
        var coveredPaths = Set<String>()
        var totalCoveredCount = 0

        for pathKey in orderedUniquePaths {
            guard let rec = bestRecordByPath[pathKey] else { continue }
            let normalizedPath = CleanPathValidator.standardizeAbsolute(rec.rawPath) ?? rec.rawPath
            let normalizedCoveredBy = rec.coveredBy.map { CleanPathValidator.standardizeAbsolute($0) ?? $0 }

            let displayPath = shortenHome(normalizedPath, home: normHome)
            let grouping = deriveGroup(
                for: normalizedPath,
                section: rec.section,
                home: normHome,
                appNameResolver: appNameResolver
            )
            let (risk, riskReason) = effectiveValidator.classifyRisk(for: rec.rawPath, sizeBytes: rec.sizeBytes)

            let item = CleanPathItem(
                path: normalizedPath,
                displayPath: displayPath,
                sizeBytes: rec.sizeBytes,
                sizeText: rec.sizeText,
                itemCount: rec.itemCount,
                coveredBy: normalizedCoveredBy,
                section: rec.section,
                groupKey: grouping.key,
                groupTitle: grouping.title,
                groupSubtitle: grouping.subtitle,
                groupSymbol: grouping.symbol,
                risk: risk,
                riskReason: riskReason,
                targetKind: rec.targetKind
            )

            var secBuckets = bucketsBySection[rec.section, default: [:]]
            if secBuckets[grouping.key] == nil {
                secBuckets[grouping.key] = GroupBucket(
                    section: rec.section,
                    groupKey: grouping.key,
                    title: grouping.title,
                    subtitle: grouping.subtitle,
                    symbol: grouping.symbol
                )
                groupOrderBySection[rec.section, default: []].append(grouping.key)
            }

            if item.isCovered {
                secBuckets[grouping.key]?.coveredItems.append(item)
                coveredPaths.insert(item.path)
                totalCoveredCount += 1
            } else {
                secBuckets[grouping.key]?.primaryItems.append(item)
            }
            bucketsBySection[rec.section] = secBuckets
        }

        // Reconcile optional report sections for display hints
        var reportSectionsByLower: [String: CleanSection] = [:]
        if let report {
            for sec in report.sections {
                reportSectionsByLower[sec.title.lowercased()] = sec
            }
        }

        var sections: [CleanSnapshotSection] = []
        for secTitle in sectionOrder {
            guard let secBuckets = bucketsBySection[secTitle] else { continue }
            let reportSec = reportSectionsByLower[secTitle.lowercased()]
            let groupKeys = groupOrderBySection[secTitle] ?? []

            var groups: [CleanSnapshotGroup] = []
            for key in groupKeys {
                guard let bucket = secBuckets[key] else { continue }
                // Omit groups that ONLY have covered children (already counted under parent in another group/section).
                guard !bucket.primaryItems.isEmpty else { continue }

                let sortedItems = bucket.primaryItems.sorted { a, b in
                    let sa = a.sizeBytes ?? -1
                    let sb = b.sizeBytes ?? -1
                    if sa != sb { return sa > sb }
                    return a.displayPath.localizedCaseInsensitiveCompare(b.displayPath) == .orderedAscending
                }

                let reconciledTitle = reconcileCategoryTitle(
                    groupTitle: bucket.title,
                    itemCount: sortedItems.count,
                    reportSection: reportSec
                )

                groups.append(
                    CleanSnapshotGroup(
                        section: secTitle,
                        groupKey: bucket.groupKey,
                        title: bucket.title,
                        subtitle: bucket.subtitle,
                        symbol: bucket.symbol,
                        items: sortedItems,
                        coveredChildren: bucket.coveredItems,
                        reconciledCategoryTitle: reconciledTitle
                    )
                )
            }

            if !groups.isEmpty {
                // Sort groups by total measured size descending, then by item count descending, then by title.
                groups.sort { a, b in
                    if a.totalMeasuredBytes != b.totalMeasuredBytes {
                        return a.totalMeasuredBytes > b.totalMeasuredBytes
                    }
                    if a.items.count != b.items.count {
                        return a.items.count > b.items.count
                    }
                    return a.title.localizedCaseInsensitiveCompare(b.title) == .orderedAscending
                }

                sections.append(
                    CleanSnapshotSection(
                        title: secTitle,
                        localizedTitle: localizeSectionTitle(secTitle),
                        groups: groups
                    )
                )
            }
        }

        return CleanSnapshot(
            scannedAt: scannedAt,
            sourceFileMtime: sourceFileMtime,
            sections: sections,
            coveredPaths: coveredPaths,
            coveredItemCount: totalCoveredCount,
            rawSnapshotText: rawSnapshotText
        )
    }

    public static func localizeSectionTitle(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        switch trimmed.lowercased() {
        case "apps & utilities": return "常用应用与工具"
        case "application support": return "应用支持目录缓存"
        case "other": return "其他清理项"
        default:
            return MoleMessageLocalizer.localizeSectionTitle(trimmed)
        }
    }

    public static func shortenHome(_ path: String, home: String) -> String {
        if path == home { return "~" }
        if path.hasPrefix(home + "/") {
            return "~" + String(path.dropFirst(home.count))
        }
        return path
    }

    // MARK: - Line Parsing

    private struct ParsedLine {
        let path: String
        let sizeBytes: Int64?
        let sizeText: String
        let itemCount: Int?
        let coveredBy: String?
    }

    private static func parseItemLine(_ trimmedLine: String) -> ParsedLine? {
        // Primary separator written by Mole: two spaces + `# ` (`path  # metadata`)
        let pathPart: String
        let metaPart: String

        if let range = trimmedLine.range(of: "  # ", options: .backwards) {
            pathPart = String(trimmedLine[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            metaPart = String(trimmedLine[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        } else if let range = trimmedLine.range(of: " # ", options: .backwards) {
            let candidateMeta = String(trimmedLine[range.upperBound...]).trimmingCharacters(in: .whitespaces)
            if looksLikeMetadata(candidateMeta) {
                pathPart = String(trimmedLine[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
                metaPart = candidateMeta
            } else {
                pathPart = trimmedLine
                metaPart = ""
            }
        } else {
            pathPart = trimmedLine
            metaPart = ""
        }

        guard !pathPart.isEmpty else { return nil }
        // Accept absolute paths or malformed lines (so validator can mark them blocked if tested).
        // Ignore pure divider lines or non-path noise that doesn't contain `/`.
        guard pathPart.contains("/") || pathPart.hasPrefix("~") else { return nil }

        if metaPart.isEmpty || metaPart.localizedCaseInsensitiveContains("size unknown") {
            return ParsedLine(
                path: pathPart,
                sizeBytes: nil,
                sizeText: "大小未知",
                itemCount: nil,
                coveredBy: extractCoveredBy(from: metaPart)
            )
        }

        let coveredBy = extractCoveredBy(from: metaPart)
        var workingMeta = metaPart
        if let covRange = workingMeta.range(of: ", counted under ", options: [.caseInsensitive]) {
            workingMeta = String(workingMeta[..<covRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        } else if let covRange = workingMeta.range(of: "counted under ", options: [.caseInsensitive]) {
            workingMeta = String(workingMeta[..<covRange.lowerBound]).trimmingCharacters(in: .whitespaces)
        }

        var itemCount: Int?
        if let countMatch = workingMeta.range(of: #"([0-9]+)\s+items?"#, options: .regularExpression) {
            let digits = workingMeta[countMatch].components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
            itemCount = Int(digits)
        }

        // Parse size from comma-separated parts (e.g. `3.1MB, 12 items` or `12 items, 3.1MB` or `52.0MB`)
        let parts = workingMeta.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        var sizeBytes: Int64?
        for part in parts {
            if part.localizedCaseInsensitiveContains("item") { continue }
            if let parsed = ByteSizeParser.parseBytes(part) {
                sizeBytes = parsed
                break
            }
        }
        if sizeBytes == nil {
            sizeBytes = ByteSizeParser.parseBytes(workingMeta)
        }

        let sizeText = sizeBytes.map { ByteSizeParser.formatDecimal($0) } ?? "大小未知"
        return ParsedLine(
            path: pathPart,
            sizeBytes: sizeBytes,
            sizeText: sizeText,
            itemCount: itemCount,
            coveredBy: coveredBy
        )
    }

    private static func looksLikeMetadata(_ meta: String) -> Bool {
        let lower = meta.lowercased()
        if lower.contains("size unknown") || lower.contains("counted under") || lower.contains("item") {
            return true
        }
        return ByteSizeParser.parseBytes(meta) != nil
    }

    private static func extractCoveredBy(from meta: String) -> String? {
        guard let range = meta.range(of: "counted under ", options: [.caseInsensitive]) else {
            return nil
        }
        let rest = String(meta[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    // MARK: - Path-Based Subcategory Grouping

    private struct GroupInfo {
        let key: String
        let title: String
        let subtitle: String?
        let symbol: String
    }

    private static func deriveGroup(
        for normalizedPath: String,
        section: String,
        home: String,
        appNameResolver: AppBundleNameResolving
    ) -> GroupInfo {
        // Non-home /var/folders user cache
        if normalizedPath.hasPrefix("/var/folders/") || normalizedPath.hasPrefix("/private/var/folders/") {
            if normalizedPath.localizedCaseInsensitiveContains("clang") {
                return GroupInfo(key: "var:clang", title: "Clang 模块缓存", subtitle: "/var/folders", symbol: "cpu")
            }
            return GroupInfo(key: "var:cache", title: "系统用户临时缓存", subtitle: "/var/folders", symbol: "memorychip")
        }

        guard normalizedPath.hasPrefix(home + "/") else {
            let comps = normalizedPath.split(separator: "/").map(String.init)
            let top = comps.first ?? "其他"
            return GroupInfo(key: "other:\(top)", title: "/\(top)", subtitle: nil, symbol: "folder.fill")
        }

        let rel = String(normalizedPath.dropFirst(home.count + 1))
        let comps = rel.split(separator: "/").map(String.init)
        guard !comps.isEmpty else {
            return GroupInfo(key: "other:root", title: "其他", subtitle: nil, symbol: "folder.fill")
        }

        // Shell dotfiles directly in ~
        if comps.count == 1 && CleanPathValidator.isAllowedShellCacheDotfile(comps[0]) {
            return GroupInfo(key: "shell:dotfiles", title: "Shell 补全与历史缓存", subtitle: "~/.zcompdump / ~/.lesshst", symbol: "terminal.fill")
        }

        // ~/Library/...
        if comps[0] == "Library", comps.count >= 2 {
            let libKind = comps[1]

            if libKind == "Caches" {
                let secLower = section.lowercased()
                if secLower == "user essentials" {
                    return GroupInfo(
                        key: "library:caches",
                        title: MoleMessageLocalizer.localizeCategoryTitle("User app cache"),
                        subtitle: "~/Library/Caches",
                        symbol: "internaldrive.fill"
                    )
                }
                if comps.count >= 3 {
                    let topFolder = comps[2]
                    let lowerTop = topFolder.lowercased()
                    if lowerTop == "homebrew" {
                        return GroupInfo(key: "caches:homebrew", title: MoleMessageLocalizer.localizeCategoryTitle("Homebrew cache"), subtitle: "~/Library/Caches/Homebrew", symbol: "shippingbox.fill")
                    }
                    if lowerTop == "org.swift.swiftpm" {
                        return GroupInfo(key: "caches:swiftpm", title: "SwiftPM 依赖缓存", subtitle: topFolder, symbol: "swift")
                    }
                    if lowerTop == "com.apple.dt.xcode" {
                        return GroupInfo(key: "caches:xcode", title: "Xcode 缓存", subtitle: topFolder, symbol: "hammer.fill")
                    }
                    if lowerTop == "yarn" {
                        return GroupInfo(key: "caches:yarn", title: MoleMessageLocalizer.localizeCategoryTitle("Yarn v1 cache"), subtitle: "~/Library/Caches/Yarn", symbol: "shippingbox.fill")
                    }
                    if let friendly = appNameResolver.appName(forBundleID: topFolder) {
                        return GroupInfo(key: "caches:\(topFolder)", title: "\(friendly) 缓存", subtitle: topFolder, symbol: "internaldrive.fill")
                    }
                    return GroupInfo(key: "caches:\(topFolder)", title: friendlyCacheFolderTitle(topFolder), subtitle: "~/Library/Caches/\(topFolder)", symbol: "internaldrive.fill")
                }
                return GroupInfo(key: "library:caches", title: "应用缓存", subtitle: "~/Library/Caches", symbol: "internaldrive.fill")
            }

            if libKind == "Logs" {
                if comps.count >= 3 && comps[2].lowercased() == "coresimulator" {
                    return GroupInfo(key: "logs:coresimulator", title: "CoreSimulator 模拟器日志", subtitle: "~/Library/Logs/CoreSimulator", symbol: "doc.text.magnifyingglass")
                }
                return GroupInfo(
                    key: "library:logs",
                    title: MoleMessageLocalizer.localizeCategoryTitle("User app logs"),
                    subtitle: "~/Library/Logs",
                    symbol: "doc.text.magnifyingglass"
                )
            }

            if libKind == "Containers", comps.count >= 3 {
                let bundleID = comps[2]
                let friendly = appNameResolver.appName(forBundleID: bundleID) ?? friendlySystemContainerName(bundleID)
                if let friendly, friendly != bundleID {
                    return GroupInfo(key: "container:\(bundleID)", title: friendly, subtitle: bundleID, symbol: "shippingbox.fill")
                }
                return GroupInfo(key: "container:\(bundleID)", title: bundleID, subtitle: "沙盒容器", symbol: "shippingbox.fill")
            }

            if libKind == "Group Containers", comps.count >= 3 {
                let groupID = comps[2]
                return GroupInfo(key: "group_container:\(groupID)", title: groupID, subtitle: "应用组容器", symbol: "square.stack.3d.up.fill")
            }

            if libKind == "Developer" {
                if comps.count >= 3 {
                    let devSub = comps[2]
                    switch devSub.lowercased() {
                    case "xcode":
                        return GroupInfo(key: "dev:xcode", title: "Xcode 构建与缓存", subtitle: "~/Library/Developer/Xcode", symbol: "hammer.fill")
                    case "coresimulator":
                        return GroupInfo(key: "dev:coresimulator", title: "CoreSimulator 模拟器缓存", subtitle: "~/Library/Developer/CoreSimulator", symbol: "iphone")
                    case "xctestdevices":
                        return GroupInfo(key: "dev:xctestdevices", title: "XCTest 测试设备缓存", subtitle: "~/Library/Developer/XCTestDevices", symbol: "checkmark.rectangle.stack")
                    default:
                        return GroupInfo(key: "dev:\(devSub)", title: "开发者数据（\(devSub)）", subtitle: "~/Library/Developer/\(devSub)", symbol: "wrench.and.screwdriver.fill")
                    }
                }
                return GroupInfo(key: "dev:library", title: "开发者工具缓存", subtitle: "~/Library/Developer", symbol: "wrench.and.screwdriver.fill")
            }

            if libKind == "Application Support" {
                if comps.count >= 3 {
                    let appDir = comps[2]
                    if appDir.lowercased() == "crashreporter" {
                        return GroupInfo(
                            key: "appsupport:crashreporter",
                            title: MoleMessageLocalizer.localizeCategoryTitle("Crash reporter data"),
                            subtitle: "~/Library/Application Support/CrashReporter",
                            symbol: "exclamationmark.bubble.fill"
                        )
                    }
                    return GroupInfo(
                        key: "appsupport:\(appDir)",
                        title: appDir,
                        subtitle: "Application Support",
                        symbol: "folder.fill.badge.gearshape"
                    )
                }
                return GroupInfo(key: "appsupport:root", title: "应用支持目录", subtitle: "~/Library/Application Support", symbol: "folder.fill.badge.gearshape")
            }

            if libKind == "Saved Application State" {
                return GroupInfo(key: "library:savedstate", title: "窗口状态缓存", subtitle: "~/Library/Saved Application State", symbol: "macwindow.on.rectangle")
            }

            if libKind == "HTTPStorages" || libKind == "WebKit" {
                return GroupInfo(key: "library:\(libKind.lowercased())", title: "\(libKind) 网页缓存", subtitle: "~/Library/\(libKind)", symbol: "globe")
            }

            return GroupInfo(key: "library:\(libKind)", title: libKind, subtitle: "~/Library/\(libKind)", symbol: "folder.fill")
        }

        // Standard developer dot-directories
        switch comps[0] {
        case ".npm":
            if comps.count >= 2 && comps[1] == "_logs" {
                return GroupInfo(key: "dot:npm-logs", title: MoleMessageLocalizer.localizeCategoryTitle("npm logs"), subtitle: "~/.npm/_logs", symbol: "doc.text.fill")
            }
            return GroupInfo(key: "dot:npm", title: MoleMessageLocalizer.localizeCategoryTitle("npm cache"), subtitle: "~/.npm", symbol: "shippingbox.fill")
        case ".gradle":
            return GroupInfo(key: "dot:gradle", title: "Gradle 缓存", subtitle: "~/.gradle", symbol: "hammer.fill")
        case ".cargo":
            return GroupInfo(key: "dot:cargo", title: "Cargo (Rust) 缓存", subtitle: "~/.cargo", symbol: "shippingbox.fill")
        case ".android":
            return GroupInfo(key: "dot:android", title: "Android 开发缓存", subtitle: "~/.android", symbol: "cpu")
        case ".oh-my-zsh":
            return GroupInfo(key: "dot:ohmyzsh", title: "Oh My Zsh 缓存", subtitle: "~/.oh-my-zsh", symbol: "terminal.fill")
        case ".cache":
            return GroupInfo(key: "dot:cache", title: "通用开发缓存", subtitle: "~/.cache", symbol: "internaldrive.fill")
        default:
            break
        }

        // Project artifacts outside Library
        if let last = comps.last, CleanPathValidator.allowedProjectArtifactNames.contains(last) {
            return GroupInfo(
                key: "project:artifacts",
                title: "项目产物",
                subtitle: "__pycache__ / .dart_tool / build 等",
                symbol: "hammer.fill"
            )
        }

        // Fallback: first meaningful component under ~
        return GroupInfo(
            key: "home:\(comps[0])",
            title: comps[0],
            subtitle: "~/\(comps[0])",
            symbol: "folder.fill"
        )
    }

    private static func friendlySystemContainerName(_ bundleID: String) -> String? {
        let map: [String: String] = [
            "com.apple.geod": "定位与地理服务 (geod)",
            "com.apple.mediaanalysisd": "媒体分析服务",
            "com.apple.wallpaper.extension.aerials": "动态壁纸扩展",
            "com.microsoft.Word": "Microsoft Word",
            "com.microsoft.Excel": "Microsoft Excel",
            "com.microsoft.Powerpoint": "Microsoft PowerPoint",
            "com.tencent.WeWorkMac": "企业微信",
            "com.tencent.xinWeChat": "微信",
        ]
        return map[bundleID]
    }

    private static func friendlyCacheFolderTitle(_ folder: String) -> String {
        let map: [String: String] = [
            "com.apple.helpd": "macOS 帮助系统缓存",
            "com.apple.parsecd": "Siri 建议缓存",
            "com.apple.python": "Apple Python 缓存",
            "com.apple.AppleMediaServices": "Apple 媒体服务缓存",
            "GeoServices": "地图地理瓦片缓存",
        ]
        return map[folder] ?? folder
    }

    private static func reconcileCategoryTitle(
        groupTitle: String,
        itemCount: Int,
        reportSection: CleanSection?
    ) -> String? {
        guard let reportSection else { return nil }
        for cat in reportSection.items {
            let localized = MoleMessageLocalizer.localizeCategoryTitle(cat.name)
            if localized == groupTitle || cat.name.caseInsensitiveCompare(groupTitle) == .orderedSame {
                return localized
            }
            if let count = cat.itemCount, count == itemCount, count > 1 {
                return localized
            }
        }
        return nil
    }
}
