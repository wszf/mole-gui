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

public enum CleanItemVerificationStatus: String, Sendable, Codable, Equatable, Hashable {
    /// Fast preview completed, awaiting authoritative background `mo clean --dry-run` confirmation.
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
    public let verificationStatus: CleanItemVerificationStatus
    public let verificationNote: String?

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

    /// Covered children, blocked items, and Mole-unverified items are never individually selectable.
    public var isSelectable: Bool {
        !isCovered && risk != .blocked && verificationStatus != .unverifiedByMole
    }

    /// True ONLY when the item is selectable AND has been authoritatively confirmed by Mole.
    public var isExecutable: Bool {
        isSelectable && verificationStatus == .verified
    }

    /// Fresh scans default-select only safe, measured, non-covered, non-unverified items.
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

    public var totalMeasuredBytes: Int64 {
        items.reduce(Int64(0)) { partial, item in
            guard item.isSelectable, let bytes = item.sizeBytes else {
                return partial
            }
            return partial + bytes
        }
    }

    public var hasUnmeasuredItems: Bool {
        items.contains { $0.isSelectable && $0.isUnmeasured }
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
