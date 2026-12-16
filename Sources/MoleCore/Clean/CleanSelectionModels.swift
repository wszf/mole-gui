import Foundation

// MARK: - Risk, Tri-State & Execution Mode

public enum CleanItemRisk: String, Sendable, Codable, Equatable, Hashable {
    case safe
    case caution
    case blocked

    public var displayName: String {
        switch self {
        case .safe: return "安全"
        case .caution: return "谨慎"
        case .blocked: return "已保护"
        }
    }
}

public enum CleanSelectionTriState: String, Sendable, Equatable, Hashable {
    case none
    case partial
    case all
}

public enum CleanExecutionMode: String, Sendable, Codable, Equatable, Hashable {
    case moveToTrash
    case permanentDelete

    public var displayName: String {
        switch self {
        case .moveToTrash: return "移至废纸篓"
        case .permanentDelete: return "永久删除"
        }
    }
}

public enum CleanSortOrder: String, CaseIterable, Identifiable, Sendable, Equatable {
    case sizeDescending
    case nameAscending

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sizeDescending: return "按大小"
        case .nameAscending: return "按名称"
        }
    }
}

public enum FastCleanTrustLevel: String, Sendable, Codable, Equatable, Hashable {
    /// Explicitly matched by a fixed-path or fixed-pattern Mole cache/log rule and pre-filtered
    /// against running apps, protection rules, and whitelist. Cleanable right after fast scan finishes.
    case safe
    /// Heuristic walk, project-root cache, ambiguous name, or unclassified origin.
    /// Locked (not selectable or executable) until authoritative Mole dry-run lists it (fail-closed).
    case fuzzy

    public var displayName: String {
        switch self {
        case .safe: return "可立即清理"
        case .fuzzy: return "等待 Mole 核验"
        }
    }
}

/// Explicit rule-origin classification assigned by `FastCleanTargets` at the exact point a candidate
/// matches a Mole target rule. Uses an exhaustive allowlist (default `.unclassified` -> `.fuzzy`).
public enum FastCleanTargetKind: String, CaseIterable, Sendable, Codable, Equatable, Hashable {
    // MARK: Explicit SAFE allowlist (cleanable immediately after fast scan completes)

    /// Ordinary `~/Library/Caches/<app>` entries (plain names or well-formed reverse-DNS bundle IDs)
    /// matched by Mole `user.sh:340-398`, excluding running apps / SingletonLock / SQLite / protected / whitelisted.
    case userAppCache
    /// Explicit user logs (`~/Library/Logs/*`, `~/Library/Logs/DiagnosticReports/*`, `~/Library/DiagnosticReports/*`).
    case userAppLog
    /// Explicit Apple/system user cache rules (`Saved Application State`, `QuickLook`, `iconservices`, `Messages` preview caches, etc.).
    case systemAppleCache
    /// Explicit sandboxed `~/Library/Containers/<bundle>/Data/{Library/Caches,Library/Logs,tmp}` caches.
    case sandboxedContainerCache
    /// Explicit browser caches & profile cache leaves (Safari, Chrome, Chromium, Edge, Arc, Dia, Brave, Firefox, Opera, Vivaldi, etc.).
    case browserCache
    /// Explicit cloud drive & office caches (Dropbox, Google Drive, OneDrive, Word/Excel/PowerPoint/Outlook, iWork, Mail, etc.).
    case cloudAndOfficeCache
    /// Fixed-location developer tool caches (npm, pnpm, bun, yarn, pip/pyenv/poetry/uv/ruff/mypy/pytest, cargo/rustup,
    /// gem/bundle, docker/kube/gcloud/azure, oh-my-zsh, frontend caches, Android/Xcode DerivedData/CoreSimulator/SwiftPM/Expo,
    /// Gradle/JetBrains logs, Clang ModuleCache, Composer/Bazel/Zig, DB/API caches, Homebrew downloads).
    case developerToolFixedCache
    /// Explicit named app & utility caches/logs (`app_caches.sh`: Discord, Slack, Teams, WeChat, Zoom, Figma, Steam, Warp, etc.).
    case appUtilityExplicitCache
    /// Explicit virtualization caches (VMware, Parallels, UTM, VirtualBox `.cache`, Lima, Vagrant `tmp`).
    case virtualizationCache
    /// Explicit `~/Library/Application Support/<App>/<CacheOrLogSubfolder>` & `group.com.apple.contentdelivery` logs
    /// matched by fixed Mole rules (e.g. Chrome/Arc/VS Code/Cursor/Electron dev apps/Steam/Minecraft/WeType).
    case appSupportExplicitCache

    // MARK: Explicit FUZZY (locked until authoritative Mole dry-run lists the path)

    /// `~/.Trash/*` top-level entries (uses Mole `#1517` exemption skipping `should_protect_path`).
    case userTrash
    /// `~/Library/Application Support/com.apple.sharedfilelist/*.sfl2` recent items metadata.
    case recentItemsSharedFileList
    /// Ambiguous dot-separated `~/Library/Caches/<name>` or container name where reverse-DNS corroboration heuristics are weak.
    case ambiguousReverseDNSCache
    /// Generic heuristic walk across arbitrary `~/Library/Application Support/<any-app>/{Cache,GPUCache,...}` directories (Section 8)
    /// or bulk unmeasured (>100 children) directories.
    case appSupportHeuristicWalk
    /// Heuristic walk across user project roots (`.dart_tool`, `__pycache__`, `.next/cache`, sibling `build/`), including roots Mole may time out on.
    case projectCacheWalk
    /// Dynamically parsed `.obsolete` IDE extension directories (`~/.vscode/extensions`, `~/.cursor/extensions`).
    case obsoleteIDEExtension
    /// Age-filtered heuristic file scans (`CrashReporter` >30d, Cursor Agent logs >7d, update packages >3d, Handoff pasteboard >60m).
    case ageBasedHeuristicFile
    /// Apple Silicon / Rosetta update caches (`/Library/Apple/...`, `com.apple.rosetta.update`, etc.).
    case appleSiliconUpdate
    /// Device firmware `.ipsw` files under `~/Library/iTunes/* Software Updates`.
    case deviceFirmware
    /// Default fail-closed fallback for any unclassified or legacy text-parsed item.
    case unclassified

    /// Exhaustive allowlist mapping: ONLY explicit fixed-path/fixed-pattern cache & log rules are `.safe`.
    /// Everything else — heuristic walks, project caches, ambiguous names, unclassified — is `.fuzzy` (fail-closed).
    public var trustLevel: FastCleanTrustLevel {
        switch self {
        case .userAppCache,
             .userAppLog,
             .systemAppleCache,
             .sandboxedContainerCache,
             .browserCache,
             .cloudAndOfficeCache,
             .developerToolFixedCache,
             .appUtilityExplicitCache,
             .virtualizationCache,
             .appSupportExplicitCache:
            return .safe

        case .userTrash,
             .recentItemsSharedFileList,
             .ambiguousReverseDNSCache,
             .appSupportHeuristicWalk,
             .projectCacheWalk,
             .obsoleteIDEExtension,
             .ageBasedHeuristicFile,
             .appleSiliconUpdate,
             .deviceFirmware,
             .unclassified:
            return .fuzzy
        }
    }

    public var displayName: String {
        switch self {
        case .userAppCache: return "用户应用缓存"
        case .userAppLog: return "用户应用日志"
        case .systemAppleCache: return "系统与应用固定缓存"
        case .sandboxedContainerCache: return "沙盒容器缓存"
        case .browserCache: return "浏览器缓存"
        case .cloudAndOfficeCache: return "云盘与办公缓存"
        case .developerToolFixedCache: return "开发工具固定缓存"
        case .appUtilityExplicitCache: return "常用应用明确缓存"
        case .virtualizationCache: return "虚拟化工具缓存"
        case .appSupportExplicitCache: return "Application Support 明确缓存/日志"
        case .userTrash: return "废纸篓项目"
        case .recentItemsSharedFileList: return "最近使用记录"
        case .ambiguousReverseDNSCache: return "模糊命名缓存"
        case .appSupportHeuristicWalk: return "Application Support 启发式目录"
        case .projectCacheWalk: return "项目缓存遍历项"
        case .obsoleteIDEExtension: return "过期编辑器扩展"
        case .ageBasedHeuristicFile: return "按时间启发式文件"
        case .appleSiliconUpdate: return "Apple Silicon 更新缓存"
        case .deviceFirmware: return "设备固件包"
        case .unclassified: return "未分类项"
        }
    }
}

public enum CleanItemVerificationStatus: String, Sendable, Codable, Equatable, Hashable {
    /// Matched by an explicit SAFE Mole rule during fast scan; selectable and cleanable right after
    /// fast scan completes without waiting for background Mole dry-run (still locked if Mole later disagrees).
    case readyBeforeVerification
    /// FUZZY / heuristic / project-cache / unclassified item (or stale cache preview) awaiting
    /// authoritative background `mo clean --dry-run` confirmation. Locked until Mole lists it.
    case pendingVerification
    /// Confirmed present in the latest completed `mo clean --dry-run` `clean-list.txt` (or synthetic fixture).
    case verified
    /// Not listed by the latest completed `mo clean --dry-run` (e.g. Mole protection rule or 6s timeout skip).
    /// Locked and non-executable by fail-closed safety policy.
    case unverifiedByMole
}

// MARK: - Per-Path Clean Snapshot Models

public struct CleanPathItem: Identifiable, Sendable, Codable, Equatable, Hashable {
    public let id: String
    public let path: String
    public let displayPath: String
    public let name: String
    public let sizeBytes: Int64?
    public let sizeText: String
    public let itemCount: Int?
    public let coveredBy: String?
    public let section: String
    public let groupKey: String
    public let groupTitle: String
    public let groupSubtitle: String?
    public let groupSymbol: String
    public let risk: CleanItemRisk
    public let riskReason: String
    public let targetKind: FastCleanTargetKind
    public let verificationStatus: CleanItemVerificationStatus
    public let verificationNote: String?

    public var trustLevel: FastCleanTrustLevel {
        targetKind.trustLevel
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case path
        case displayPath
        case name
        case sizeBytes
        case sizeText
        case itemCount
        case coveredBy
        case section
        case groupKey
        case groupTitle
        case groupSubtitle
        case groupSymbol
        case risk
        case riskReason
        case targetKind
        case verificationStatus
        case verificationNote
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let path = try c.decode(String.self, forKey: .path)
        self.id = try c.decodeIfPresent(String.self, forKey: .id) ?? path
        self.path = path
        self.displayPath = try c.decode(String.self, forKey: .displayPath)
        self.name = try c.decodeIfPresent(String.self, forKey: .name) ?? URL(fileURLWithPath: path).lastPathComponent
        self.sizeBytes = try c.decodeIfPresent(Int64.self, forKey: .sizeBytes)
        self.sizeText = try c.decodeIfPresent(String.self, forKey: .sizeText)
            ?? (self.sizeBytes.map { ByteSizeParser.formatDecimal($0) } ?? "大小未知")
        self.itemCount = try c.decodeIfPresent(Int.self, forKey: .itemCount)
        self.coveredBy = try c.decodeIfPresent(String.self, forKey: .coveredBy)
        self.section = try c.decode(String.self, forKey: .section)
        self.groupKey = try c.decode(String.self, forKey: .groupKey)
        self.groupTitle = try c.decode(String.self, forKey: .groupTitle)
        self.groupSubtitle = try c.decodeIfPresent(String.self, forKey: .groupSubtitle)
        self.groupSymbol = try c.decodeIfPresent(String.self, forKey: .groupSymbol) ?? "folder.fill"
        self.risk = try c.decode(CleanItemRisk.self, forKey: .risk)
        self.riskReason = try c.decode(String.self, forKey: .riskReason)
        // Fail-closed default for legacy cache files without targetKind.
        self.targetKind = try c.decodeIfPresent(FastCleanTargetKind.self, forKey: .targetKind) ?? .unclassified
        self.verificationStatus = try c.decodeIfPresent(CleanItemVerificationStatus.self, forKey: .verificationStatus) ?? .pendingVerification
        self.verificationNote = try c.decodeIfPresent(String.self, forKey: .verificationNote)
    }

    public init(
        path: String,
        displayPath: String,
        name: String? = nil,
        sizeBytes: Int64?,
        sizeText: String? = nil,
        itemCount: Int? = nil,
        coveredBy: String? = nil,
        section: String,
        groupKey: String,
        groupTitle: String,
        groupSubtitle: String? = nil,
        groupSymbol: String = "folder.fill",
        risk: CleanItemRisk,
        riskReason: String,
        targetKind: FastCleanTargetKind = .unclassified,
        verificationStatus: CleanItemVerificationStatus = .verified,
        verificationNote: String? = nil
    ) {
        self.id = path
        self.path = path
        self.displayPath = displayPath
        self.name = name ?? URL(fileURLWithPath: path).lastPathComponent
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
        self.section = section
        self.groupKey = groupKey
        self.groupTitle = groupTitle
        self.groupSubtitle = groupSubtitle
        self.groupSymbol = groupSymbol
        self.risk = risk
        self.riskReason = riskReason
        self.targetKind = targetKind
        self.verificationStatus = verificationStatus
        self.verificationNote = verificationNote
    }

    public func withVerification(
        _ status: CleanItemVerificationStatus,
        note: String? = nil
    ) -> CleanPathItem {
        CleanPathItem(
            path: path,
            displayPath: displayPath,
            name: name,
            sizeBytes: sizeBytes,
            sizeText: sizeText,
            itemCount: itemCount,
            coveredBy: coveredBy,
            section: section,
            groupKey: groupKey,
            groupTitle: groupTitle,
            groupSubtitle: groupSubtitle,
            groupSymbol: groupSymbol,
            risk: risk,
            riskReason: riskReason,
            targetKind: targetKind,
            verificationStatus: status,
            verificationNote: note
        )
    }

    /// True when this entry is already accounted for under an ancestor directory in the snapshot.
    public var isCovered: Bool {
        coveredBy != nil
    }

    public var isUnmeasured: Bool {
        sizeBytes == nil
    }

    /// Covered children, blocked items, FUZZY items pending Mole verification, and Mole-unverified items
    /// are never individually selectable.
    public var isSelectable: Bool {
        guard !isCovered, risk != .blocked else { return false }
        switch verificationStatus {
        case .verified:
            return true
        case .readyBeforeVerification:
            return trustLevel == .safe
        case .pendingVerification, .unverifiedByMole:
            return false
        }
    }

    /// True when the item is selectable AND either authoritatively confirmed by Mole (`.verified`)
    /// OR explicitly classified `.safe` and marked `.readyBeforeVerification` after fast scan.
    public var isExecutable: Bool {
        isSelectable
    }

    /// True when the item is currently awaiting Mole verification (locked FUZZY or stale cache item).
    public var isWaitingForMoleVerification: Bool {
        !isCovered && risk != .blocked && verificationStatus == .pendingVerification
    }

    /// Fresh scans default-select only safe, measured, non-covered, currently-selectable items.
    public var isDefaultSelected: Bool {
        isSelectable && risk == .safe && sizeBytes != nil
    }
}

public struct CleanSnapshotGroup: Identifiable, Sendable, Codable, Equatable {
    public let id: String
    public let section: String
    public let groupKey: String
    public let title: String
    public let subtitle: String?
    public let symbol: String
    public let items: [CleanPathItem]
    public let coveredChildren: [CleanPathItem]
    public let reconciledCategoryTitle: String?

    public init(
        section: String,
        groupKey: String,
        title: String,
        subtitle: String? = nil,
        symbol: String = "folder.fill",
        items: [CleanPathItem],
        coveredChildren: [CleanPathItem] = [],
        reconciledCategoryTitle: String? = nil
    ) {
        self.id = "\(section)|\(groupKey)"
        self.section = section
        self.groupKey = groupKey
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.items = items
        self.coveredChildren = coveredChildren
        self.reconciledCategoryTitle = reconciledCategoryTitle
    }

    public var selectableItems: [CleanPathItem] {
        items.filter(\.isSelectable)
    }

    public var selectableCount: Int {
        items.reduce(0) { $0 + ($1.isSelectable ? 1 : 0) }
    }

    public var blockedCount: Int {
        items.reduce(0) { $0 + ($1.risk == .blocked ? 1 : 0) }
    }

    public var cautionCount: Int {
        items.reduce(0) { $0 + ($1.risk == .caution && $1.verificationStatus != .unverifiedByMole ? 1 : 0) }
    }

    public var unverifiedCount: Int {
        items.reduce(0) { $0 + ($1.verificationStatus == .unverifiedByMole ? 1 : 0) }
    }

    public var pendingVerificationCount: Int {
        items.reduce(0) { $0 + ($1.isWaitingForMoleVerification ? 1 : 0) }
    }

    public var pendingVerificationBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            guard item.isWaitingForMoleVerification, let bytes = item.sizeBytes else { return partial }
            return partial + bytes
        }
    }

    public var readyBeforeVerificationCount: Int {
        items.reduce(0) { $0 + ($1.verificationStatus == .readyBeforeVerification && $1.isExecutable ? 1 : 0) }
    }

    public var readyBeforeVerificationBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            guard item.verificationStatus == .readyBeforeVerification, item.isExecutable, let bytes = item.sizeBytes else { return partial }
            return partial + bytes
        }
    }

    public var executableCount: Int {
        items.reduce(0) { $0 + ($1.isExecutable ? 1 : 0) }
    }

    public var executableMeasuredBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            guard item.isExecutable, let bytes = item.sizeBytes else { return partial }
            return partial + bytes
        }
    }

    public var totalMeasuredBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            guard !item.isCovered,
                  item.risk != .blocked,
                  item.verificationStatus != .unverifiedByMole,
                  let bytes = item.sizeBytes
            else {
                return partial
            }
            return partial + bytes
        }
    }

    public var hasUnmeasuredItems: Bool {
        items.contains { !$0.isCovered && $0.risk != .blocked && $0.verificationStatus != .unverifiedByMole && $0.isUnmeasured }
    }
}

public struct CleanSnapshotSection: Identifiable, Sendable, Codable, Equatable {
    public var id: String { title }
    public let title: String
    public let localizedTitle: String
    public let groups: [CleanSnapshotGroup]

    public init(title: String, localizedTitle: String, groups: [CleanSnapshotGroup]) {
        self.title = title
        self.localizedTitle = localizedTitle
        self.groups = groups
    }

    public var allPrimaryItems: [CleanPathItem] {
        groups.flatMap(\.items)
    }

    public var selectableItems: [CleanPathItem] {
        groups.flatMap(\.selectableItems)
    }

    public var totalPrimaryCount: Int {
        groups.reduce(0) { $0 + $1.items.count }
    }

    public var selectableCount: Int {
        groups.reduce(0) { $0 + $1.selectableCount }
    }

    public var blockedCount: Int {
        groups.reduce(0) { $0 + $1.blockedCount }
    }

    public var cautionCount: Int {
        groups.reduce(0) { $0 + $1.cautionCount }
    }

    public var unverifiedCount: Int {
        groups.reduce(0) { $0 + $1.unverifiedCount }
    }

    public var pendingVerificationCount: Int {
        groups.reduce(0) { $0 + $1.pendingVerificationCount }
    }

    public var pendingVerificationBytes: Int64 {
        groups.reduce(Int64(0)) { $0 + $1.pendingVerificationBytes }
    }

    public var readyBeforeVerificationCount: Int {
        groups.reduce(0) { $0 + $1.readyBeforeVerificationCount }
    }

    public var readyBeforeVerificationBytes: Int64 {
        groups.reduce(Int64(0)) { $0 + $1.readyBeforeVerificationBytes }
    }

    public var executableCount: Int {
        groups.reduce(0) { $0 + $1.executableCount }
    }

    public var executableMeasuredBytes: Int64 {
        groups.reduce(Int64(0)) { $0 + $1.executableMeasuredBytes }
    }

    public var coveredCount: Int {
        groups.reduce(0) { $0 + $1.coveredChildren.count }
    }

    public var totalMeasuredBytes: Int64 {
        groups.reduce(Int64(0)) { $0 + $1.totalMeasuredBytes }
    }
}

public struct CleanSnapshot: Sendable, Codable, Equatable {
    public let scannedAt: Date
    public let sourceFileMtime: Date?
    public let sections: [CleanSnapshotSection]
    public let allPrimaryItemsByID: [String: CleanPathItem]
    public let snapshotPathSet: Set<String>
    public let primaryPathSet: Set<String>
    public let coveredItemCount: Int
    public let rawSnapshotText: String

    private enum CodingKeys: String, CodingKey {
        case scannedAt
        case sourceFileMtime
        case sections
        case coveredPaths
        case coveredItemCount
        case rawSnapshotText
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let scannedAt = try container.decode(Date.self, forKey: .scannedAt)
        let sourceFileMtime = try container.decodeIfPresent(Date.self, forKey: .sourceFileMtime)
        let sections = try container.decode([CleanSnapshotSection].self, forKey: .sections)
        let coveredPaths = try container.decodeIfPresent(Set<String>.self, forKey: .coveredPaths) ?? []
        let coveredItemCount = try container.decodeIfPresent(Int.self, forKey: .coveredItemCount) ?? coveredPaths.count
        let rawSnapshotText = try container.decodeIfPresent(String.self, forKey: .rawSnapshotText) ?? ""
        self.init(
            scannedAt: scannedAt,
            sourceFileMtime: sourceFileMtime,
            sections: sections,
            coveredPaths: coveredPaths,
            coveredItemCount: coveredItemCount,
            rawSnapshotText: rawSnapshotText
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(scannedAt, forKey: .scannedAt)
        try container.encodeIfPresent(sourceFileMtime, forKey: .sourceFileMtime)
        try container.encode(sections, forKey: .sections)
        let coveredPaths = snapshotPathSet.subtracting(primaryPathSet)
        try container.encode(coveredPaths, forKey: .coveredPaths)
        try container.encode(coveredItemCount, forKey: .coveredItemCount)
        try container.encode(rawSnapshotText, forKey: .rawSnapshotText)
    }

    public init(
        scannedAt: Date = Date(),
        sourceFileMtime: Date? = nil,
        sections: [CleanSnapshotSection],
        coveredPaths: Set<String> = [],
        coveredItemCount: Int = 0,
        rawSnapshotText: String = ""
    ) {
        self.scannedAt = scannedAt
        self.sourceFileMtime = sourceFileMtime
        self.sections = sections
        var byID: [String: CleanPathItem] = [:]
        var primaryPaths = Set<String>()
        for section in sections {
            for group in section.groups {
                for item in group.items {
                    byID[item.id] = item
                    primaryPaths.insert(item.path)
                }
            }
        }
        self.allPrimaryItemsByID = byID
        self.primaryPathSet = primaryPaths
        self.snapshotPathSet = primaryPaths.union(coveredPaths)
        self.coveredItemCount = coveredItemCount
        self.rawSnapshotText = rawSnapshotText
    }

    public var totalPrimaryItemCount: Int {
        allPrimaryItemsByID.count
    }

    public var totalSelectableCount: Int {
        sections.reduce(0) { $0 + $1.selectableCount }
    }

    public var totalBlockedCount: Int {
        sections.reduce(0) { $0 + $1.blockedCount }
    }

    public var totalUnverifiedCount: Int {
        sections.reduce(0) { $0 + $1.unverifiedCount }
    }

    public var totalPendingVerificationCount: Int {
        sections.reduce(0) { $0 + $1.pendingVerificationCount }
    }

    public var totalPendingVerificationBytes: Int64 {
        sections.reduce(Int64(0)) { $0 + $1.pendingVerificationBytes }
    }

    public var totalReadyBeforeVerificationCount: Int {
        sections.reduce(0) { $0 + $1.readyBeforeVerificationCount }
    }

    public var totalReadyBeforeVerificationBytes: Int64 {
        sections.reduce(Int64(0)) { $0 + $1.readyBeforeVerificationBytes }
    }

    public var totalExecutableCount: Int {
        sections.reduce(0) { $0 + $1.executableCount }
    }

    public var totalExecutableMeasuredBytes: Int64 {
        sections.reduce(Int64(0)) { $0 + $1.executableMeasuredBytes }
    }

    public var totalMeasuredBytes: Int64 {
        sections.reduce(Int64(0)) { $0 + $1.totalMeasuredBytes }
    }

    /// Maps every primary item in the snapshot (preserving covered children and section/group structure).
    public func mappingItems(_ transform: (CleanPathItem) -> CleanPathItem) -> CleanSnapshot {
        let coveredPaths = snapshotPathSet.subtracting(primaryPathSet)
        let mappedSections = sections.map { section in
            CleanSnapshotSection(
                title: section.title,
                localizedTitle: section.localizedTitle,
                groups: section.groups.map { group in
                    CleanSnapshotGroup(
                        section: group.section,
                        groupKey: group.groupKey,
                        title: group.title,
                        subtitle: group.subtitle,
                        symbol: group.symbol,
                        items: group.items.map(transform),
                        coveredChildren: group.coveredChildren,
                        reconciledCategoryTitle: group.reconciledCategoryTitle
                    )
                }
            )
        }
        return CleanSnapshot(
            scannedAt: scannedAt,
            sourceFileMtime: sourceFileMtime,
            sections: mappedSections,
            coveredPaths: coveredPaths,
            coveredItemCount: coveredItemCount,
            rawSnapshotText: rawSnapshotText
        )
    }

    /// Builds a summary `CleanPreviewReport` derived from this snapshot so Overview and legacy
    /// stats cards stay 100% consistent with the per-item checklist without running `mo clean --dry-run`.
    public func toPreviewReport(notes: [String] = [], whitelistSummary: String? = nil) -> CleanPreviewReport {
        let reportSections = sections.map { section in
            CleanSection(
                title: section.title,
                items: section.groups.map { group in
                    let risk: RiskLevel
                    if group.cautionCount > 0 && group.cautionCount == group.selectableCount {
                        risk = .caution
                    } else if group.cautionCount > 0 {
                        risk = .review
                    } else {
                        risk = .safe
                    }
                    let sizeText = group.hasUnmeasuredItems && group.totalMeasuredBytes == 0
                        ? "大小未知"
                        : ByteSizeParser.formatDecimal(group.totalMeasuredBytes, includePlus: group.hasUnmeasuredItems)
                    return CleanCategoryItem(
                        section: section.title,
                        name: group.title,
                        itemCount: group.selectableCount,
                        sizeBytes: group.totalMeasuredBytes,
                        sizeText: sizeText,
                        wouldCleanOnly: group.hasUnmeasuredItems && group.totalMeasuredBytes == 0,
                        riskLevel: risk
                    )
                },
                nothingToClean: section.selectableCount == 0
            )
        }
        return CleanPreviewReport(
            sections: reportSections,
            notes: notes,
            whitelistSummary: whitelistSummary,
            summaryPotentialBytes: totalMeasuredBytes,
            summaryHasUnmeasured: sections.contains { sec in sec.groups.contains(where: \.hasUnmeasuredItems) },
            rawLog: rawSnapshotText
        )
    }

    public var isEmpty: Bool {
        allPrimaryItemsByID.isEmpty
    }

    /// Returns a new snapshot with successfully processed paths removed immediately.
    public func removing(processedPaths: Set<String>) -> CleanSnapshot {
        guard !processedPaths.isEmpty else { return self }
        var remainingCoveredCount = 0
        var remainingCoveredPaths = Set<String>()
        var nextSections: [CleanSnapshotSection] = []

        for section in sections {
            var nextGroups: [CleanSnapshotGroup] = []
            for group in section.groups {
                let remainingItems = group.items.filter { !processedPaths.contains($0.path) }
                let remainingCovered = group.coveredChildren.filter { child in
                    if processedPaths.contains(child.path) { return false }
                    if let ancestor = child.coveredBy, processedPaths.contains(ancestor) { return false }
                    return true
                }
                if !remainingItems.isEmpty {
                    remainingCoveredCount += remainingCovered.count
                    for c in remainingCovered { remainingCoveredPaths.insert(c.path) }
                    nextGroups.append(
                        CleanSnapshotGroup(
                            section: group.section,
                            groupKey: group.groupKey,
                            title: group.title,
                            subtitle: group.subtitle,
                            symbol: group.symbol,
                            items: remainingItems,
                            coveredChildren: remainingCovered,
                            reconciledCategoryTitle: group.reconciledCategoryTitle
                        )
                    )
                }
            }
            if !nextGroups.isEmpty {
                nextSections.append(
                    CleanSnapshotSection(
                        title: section.title,
                        localizedTitle: section.localizedTitle,
                        groups: nextGroups
                    )
                )
            }
        }

        return CleanSnapshot(
            scannedAt: scannedAt,
            sourceFileMtime: sourceFileMtime,
            sections: nextSections,
            coveredPaths: remainingCoveredPaths,
            coveredItemCount: remainingCoveredCount,
            rawSnapshotText: rawSnapshotText
        )
    }
}
