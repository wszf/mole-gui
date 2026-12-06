import Foundation

/// A single disk item marked for removal during the current Disk Analysis scan session.
public struct MarkedDiskItem: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let sizeBytes: Int64
    public let isDir: Bool
    public let scanStatus: ScanStatus
    public let markedAt: Date

    public init(
        path: String,
        name: String? = nil,
        sizeBytes: Int64,
        isDir: Bool,
        scanStatus: ScanStatus = .complete,
        markedAt: Date = Date()
    ) {
        let normalized = CleanPathValidator.standardizeAbsolute(path) ?? path
        self.path = normalized
        if let name, !name.isEmpty {
            self.name = name
        } else {
            self.name = URL(fileURLWithPath: normalized).lastPathComponent
        }
        self.sizeBytes = max(0, sizeBytes)
        self.isDir = isDir
        self.scanStatus = scanStatus
        self.markedAt = markedAt
    }

    public var sizeDisplay: String {
        scanStatus == .unavailable ? "无法测量" : ByteSizeParser.formatDecimal(sizeBytes)
    }

    public func displayPath(homeDirectory: String = NSHomeDirectory()) -> String {
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        if path == normHome { return "~" }
        if path.hasPrefix(normHome + "/") {
            return "~" + String(path.dropFirst(normHome.count))
        }
        return path
    }
}

/// Visual/logical mark status for a path in the current scan session.
public enum AnalyzeMarkState: Sendable, Equatable {
    case unmarked
    case markedDirectly
    case coveredByAncestor(ancestorPath: String)

    public var isMarked: Bool {
        self != .unmarked
    }
}

/// Result of attempting to toggle a mark on an `AnalyzeEntry`.
public enum AnalyzeMarkToggleOutcome: Sendable, Equatable {
    case marked(item: MarkedDiskItem, subsumedChildrenCount: Int)
    case unmarked(path: String)
    case refused(reason: String)
}

/// Session-scoped collection of marked disk items keyed by standardized absolute path.
/// Enforces:
/// - Aggregate tiles ("其他 N 项") and the current analysis root cannot be marked.
/// - Protected paths (per `AnalyzePathValidator`) cannot be marked.
/// - Marking a parent automatically subsumes any previously marked descendants so total bytes are never double-counted.
public struct AnalyzeMarkSession: Sendable, Equatable {
    public private(set) var itemsByPath: [String: MarkedDiskItem]

    public init(items: [MarkedDiskItem] = []) {
        var dict: [String: MarkedDiskItem] = [:]
        for item in items {
            dict[item.path] = item
        }
        self.itemsByPath = dict
    }

    /// Marked items ordered by descending size, then path ascending.
    public var items: [MarkedDiskItem] {
        itemsByPath.values.sorted { a, b in
            if a.sizeBytes != b.sizeBytes {
                return a.sizeBytes > b.sizeBytes
            }
            return a.path.localizedCaseInsensitiveCompare(b.path) == .orderedAscending
        }
    }

    public var count: Int {
        itemsByPath.count
    }

    public var isEmpty: Bool {
        itemsByPath.isEmpty
    }

    /// Combined non-overlapping bytes across all marked items (children subsumed by parents are already merged).
    public var totalBytes: Int64 {
        itemsByPath.values.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
    }

    public var hasPartialOrUnmeasuredItems: Bool {
        itemsByPath.values.contains { $0.scanStatus != .complete }
    }

    public var totalDisplay: String {
        ByteSizeParser.formatDecimal(totalBytes, includePlus: hasPartialOrUnmeasuredItems)
    }

    /// Returns whether `rawPath` is unmarked, directly marked, or already covered by a marked ancestor directory.
    public func markState(for rawPath: String) -> AnalyzeMarkState {
        guard let norm = CleanPathValidator.standardizeAbsolute(rawPath) else {
            return .unmarked
        }
        if itemsByPath[norm] != nil {
            return .markedDirectly
        }
        var current = (norm as NSString).deletingLastPathComponent
        while current.count > 1 {
            if itemsByPath[current] != nil {
                return .coveredByAncestor(ancestorPath: current)
            }
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }
        return .unmarked
    }

    public func isMarked(_ rawPath: String) -> Bool {
        markState(for: rawPath).isMarked
    }

    /// Checks whether `entry` is eligible to be marked (returns `nil` if allowed, or Chinese reason if refused).
    public func refusalReason(
        for entry: AnalyzeEntry,
        currentRootPath: String?,
        validator: AnalyzePathValidator
    ) -> String? {
        if entry.isAggregate {
            return "聚合项（「\(entry.name)」）包含多个小项目，无法直接标记删除，请切换至列表逐项标记"
        }
        guard let norm = CleanPathValidator.standardizeAbsolute(entry.path) else {
            return "该项目缺少有效绝对路径，无法标记删除"
        }
        if let root = currentRootPath,
           let normRoot = CleanPathValidator.standardizeAbsolute(root),
           norm == normRoot {
            return "当前分析根目录无法标记删除，请返回上级目录或标记其子项"
        }
        if entry.isExternalVolume || PathSafety.isExternalVolume(norm) {
            return "外接磁盘 /Volumes 严格只读，禁止标记或移至废纸篓"
        }
        if let validationReason = validator.validationFailureReason(for: norm) {
            return validationReason
        }
        return nil
    }

    /// Toggles mark state for `entry`:
    /// - If directly marked → unmarks it.
    /// - If covered by an already-marked ancestor → refuses with clear explanation (avoids double counting).
    /// - Otherwise validates via `refusalReason`; if allowed, removes any marked descendants and inserts this item.
    @discardableResult
    public mutating func toggle(
        entry: AnalyzeEntry,
        currentRootPath: String?,
        validator: AnalyzePathValidator,
        now: Date = Date()
    ) -> AnalyzeMarkToggleOutcome {
        if entry.isAggregate {
            return .refused(reason: "聚合项（「\(entry.name)」）包含多个小项目，无法直接标记删除，请切换至列表逐项标记")
        }
        guard let norm = CleanPathValidator.standardizeAbsolute(entry.path) else {
            return .refused(reason: "该项目缺少有效绝对路径，无法标记删除")
        }

        switch markState(for: norm) {
        case .markedDirectly:
            itemsByPath.removeValue(forKey: norm)
            return .unmarked(path: norm)
        case .coveredByAncestor(let ancestorPath):
            let ancestorName = URL(fileURLWithPath: ancestorPath).lastPathComponent
            return .refused(reason: "上级目录「\(ancestorName)」已标记删除，已包含该项目（请先取消上级标记再单独调整）")
        case .unmarked:
            if let reason = refusalReason(for: entry, currentRootPath: currentRootPath, validator: validator) {
                return .refused(reason: reason)
            }
            // Subsume any marked descendants so total size is combined with zero double counting.
            let prefix = norm + "/"
            let subsumedKeys = itemsByPath.keys.filter { $0.hasPrefix(prefix) }
            for key in subsumedKeys {
                itemsByPath.removeValue(forKey: key)
            }
            let item = MarkedDiskItem(
                path: norm,
                name: entry.name,
                sizeBytes: entry.size,
                isDir: entry.isDir,
                scanStatus: entry.scanStatus,
                markedAt: now
            )
            itemsByPath[norm] = item
            return .marked(item: item, subsumedChildrenCount: subsumedKeys.count)
        }
    }

    public mutating func unmark(path rawPath: String) {
        guard let norm = CleanPathValidator.standardizeAbsolute(rawPath) else { return }
        itemsByPath.removeValue(forKey: norm)
    }

    public mutating func clearAll() {
        itemsByPath.removeAll()
    }

    public mutating func removeProcessed(paths: Set<String>) {
        let normalizedProcessed = Set(paths.compactMap { CleanPathValidator.standardizeAbsolute($0) })
        guard !normalizedProcessed.isEmpty else { return }
        for key in Array(itemsByPath.keys) {
            if normalizedProcessed.contains(key) {
                itemsByPath.removeValue(forKey: key)
                continue
            }
            if normalizedProcessed.contains(where: { key.hasPrefix($0 + "/") }) {
                itemsByPath.removeValue(forKey: key)
            }
        }
    }

    /// Computes all cached `AnalyzeStore` keys (affected paths, their ancestors, descendants, and machine overview)
    /// that must be invalidated after trashing or restoring `affectedPaths`.
    public static func affectedCacheKeys(
        for affectedPaths: [String],
        existingCacheKeys: Set<String>,
        overviewKey: String = "__overview__"
    ) -> Set<String> {
        var toInvalidate = Set<String>()
        if existingCacheKeys.contains(overviewKey) {
            toInvalidate.insert(overviewKey)
        }
        let normalizedPaths = affectedPaths.compactMap { CleanPathValidator.standardizeAbsolute($0) }
        for path in normalizedPaths {
            // Invalidate the path itself and every ancestor up to "/"
            var current = path
            while !current.isEmpty {
                if existingCacheKeys.contains(current) {
                    toInvalidate.insert(current)
                }
                if current == "/" { break }
                let parent = (current as NSString).deletingLastPathComponent
                if parent == current { break }
                current = parent
            }
            // Also invalidate any cached descendant directory inside a trashed/restored directory
            let prefix = path + "/"
            for key in existingCacheKeys where key.hasPrefix(prefix) {
                toInvalidate.insert(key)
            }
        }
        return toInvalidate
    }
}
