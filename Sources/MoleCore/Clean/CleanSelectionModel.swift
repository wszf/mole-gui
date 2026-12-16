import Foundation

/// Pure, unit-tested selection state machine for per-item & per-category cleanup selection.
/// Covers tri-state queries (`.none` / `.partial` / `.all`) at item, group, section, and global levels,
/// while strictly ignoring covered children and `.blocked` items.
public struct CleanSelectionModel: Sendable, Equatable {
    public private(set) var snapshot: CleanSnapshot
    public private(set) var selectedIDs: Set<String>

    public init(snapshot: CleanSnapshot, selectedIDs: Set<String>? = nil) {
        self.snapshot = snapshot
        if let explicit = selectedIDs {
            // Filter out any non-selectable IDs (covered or blocked) for invariant safety.
            self.selectedIDs = explicit.filter { id in
                snapshot.allPrimaryItemsByID[id]?.isSelectable == true
            }
        } else {
            // Default on fresh scan: select all safe measured items; caution & unmeasured default OFF.
            var defaults = Set<String>()
            for item in snapshot.allPrimaryItemsByID.values where item.isDefaultSelected {
                defaults.insert(item.id)
            }
            self.selectedIDs = defaults
        }
    }

    // MARK: - Item Queries

    public func isSelected(itemID: String) -> Bool {
        selectedIDs.contains(itemID)
    }

    // MARK: - Tri-State Queries

    public var globalState: CleanSelectionTriState {
        let selectable = snapshot.allPrimaryItemsByID.values.filter(\.isSelectable)
        return triState(for: selectable)
    }

    public func sectionState(sectionID: String) -> CleanSelectionTriState {
        guard let section = snapshot.sections.first(where: { $0.id == sectionID }) else {
            return .none
        }
        return triState(for: section.selectableItems)
    }

    public func groupState(groupID: String) -> CleanSelectionTriState {
        guard let group = findGroup(groupID) else { return .none }
        return triState(for: group.selectableItems)
    }

    private func triState(for selectableItems: [CleanPathItem]) -> CleanSelectionTriState {
        guard !selectableItems.isEmpty else { return .none }
        var selectedCount = 0
        for item in selectableItems where selectedIDs.contains(item.id) {
            selectedCount += 1
        }
        if selectedCount == 0 { return .none }
        if selectedCount == selectableItems.count { return .all }
        return .partial
    }

    // MARK: - Mutations

    public mutating func setItem(_ itemID: String, selected: Bool) {
        guard let item = snapshot.allPrimaryItemsByID[itemID], item.isSelectable else {
            selectedIDs.remove(itemID)
            return
        }
        if selected {
            selectedIDs.insert(itemID)
        } else {
            selectedIDs.remove(itemID)
        }
    }

    public mutating func toggleItem(_ itemID: String) {
        setItem(itemID, selected: !selectedIDs.contains(itemID))
    }

    public mutating func selectGroup(_ groupID: String) {
        guard let group = findGroup(groupID) else { return }
        for item in group.selectableItems {
            selectedIDs.insert(item.id)
        }
    }

    public mutating func deselectGroup(_ groupID: String) {
        guard let group = findGroup(groupID) else { return }
        for item in group.items {
            selectedIDs.remove(item.id)
        }
    }

    public mutating func toggleGroup(_ groupID: String) {
        if groupState(groupID: groupID) == .all {
            deselectGroup(groupID)
        } else {
            selectGroup(groupID)
        }
    }

    public mutating func selectSection(_ sectionID: String) {
        guard let section = snapshot.sections.first(where: { $0.id == sectionID }) else { return }
        for item in section.selectableItems {
            selectedIDs.insert(item.id)
        }
    }

    public mutating func deselectSection(_ sectionID: String) {
        guard let section = snapshot.sections.first(where: { $0.id == sectionID }) else { return }
        for item in section.allPrimaryItems {
            selectedIDs.remove(item.id)
        }
    }

    public mutating func toggleSection(_ sectionID: String) {
        if sectionState(sectionID: sectionID) == .all {
            deselectSection(sectionID)
        } else {
            selectSection(sectionID)
        }
    }

    public mutating func selectAll() {
        var next = Set<String>()
        for item in snapshot.allPrimaryItemsByID.values where item.isSelectable {
            next.insert(item.id)
        }
        selectedIDs = next
    }

    public mutating func selectNone() {
        selectedIDs.removeAll()
    }

    public mutating func toggleAll() {
        if globalState == .all {
            selectNone()
        } else {
            selectAll()
        }
    }

    public mutating func selectSafeDefaults() {
        var next = Set<String>()
        for item in snapshot.allPrimaryItemsByID.values where item.isDefaultSelected {
            next.insert(item.id)
        }
        selectedIDs = next
    }

    /// Removes processed paths from both the snapshot and current selection immediately after execution.
    public mutating func removeProcessed(paths: Set<String>) {
        guard !paths.isEmpty else { return }
        snapshot = snapshot.removing(processedPaths: paths)
        selectedIDs = selectedIDs.filter { id in
            !paths.contains(id) && snapshot.allPrimaryItemsByID[id]?.isSelectable == true
        }
    }

    /// Updates the underlying snapshot (e.g. when a new section streams in or when Mole verification
    /// completes), preserving existing user selections/deselections for items that were already
    /// selectable, auto-selecting newly arrived or newly unlocked (pending -> verified) safe default
    /// items, and unconditionally stripping any item that became non-selectable (blocked, pending, or unverified).
    public mutating func applyUpdatedSnapshot(_ newSnapshot: CleanSnapshot) {
        let previousSelectableIDs = Set(
            snapshot.allPrimaryItemsByID.values.filter(\.isSelectable).map(\.id)
        )
        let previousSelected = selectedIDs
        var nextSelected = Set<String>()
        for item in newSnapshot.allPrimaryItemsByID.values where item.isSelectable {
            if previousSelectableIDs.contains(item.id) {
                if previousSelected.contains(item.id) {
                    nextSelected.insert(item.id)
                }
            } else if item.isDefaultSelected {
                nextSelected.insert(item.id)
            }
        }
        self.snapshot = newSnapshot
        self.selectedIDs = nextSelected
    }

    // MARK: - Totals & Summaries

    /// Selected items (excluding covered children and blocked items).
    public var selectedItems: [CleanPathItem] {
        var result: [CleanPathItem] = []
        result.reserveCapacity(selectedIDs.count)
        for section in snapshot.sections {
            for group in section.groups {
                for item in group.items where item.isSelectable && selectedIDs.contains(item.id) {
                    result.append(item)
                }
            }
        }
        return result
    }

    /// Count of selected selectable items with measured size (or total selected selectable items).
    /// Covered children and blocked items are always excluded.
    public var selectedCount: Int {
        selectedIDs.reduce(0) { partial, id in
            guard let item = snapshot.allPrimaryItemsByID[id], item.isSelectable else { return partial }
            return partial + 1
        }
    }

    /// Count of selected items that have a known measured byte size.
    public var selectedMeasuredCount: Int {
        selectedIDs.reduce(0) { partial, id in
            guard let item = snapshot.allPrimaryItemsByID[id], item.isSelectable, item.sizeBytes != nil else { return partial }
            return partial + 1
        }
    }

    /// Sum of measured bytes across selected items (ignores covered children, blocked items, and unmeasured sizes).
    public var selectedBytes: Int64 {
        selectedIDs.reduce(Int64(0)) { partial, id in
            guard let item = snapshot.allPrimaryItemsByID[id],
                  item.isSelectable,
                  let bytes = item.sizeBytes
            else { return partial }
            return partial + bytes
        }
    }

    public var selectedHasUnmeasured: Bool {
        selectedIDs.contains { id in
            guard let item = snapshot.allPrimaryItemsByID[id], item.isSelectable else { return false }
            return item.sizeBytes == nil
        }
    }

    public var selectedCautionCount: Int {
        selectedIDs.reduce(0) { partial, id in
            guard let item = snapshot.allPrimaryItemsByID[id], item.isSelectable, item.risk == .caution else {
                return partial
            }
            return partial + 1
        }
    }

    public var unselectedSelectableCount: Int {
        max(0, snapshot.totalSelectableCount - selectedCount)
    }

    /// Count of currently selected items that are executable (`.verified`, or `.readyBeforeVerification` SAFE).
    public var executableSelectedCount: Int {
        selectedIDs.reduce(0) { partial, id in
            guard let item = snapshot.allPrimaryItemsByID[id], item.isExecutable else { return partial }
            return partial + 1
        }
    }

    /// True ONLY when every primary item in the snapshot is selected (and there are no blocked, pending, or unverified items left out),
    /// enabling the full-selection `mo clean` shortcut when permanent delete is chosen AND exact Mole parity is verified.
    public var isEntireSnapshotSelected: Bool {
        snapshot.totalPrimaryItemCount > 0
            && snapshot.totalBlockedCount == 0
            && snapshot.totalPendingVerificationCount == 0
            && snapshot.totalUnverifiedCount == 0
            && selectedCount == snapshot.totalPrimaryItemCount
    }

    public struct SelectionCounts: Sendable, Equatable {
        public let selectedCount: Int
        public let totalSelectable: Int
        public let selectedBytes: Int64
        public let totalBytes: Int64

        public init(selectedCount: Int, totalSelectable: Int, selectedBytes: Int64, totalBytes: Int64) {
            self.selectedCount = selectedCount
            self.totalSelectable = totalSelectable
            self.selectedBytes = selectedBytes
            self.totalBytes = totalBytes
        }
    }

    public func summary(forSection sectionID: String) -> SelectionCounts {
        guard let section = snapshot.sections.first(where: { $0.id == sectionID }) else {
            return SelectionCounts(selectedCount: 0, totalSelectable: 0, selectedBytes: 0, totalBytes: 0)
        }
        var selCount = 0
        var selBytes: Int64 = 0
        for item in section.selectableItems where selectedIDs.contains(item.id) {
            selCount += 1
            selBytes += item.sizeBytes ?? 0
        }
        return SelectionCounts(
            selectedCount: selCount,
            totalSelectable: section.selectableCount,
            selectedBytes: selBytes,
            totalBytes: section.totalMeasuredBytes
        )
    }

    public func summary(forGroup groupID: String) -> SelectionCounts {
        guard let group = findGroup(groupID) else {
            return SelectionCounts(selectedCount: 0, totalSelectable: 0, selectedBytes: 0, totalBytes: 0)
        }
        var selCount = 0
        var selBytes: Int64 = 0
        for item in group.selectableItems where selectedIDs.contains(item.id) {
            selCount += 1
            selBytes += item.sizeBytes ?? 0
        }
        return SelectionCounts(
            selectedCount: selCount,
            totalSelectable: group.selectableCount,
            selectedBytes: selBytes,
            totalBytes: group.totalMeasuredBytes
        )
    }

    public struct SectionConfirmationSummary: Sendable, Equatable {
        public let sectionTitle: String
        public let localizedTitle: String
        public let selectedCount: Int
        public let selectedBytes: Int64
        public let hasUnmeasured: Bool
    }

    public func sectionBreakdownForConfirmation() -> [SectionConfirmationSummary] {
        var result: [SectionConfirmationSummary] = []
        for section in snapshot.sections {
            var count = 0
            var bytes: Int64 = 0
            var unmeasured = false
            for item in section.selectableItems where selectedIDs.contains(item.id) {
                count += 1
                if let b = item.sizeBytes {
                    bytes += b
                } else {
                    unmeasured = true
                }
            }
            if count > 0 {
                result.append(
                    SectionConfirmationSummary(
                        sectionTitle: section.title,
                        localizedTitle: section.localizedTitle,
                        selectedCount: count,
                        selectedBytes: bytes,
                        hasUnmeasured: unmeasured
                    )
                )
            }
        }
        return result
    }

    public func largestSelectedItems(limit: Int = 8) -> [CleanPathItem] {
        selectedItems
            .sorted { a, b in
                let sa = a.sizeBytes ?? -1
                let sb = b.sizeBytes ?? -1
                if sa != sb { return sa > sb }
                return a.displayPath.localizedCaseInsensitiveCompare(b.displayPath) == .orderedAscending
            }
            .prefix(max(0, limit))
            .map { $0 }
    }

    // MARK: - Helpers

    private func findGroup(_ groupID: String) -> CleanSnapshotGroup? {
        for section in snapshot.sections {
            if let group = section.groups.first(where: { $0.id == groupID }) {
                return group
            }
        }
        return nil
    }
}
