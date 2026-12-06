import CoreGraphics
import Foundation

// MARK: - Breadcrumbs & Middle-Collapse (Stage p15)

public struct AnalyzeBreadcrumb: Identifiable, Sendable, Equatable, Hashable {
    public let id: String
    public let title: String
    /// `nil` represents the machine overview (`全盘概览`).
    public let path: String?

    public init(title: String, path: String?) {
        self.id = path ?? "__overview__"
        self.title = title
        self.path = path
    }
}

public struct AnalyzeBreadcrumbCollapseResult: Sendable, Equatable {
    public let root: AnalyzeBreadcrumb?
    public let hidden: [AnalyzeBreadcrumb]
    public let tail: [AnalyzeBreadcrumb]

    public init(root: AnalyzeBreadcrumb?, hidden: [AnalyzeBreadcrumb], tail: [AnalyzeBreadcrumb]) {
        self.root = root
        self.hidden = hidden
        self.tail = tail
    }

    public var hasHidden: Bool {
        !hidden.isEmpty
    }
}

public enum AnalyzeBreadcrumbBuilder {
    /// Builds a complete filesystem breadcrumb trail for `currentPath`.
    /// - `nil` -> `[全盘概览]`
    /// - Paths under `homeDirectory` -> `[全盘概览, ~, seg1, seg2, ...]`
    /// - Other paths (e.g. `/Applications/...` or `/Volumes/...`) -> `[全盘概览, /, seg1, seg2, ...]`
    public static func buildTrail(
        for currentPath: String?,
        homeDirectory: String = NSHomeDirectory()
    ) -> [AnalyzeBreadcrumb] {
        let overview = AnalyzeBreadcrumb(title: "全盘概览", path: nil)
        guard let raw = currentPath, !raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return [overview]
        }

        let norm = NativeDiskScanTree.normalizePath(raw)
        let normHome = NativeDiskScanTree.normalizePath(homeDirectory)

        if norm == "/" {
            return [overview, AnalyzeBreadcrumb(title: "/", path: "/")]
        }

        var crumbs: [AnalyzeBreadcrumb] = [overview]

        if norm == normHome {
            crumbs.append(AnalyzeBreadcrumb(title: "~", path: normHome))
            return crumbs
        }

        if normHome != "/", norm.hasPrefix(normHome + "/") {
            crumbs.append(AnalyzeBreadcrumb(title: "~", path: normHome))
            let relative = String(norm.dropFirst(normHome.count + 1))
            var running = normHome
            for part in relative.split(separator: "/") {
                let name = String(part)
                running = running + "/" + name
                crumbs.append(AnalyzeBreadcrumb(title: name, path: running))
            }
            return crumbs
        }

        crumbs.append(AnalyzeBreadcrumb(title: "/", path: "/"))
        var running = ""
        for part in norm.split(separator: "/") {
            let name = String(part)
            running += "/" + name
            crumbs.append(AnalyzeBreadcrumb(title: name, path: running))
        }
        return crumbs
    }

    /// Computes the parent target for `Alt+↑` navigation matching the breadcrumb trail.
    /// Returns `nil` to navigate back to Overview when at a root directory, or `.none` (`shouldNavigate = false`)
    /// when already at Overview.
    public static func parentTarget(
        for currentPath: String?,
        homeDirectory: String = NSHomeDirectory()
    ) -> (canAscend: Bool, targetPath: String?) {
        let trail = buildTrail(for: currentPath, homeDirectory: homeDirectory)
        guard trail.count >= 2 else {
            return (false, nil)
        }
        return (true, trail[trail.count - 2].path)
    }

    /// Middle-collapses deep breadcrumb trails into `root + […] + nearest trailing ancestors`
    /// while preserving full reachability via the overflow menu.
    /// Inspired by DiskTree's `collapseBreadcrumbs`.
    public static func collapse(
        crumbs: [AnalyzeBreadcrumb],
        availableWidth: CGFloat
    ) -> AnalyzeBreadcrumbCollapseResult {
        guard let first = crumbs.first else {
            return AnalyzeBreadcrumbCollapseResult(root: nil, hidden: [], tail: [])
        }
        let safeWidth = availableWidth.isFinite ? max(120, availableWidth) : 480

        func estimatedWidth(_ crumb: AnalyzeBreadcrumb) -> CGFloat {
            var textWidth: CGFloat = 0
            for scalar in crumb.title.unicodeScalars {
                textWidth += scalar.value > 255 ? 12.5 : 7.4
            }
            return min(156, textWidth) + 20
        }

        let separatorWidth: CGFloat = 14
        let total = crumbs.reduce(CGFloat(0)) { $0 + estimatedWidth($1) }
            + CGFloat(max(0, crumbs.count - 1)) * separatorWidth

        if crumbs.count < 3 || total <= safeWidth {
            return AnalyzeBreadcrumbCollapseResult(
                root: first,
                hidden: [],
                tail: Array(crumbs.dropFirst())
            )
        }

        // Always keep `root` (index 0) and the active leaf (`crumbs.last`), plus overflow button (~44pt).
        let overflowButtonWidth: CGFloat = 44
        var start = crumbs.count - 1
        var used = estimatedWidth(first)
            + separatorWidth
            + overflowButtonWidth
            + separatorWidth
            + estimatedWidth(crumbs[start])

        // Keep as many nearest ancestors before the leaf as fit without hiding a single trivial segment
        // unless necessary; loop down to index 2 so hidden has >= 1 element.
        while start > 2 {
            let candidateWidth = estimatedWidth(crumbs[start - 1]) + separatorWidth
            if used + candidateWidth <= safeWidth {
                start -= 1
                used += candidateWidth
            } else {
                break
            }
        }

        return AnalyzeBreadcrumbCollapseResult(
            root: first,
            hidden: Array(crumbs[1 ..< start]),
            tail: Array(crumbs[start...])
        )
    }
}

// MARK: - Treemap Camera (Zoom & Pan, Stage p15)

public struct TreemapCameraState: Sendable, Equatable {
    public static let minScale: CGFloat = 1.0
    public static let maxScale: CGFloat = 8.0
    public static let zoomStepFactor: CGFloat = 1.5

    public var scale: CGFloat
    public var offset: CGSize

    public init(scale: CGFloat = 1.0, offset: CGSize = .zero) {
        self.scale = scale.isFinite ? min(max(scale, Self.minScale), Self.maxScale) : Self.minScale
        if self.scale <= Self.minScale + 0.001 {
            self.scale = Self.minScale
            self.offset = .zero
        } else {
            self.offset = CGSize(
                width: offset.width.isFinite ? offset.width : 0,
                height: offset.height.isFinite ? offset.height : 0
            )
        }
    }

    public var isZoomed: Bool {
        scale > Self.minScale + 0.005
    }

    public var percentageText: String {
        "\(Int((scale * 100).rounded()))%"
    }

    public mutating func reset() {
        scale = Self.minScale
        offset = .zero
    }

    public mutating func zoomIn(in viewportSize: CGSize) {
        zoom(to: scale * Self.zoomStepFactor, in: viewportSize)
    }

    public mutating func zoomOut(in viewportSize: CGSize) {
        zoom(to: scale / Self.zoomStepFactor, in: viewportSize)
    }

    /// Zooms to `targetScale` around an optional anchor point in viewport coordinates (defaults to center),
    /// clamping offset so the treemap always fills the viewport without exposing empty margins.
    public mutating func zoom(
        to targetScale: CGFloat,
        anchor: CGPoint? = nil,
        in viewportSize: CGSize
    ) {
        let clampedScale: CGFloat = targetScale.isFinite
            ? min(max(targetScale, Self.minScale), Self.maxScale)
            : Self.minScale

        if clampedScale <= Self.minScale + 0.01 {
            reset()
            return
        }

        let oldScale = max(Self.minScale, scale)
        let ratio = clampedScale / oldScale

        var nextOffset = CGSize(
            width: offset.width * ratio,
            height: offset.height * ratio
        )

        if let anchor,
           viewportSize.width.isFinite, viewportSize.height.isFinite,
           viewportSize.width > 1, viewportSize.height > 1,
           anchor.x.isFinite, anchor.y.isFinite {
            let cx = viewportSize.width / 2
            let cy = viewportSize.height / 2
            let dxFromCenter = anchor.x - cx
            let dyFromCenter = anchor.y - cy
            nextOffset.width += dxFromCenter * (1 - ratio)
            nextOffset.height += dyFromCenter * (1 - ratio)
        }

        scale = clampedScale
        offset = Self.clampedOffset(nextOffset, scale: clampedScale, viewportSize: viewportSize)
    }

    public mutating func pan(by delta: CGSize, in viewportSize: CGSize) {
        guard isZoomed else {
            offset = .zero
            return
        }
        let dx = delta.width.isFinite ? delta.width : 0
        let dy = delta.height.isFinite ? delta.height : 0
        let proposed = CGSize(width: offset.width + dx, height: offset.height + dy)
        offset = Self.clampedOffset(proposed, scale: scale, viewportSize: viewportSize)
    }

    public func clamped(in viewportSize: CGSize) -> TreemapCameraState {
        var copy = self
        if copy.scale <= Self.minScale + 0.005 {
            copy.reset()
        } else {
            copy.offset = Self.clampedOffset(copy.offset, scale: copy.scale, viewportSize: viewportSize)
        }
        return copy
    }

    public static func clampedOffset(
        _ proposed: CGSize,
        scale: CGFloat,
        viewportSize: CGSize
    ) -> CGSize {
        guard scale.isFinite, scale > Self.minScale + 0.001,
              viewportSize.width.isFinite, viewportSize.height.isFinite,
              viewportSize.width > 0, viewportSize.height > 0
        else {
            return .zero
        }
        let maxX = max(0, (scale - 1.0) * viewportSize.width / 2.0)
        let maxY = max(0, (scale - 1.0) * viewportSize.height / 2.0)
        let wx = proposed.width.isFinite ? min(max(proposed.width, -maxX), maxX) : 0
        let hy = proposed.height.isFinite ? min(max(proposed.height, -maxY), maxY) : 0
        return CGSize(width: wx, height: hy)
    }
}

// MARK: - Navigation Direction & Keyboard Selection (Stage p15)

public enum AnalyzeNavigationDirection: Sendable, Equatable {
    case none
    case drillDown
    case ascend
    case jump
}

public enum AnalyzeArrowDirection: Sendable, Equatable {
    case up
    case down
    case left
    case right
}

public enum AnalyzeKeyboardSelectionNavigator {
    /// Moves selection linearly through list entries.
    public static func moveInList(
        currentID: String?,
        direction: AnalyzeArrowDirection,
        entries: [AnalyzeEntry]
    ) -> AnalyzeEntry? {
        guard !entries.isEmpty else { return nil }
        guard let currentID, let idx = entries.firstIndex(where: { $0.id == currentID }) else {
            switch direction {
            case .up, .left:
                return entries.last
            case .down, .right:
                return entries.first
            }
        }
        switch direction {
        case .up, .left:
            return entries[max(0, idx - 1)]
        case .down, .right:
            return entries[min(entries.count - 1, idx + 1)]
        }
    }

    /// Moves selection spatially across 2D treemap tiles, falling back to layout order
    /// so arrow keys remain predictable even along treemap edges.
    public static func moveInTreemap(
        currentID: String?,
        direction: AnalyzeArrowDirection,
        tiles: [TreemapTile]
    ) -> AnalyzeEntry? {
        guard !tiles.isEmpty else { return nil }
        guard let currentID, let currentIdx = tiles.firstIndex(where: { $0.id == currentID }) else {
            return tiles.first?.entry
        }

        let origin = tiles[currentIdx].rect
        let ox = origin.midX
        let oy = origin.midY

        var bestTile: TreemapTile?
        var bestScore = Double.infinity

        for (idx, tile) in tiles.enumerated() where idx != currentIdx {
            let r = tile.rect
            let dx = Double(r.midX - ox)
            let dy = Double(r.midY - oy)

            let primary: Double
            let secondary: Double
            let overlapsPerpendicular: Bool

            switch direction {
            case .right:
                guard dx > 1.0 else { continue }
                primary = dx
                secondary = abs(dy)
                overlapsPerpendicular = r.minY < origin.maxY && r.maxY > origin.minY
            case .left:
                guard dx < -1.0 else { continue }
                primary = -dx
                secondary = abs(dy)
                overlapsPerpendicular = r.minY < origin.maxY && r.maxY > origin.minY
            case .down:
                guard dy > 1.0 else { continue }
                primary = dy
                secondary = abs(dx)
                overlapsPerpendicular = r.minX < origin.maxX && r.maxX > origin.minX
            case .up:
                guard dy < -1.0 else { continue }
                primary = -dy
                secondary = abs(dx)
                overlapsPerpendicular = r.minX < origin.maxX && r.maxX > origin.minX
            }

            // Strongly prefer tiles sharing the perpendicular band (true visual neighbors).
            let penalty = overlapsPerpendicular ? secondary * 0.45 : (secondary * 2.5 + 120.0)
            let score = primary + penalty
            if score < bestScore {
                bestScore = score
                bestTile = tile
            }
        }

        if let bestTile {
            return bestTile.entry
        }

        // Deterministic edge fallback: step in layout order
        switch direction {
        case .right, .down:
            return tiles[min(tiles.count - 1, currentIdx + 1)].entry
        case .left, .up:
            return tiles[max(0, currentIdx - 1)].entry
        }
    }
}

// MARK: - List 80-Item Paging & Directory-Wide Filter (Stage p15)

public struct AnalyzeListPage: Sendable, Equatable {
    public let entries: [AnalyzeEntry]
    public let pageIndex: Int
    public let pageSize: Int
    public let totalMatchingCount: Int
    public let totalUnfilteredCount: Int
    public let totalPages: Int
    public let startIndex: Int
    public let endIndex: Int
    public let filterQuery: String
    public let categoryFilter: DiskItemCategory?

    public init(
        entries: [AnalyzeEntry],
        pageIndex: Int,
        pageSize: Int,
        totalMatchingCount: Int,
        totalUnfilteredCount: Int,
        totalPages: Int,
        startIndex: Int,
        endIndex: Int,
        filterQuery: String,
        categoryFilter: DiskItemCategory? = nil
    ) {
        self.entries = entries
        self.pageIndex = pageIndex
        self.pageSize = pageSize
        self.totalMatchingCount = totalMatchingCount
        self.totalUnfilteredCount = totalUnfilteredCount
        self.totalPages = totalPages
        self.startIndex = startIndex
        self.endIndex = endIndex
        self.filterQuery = filterQuery
        self.categoryFilter = categoryFilter
    }

    public var isFiltered: Bool {
        !filterQuery.isEmpty || categoryFilter != nil
    }

    public var canGoPrevious: Bool {
        pageIndex > 0
    }

    public var canGoNext: Bool {
        pageIndex + 1 < totalPages
    }

    public var displayRangeText: String {
        guard totalMatchingCount > 0, startIndex < endIndex else { return "0" }
        return "\(startIndex + 1)–\(endIndex)"
    }
}

public enum AnalyzeListPagination {
    public static let defaultPageSize: Int = 80

    /// Filters across the entire directory entry list (by optional text query and/or category filter)
    /// and slices into 80-item pages.
    public static func paginate(
        entries: [AnalyzeEntry],
        filterQuery: String,
        pageIndex: Int,
        pageSize: Int = defaultPageSize,
        categoryFilter: DiskItemCategory? = nil
    ) -> AnalyzeListPage {
        let safePageSize = max(1, pageSize)
        let trimmed = filterQuery.trimmingCharacters(in: .whitespacesAndNewlines)

        let unfilteredRealCount = entries.filter { !$0.isAggregate }.count
        let filtered: [AnalyzeEntry]
        if trimmed.isEmpty && categoryFilter == nil {
            filtered = entries
        } else {
            filtered = entries.filter { entry in
                guard !entry.isAggregate else { return false }
                if let categoryFilter, entry.resolvedCategory != categoryFilter {
                    return false
                }
                if !trimmed.isEmpty {
                    return entry.name.range(of: trimmed, options: [.caseInsensitive, .diacriticInsensitive]) != nil
                }
                return true
            }
        }

        let totalMatching = filtered.count
        let totalPages = max(1, (totalMatching + safePageSize - 1) / safePageSize)
        let safePage = min(max(0, pageIndex), totalPages - 1)
        let start = safePage * safePageSize
        let end = min(totalMatching, start + safePageSize)
        let slice = start < end ? Array(filtered[start ..< end]) : []

        return AnalyzeListPage(
            entries: slice,
            pageIndex: safePage,
            pageSize: safePageSize,
            totalMatchingCount: totalMatching,
            totalUnfilteredCount: unfilteredRealCount > 0 ? unfilteredRealCount : entries.count,
            totalPages: totalPages,
            startIndex: start,
            endIndex: end,
            filterQuery: trimmed,
            categoryFilter: categoryFilter
        )
    }
}

// MARK: - Last Directory Persistence (Stage p15)

public struct AnalyzeLastDirectoryStore: Sendable {
    public static let defaultsKey = "MoleGUI.analyze.lastDirectory"
    public static let overviewSentinel = "__overview__"

    private let suiteName: String?

    public init(suiteName: String? = nil) {
        self.suiteName = suiteName
    }

    private func defaults() -> UserDefaults {
        if let suiteName, let suite = UserDefaults(suiteName: suiteName) {
            return suite
        }
        return UserDefaults.standard
    }

    /// Saves the last browsed directory path (`nil` records machine overview).
    public func save(_ path: String?) {
        let ud = defaults()
        if let path, !path.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let norm = NativeDiskScanTree.normalizePath(path)
            ud.set(norm, forKey: Self.defaultsKey)
        } else {
            ud.set(Self.overviewSentinel, forKey: Self.defaultsKey)
        }
    }

    /// Loads the saved directory if it still exists and is a readable directory;
    /// returns `nil` (machine overview) if unset, overview sentinel, or missing/deleted on disk.
    public func loadValidDirectory(
        directoryExists: (String) -> Bool = { path in
            var isDir: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
        }
    ) -> String? {
        let ud = defaults()
        guard let raw = ud.string(forKey: Self.defaultsKey), !raw.isEmpty else {
            return nil
        }
        if raw == Self.overviewSentinel {
            return nil
        }
        let norm = NativeDiskScanTree.normalizePath(raw)
        guard directoryExists(norm) else {
            ud.removeObject(forKey: Self.defaultsKey)
            return nil
        }
        return norm
    }

    public func clear() {
        defaults().removeObject(forKey: Self.defaultsKey)
    }
}
