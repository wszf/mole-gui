import AppKit
import MoleCore
import SwiftUI

// MARK: - Tri-State Checkbox

struct CleanTriStateCheckbox: View {
    @Environment(\.colorScheme) private var colorScheme
    let state: CleanSelectionTriState
    var isBlocked: Bool = false
    var accessibilityTitle: String
    let action: () -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        Button {
            if !isBlocked {
                action()
            }
        } label: {
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(backgroundStyle(palette: palette))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(borderColor(palette: palette), lineWidth: 1.2)
                    )
                    .frame(width: 19, height: 19)

                if isBlocked {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.textMuted)
                } else if state == .all {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                } else if state == .partial {
                    Image(systemName: "minus")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .disabled(isBlocked)
        .accessibilityLabel(accessibilityTitle)
        .accessibilityValue(accessibilityValueText)
    }

    private func backgroundStyle(palette: MolePalette) -> AnyShapeStyle {
        if isBlocked {
            return AnyShapeStyle(palette.bgSubtleSurface.opacity(0.6))
        }
        switch state {
        case .all, .partial:
            return AnyShapeStyle(
                LinearGradient(
                    colors: [palette.accentStart, palette.accentEnd],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
        case .none:
            return AnyShapeStyle(palette.bgSubtleSurface)
        }
    }

    private func borderColor(palette: MolePalette) -> Color {
        if isBlocked {
            return palette.cardBorder
        }
        switch state {
        case .all, .partial:
            return palette.accentCyan.opacity(0.55)
        case .none:
            return palette.textMuted.opacity(0.45)
        }
    }

    private var accessibilityValueText: String {
        if isBlocked { return "已保护不可选" }
        switch state {
        case .all: return "已全选"
        case .partial: return "部分已选"
        case .none: return "未选中"
        }
    }
}

// MARK: - Top Selection Toolbar

struct CleanSelectionToolbar: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var store: CleanStore

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let globalState = store.selectionModel?.globalState ?? .none

        GlassCard(padding: 12, cornerRadius: 14) {
            HStack(spacing: 12) {
                // Global tri-state select-all control
                HStack(spacing: 8) {
                    CleanTriStateCheckbox(
                        state: globalState,
                        isBlocked: store.isShowingStaleCache,
                        accessibilityTitle: globalState == .all ? "取消全选所有清理项" : "全选所有可清理项"
                    ) {
                        store.toggleGlobalSelection()
                    }
                    Button {
                        store.toggleGlobalSelection()
                    } label: {
                        Text(globalState == .all ? "取消全选" : "全选")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(store.isShowingStaleCache ? palette.textMuted : palette.textPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(store.isShowingStaleCache)
                }

                Divider()
                    .frame(height: 18)
                    .overlay(palette.cardBorder)

                // Search input
                HStack(spacing: 7) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(palette.textMuted)
                    MoleTextField(
                        placeholder: "搜索路径、文件名或应用名称…",
                        text: $store.searchQuery,
                        font: .system(size: 12.5)
                    )
                    if !store.searchQuery.isEmpty {
                        Button {
                            store.searchQuery = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("清除搜索")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 9, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                        )
                )
                .frame(minWidth: 180, maxWidth: .infinity)

                // Sort segmented control
                MoleSegmentedPicker(
                    options: CleanSortOrder.allCases,
                    selection: $store.sortOrder,
                    label: \.displayName
                )

                // Filter: selected only
                MoleToggleChip(title: "只看已勾选", isOn: $store.showSelectedOnly)

                // Expand / Collapse all
                Button {
                    store.toggleExpandCollapseAll()
                } label: {
                    Label(
                        store.allSectionsExpanded ? "收起全部" : "展开全部",
                        systemImage: store.allSectionsExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical"
                    )
                    .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(SecondaryGlassButtonStyle())
            }
        }
    }
}

// MARK: - Section Card with Tri-State Checkbox

struct CleanSelectionSectionCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let filteredSection: FilteredCleanSection
    @Bindable var store: CleanStore

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let section = filteredSection.section
        let isExpanded = store.expandedSectionIDs.contains(section.id) || !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let triState = store.selectionModel?.sectionState(sectionID: section.id) ?? .none
        let counts = store.selectionModel?.summary(forSection: section.id)
            ?? CleanSelectionModel.SelectionCounts(selectedCount: 0, totalSelectable: section.selectableCount, selectedBytes: 0, totalBytes: section.totalMeasuredBytes)

        GlassCard(padding: 16, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    CleanTriStateCheckbox(
                        state: triState,
                        isBlocked: section.selectableCount == 0 || store.isShowingStaleCache,
                        accessibilityTitle: "全选分类 \(section.localizedTitle)"
                    ) {
                        store.toggleSectionSelection(section.id)
                    }

                    // Clicking section title area toggles expansion
                    Button {
                        store.toggleSectionExpanded(section.id)
                    } label: {
                        HStack(spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 8) {
                                    Text(section.localizedTitle)
                                        .font(.system(size: 15.5, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                    let activePillCount =
                                        (!store.isShowingStaleCache && section.readyBeforeVerificationCount > 0 ? 1 : 0)
                                        + (!store.isShowingStaleCache && section.pendingVerificationCount > 0 ? 1 : 0)
                                        + (section.cautionCount > 0 ? 1 : 0)
                                        + (section.unverifiedCount > 0 ? 1 : 0)
                                    if section.localizedTitle != section.title && activePillCount < 2 {
                                        Text(section.title)
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textMuted)
                                            .lineLimit(1)
                                    }
                                    if !store.isShowingStaleCache && section.readyBeforeVerificationCount > 0 {
                                        HStack(spacing: 3) {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 9.5))
                                            Text("可立即清理 \(section.readyBeforeVerificationCount)")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(palette.safe)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(palette.safe.opacity(colorScheme == .dark ? 0.16 : 0.12))
                                        )
                                    }
                                    if !store.isShowingStaleCache && section.pendingVerificationCount > 0 {
                                        HStack(spacing: 3) {
                                            Image(systemName: "lock.fill")
                                                .font(.system(size: 9))
                                            Text("\(section.pendingVerificationCount) 项待核验")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(palette.review)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(palette.review.opacity(colorScheme == .dark ? 0.16 : 0.12))
                                        )
                                        .help("\(section.pendingVerificationCount) 项等待 Mole 后台核验")
                                    }
                                    if section.cautionCount > 0 {
                                        HStack(spacing: 3) {
                                            Image(systemName: "exclamationmark.triangle.fill")
                                                .font(.system(size: 9.5))
                                            Text("\(section.cautionCount) 项谨慎")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(palette.review)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(palette.review.opacity(colorScheme == .dark ? 0.16 : 0.14))
                                        )
                                    }
                                    if section.unverifiedCount > 0 {
                                        HStack(spacing: 3) {
                                            Image(systemName: "lock.shield.fill")
                                                .font(.system(size: 9.5))
                                            Text("\(section.unverifiedCount) 项未核验")
                                                .font(.system(size: 10.5, weight: .semibold))
                                                .monospacedDigit()
                                                .lineLimit(1)
                                        }
                                        .fixedSize(horizontal: true, vertical: false)
                                        .foregroundStyle(palette.textSecondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(palette.bgSubtleSurface)
                                        )
                                    }
                                }
                                Text("\(filteredSection.groups.count) 个分组 · 共 \(section.totalPrimaryCount) 项")
                                    .font(.system(size: 11.5))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textSecondary)
                            }

                            Spacer(minLength: 8)

                            // Live selected count & size summary
                            Text("已选 \(counts.selectedCount) / \(counts.totalSelectable) 项 · \(ByteSizeParser.formatDecimal(counts.selectedBytes))")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(counts.selectedCount > 0 ? palette.accentCyan : palette.textSecondary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(
                                            counts.selectedCount > 0
                                                ? palette.accentCyan.opacity(colorScheme == .dark ? 0.16 : 0.12)
                                                : palette.bgSubtleSurface
                                        )
                                )

                            Text(ByteSizeParser.formatDecimal(counts.totalBytes))
                                .font(.system(size: 14.5, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(palette.textPrimary)
                                .frame(minWidth: 74, alignment: .trailing)

                            Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                                .font(.system(size: 11.5, weight: .bold))
                                .foregroundStyle(palette.textSecondary)
                                .frame(width: 16)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }

                if isExpanded {
                    Divider().overlay(palette.cardBorder)

                    LazyVStack(spacing: 8) {
                        ForEach(filteredSection.groups) { filteredGroup in
                            CleanSelectionGroupRow(filteredGroup: filteredGroup, store: store)
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Subcategory Group Row with Lazy Item List

struct CleanSelectionGroupRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let filteredGroup: FilteredCleanGroup
    @Bindable var store: CleanStore

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let group = filteredGroup.group
        let isSearching = !store.searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isExpanded = store.expandedGroupIDs.contains(group.id) || isSearching
        let triState = store.selectionModel?.groupState(groupID: group.id) ?? .none
        let counts = store.selectionModel?.summary(forGroup: group.id)
            ?? CleanSelectionModel.SelectionCounts(selectedCount: 0, totalSelectable: group.selectableCount, selectedBytes: 0, totalBytes: group.totalMeasuredBytes)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                CleanTriStateCheckbox(
                    state: triState,
                    isBlocked: group.selectableCount == 0 || store.isShowingStaleCache,
                    accessibilityTitle: "勾选分组 \(group.title)"
                ) {
                    store.toggleGroupSelection(group.id)
                }

                Button {
                    store.toggleGroupExpanded(group.id)
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: group.symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.accentCyan)
                            .frame(width: 24, height: 24)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(palette.accentEnd.opacity(colorScheme == .dark ? 0.22 : 0.12))
                            )

                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 6) {
                                Text(group.title)
                                    .font(.system(size: 13.5, weight: .semibold))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(1)
                                if let sub = group.subtitle, sub != group.title {
                                    Text(sub)
                                        .font(.system(size: 11))
                                        .foregroundStyle(palette.textMuted)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                if !store.isShowingStaleCache && group.readyBeforeVerificationCount > 0 {
                                    HStack(spacing: 3) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 8.5))
                                        Text(
                                            group.pendingVerificationCount > 0
                                                ? "可立即清理 \(group.readyBeforeVerificationCount)"
                                                : "可立即清理"
                                        )
                                        .font(.system(size: 10, weight: .semibold))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(palette.safe)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(palette.safe.opacity(colorScheme == .dark ? 0.16 : 0.12))
                                    )
                                }
                                if !store.isShowingStaleCache && group.pendingVerificationCount > 0 {
                                    HStack(spacing: 3) {
                                        Image(systemName: "lock.fill")
                                            .font(.system(size: 8.5))
                                        Text(
                                            group.readyBeforeVerificationCount > 0
                                                ? "\(group.pendingVerificationCount) 项待核验"
                                                : "等待 Mole 核验"
                                        )
                                        .font(.system(size: 10, weight: .semibold))
                                        .monospacedDigit()
                                        .lineLimit(1)
                                    }
                                    .fixedSize(horizontal: true, vertical: false)
                                    .foregroundStyle(palette.review)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1.5)
                                    .background(
                                        Capsule(style: .continuous)
                                            .fill(palette.review.opacity(colorScheme == .dark ? 0.16 : 0.12))
                                    )
                                }
                                if group.cautionCount > 0 {
                                    Text("含谨慎项")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.review)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(palette.review.opacity(0.15))
                                        )
                                }
                                if group.unverifiedCount > 0 {
                                    Text("\(group.unverifiedCount) 项未核验")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(palette.textSecondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(
                                            Capsule(style: .continuous)
                                                .fill(palette.bgSubtleSurface)
                                        )
                                }
                            }
                        }

                        Spacer(minLength: 8)

                        Text("\(counts.selectedCount) / \(counts.totalSelectable) 项")
                            .font(.system(size: 11.5, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(counts.selectedCount > 0 ? palette.textPrimary : palette.textMuted)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(Capsule(style: .continuous).fill(palette.bgCard.opacity(0.85)))

                        Text(ByteSizeParser.formatDecimal(counts.selectedBytes > 0 ? counts.selectedBytes : counts.totalBytes))
                            .font(.system(size: 13, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(counts.selectedCount > 0 ? palette.accentCyan : palette.textSecondary)
                            .frame(minWidth: 74, alignment: .trailing)

                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 14)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }

            if isExpanded {
                VStack(alignment: .leading, spacing: 4) {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredGroup.visibleItems) { item in
                            CleanSelectionItemRow(
                                item: item,
                                isSelected: store.selectionModel?.isSelected(itemID: item.id) ?? false,
                                isStaleCacheReadOnly: store.isShowingStaleCache,
                                onToggle: { store.toggleItemSelection(item.id) }
                            )
                        }
                    }

                    let remaining = filteredGroup.totalMatchingItems - filteredGroup.visibleItems.count
                    if remaining > 0 {
                        HStack {
                            Button {
                                store.showMoreItems(forGroup: group.id)
                            } label: {
                                Label("显示更多（还有 \(remaining) 项）", systemImage: "ellipsis.circle")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(palette.accentCyan)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .fill(palette.accentCyan.opacity(0.12))
                                    )
                            }
                            .buttonStyle(.plain)

                            Text("注：上方勾选框已覆盖本组全部 \(group.selectableCount) 个可选项")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textMuted)
                            Spacer()
                        }
                        .padding(.top, 4)
                        .padding(.leading, 28)
                    }

                    if !group.coveredChildren.isEmpty {
                        Label(
                            "另含 \(group.coveredChildren.count) 个子路径已计入上级目录大小，不会重复统计",
                            systemImage: "info.circle"
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textMuted)
                        .padding(.top, 3)
                        .padding(.leading, 28)
                    }
                }
                .padding(.top, 4)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(colorScheme == .dark ? 0.55 : 0.72))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.cardBorder.opacity(0.65), lineWidth: 1)
                )
        )
    }
}

// MARK: - Individual Path Item Row

struct CleanSelectionItemRow: View {
    @Environment(\.colorScheme) private var colorScheme
    let item: CleanPathItem
    let isSelected: Bool
    var isStaleCacheReadOnly: Bool = false
    let onToggle: () -> Void

    @State private var isHovered = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let isLocked = !item.isSelectable || isStaleCacheReadOnly

        HStack(spacing: 10) {
            CleanTriStateCheckbox(
                state: isSelected ? .all : .none,
                isBlocked: isLocked,
                accessibilityTitle: "勾选清理项 \(item.name)"
            ) {
                onToggle()
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(item.name)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(item.isSelectable ? palette.textPrimary : palette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let count = item.itemCount {
                        Text("\(count) 项")
                            .font(.system(size: 10.5))
                            .monospacedDigit()
                            .foregroundStyle(palette.textMuted)
                    }

                    if !isStaleCacheReadOnly && item.verificationStatus == .readyBeforeVerification {
                        HStack(spacing: 3) {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 9))
                            Text("可立即清理")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.safe)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.safe.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        )
                        .help(item.verificationNote ?? CleanMoleVerificationGate.readyBeforeVerificationNote)
                    } else if !isStaleCacheReadOnly && item.verificationStatus == .pendingVerification {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8.5))
                            Text("等待 Mole 核验")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.review.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        )
                        .help(item.verificationNote ?? CleanMoleVerificationGate.waitingForMoleNote)
                    }

                    if item.verificationStatus == .unverifiedByMole {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.shield.fill")
                                .font(.system(size: 9))
                            Text("未经 Mole 核验")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.review.opacity(colorScheme == .dark ? 0.16 : 0.12))
                        )
                        .help(item.verificationNote ?? CleanMoleVerificationGate.defaultDisagreementNote)
                    } else if item.risk == .caution {
                        HStack(spacing: 3) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 9))
                            Text("谨慎")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.review.opacity(colorScheme == .dark ? 0.18 : 0.14))
                        )
                        .help(item.riskReason)
                    } else if item.risk == .blocked {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9))
                            Text("已保护")
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(palette.textMuted)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.bgSubtleSurface)
                        )
                        .help(item.riskReason)
                    }
                }

                Text(item.displayPath)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            if isHovered {
                Button {
                    revealInFinder(path: item.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.accentCyan)
                        .padding(5)
                        .background(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(palette.accentCyan.opacity(0.14))
                        )
                }
                .buttonStyle(.plain)
                .help("在 Finder 中显示")
                .accessibilityLabel("在 Finder 中显示 \(item.name)")
            }

            Text(item.sizeText)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(
                    !item.isSelectable
                        ? palette.textMuted
                        : (item.isUnmeasured ? palette.textSecondary : palette.textPrimary)
                )
                .frame(minWidth: 72, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .padding(.leading, 18)
        .background(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(
                    isHovered
                        ? palette.bgCard.opacity(colorScheme == .dark ? 0.92 : 0.96)
                        : palette.bgCard.opacity(colorScheme == .dark ? 0.42 : 0.65)
                )
        )
        .opacity(item.isSelectable ? 1.0 : 0.68)
        .contentShape(Rectangle())
        .focusable()
        .onKeyPress(.space) {
            guard item.isSelectable && !isStaleCacheReadOnly else { return .ignored }
            onToggle()
            return .handled
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .contextMenu {
            Button {
                revealInFinder(path: item.path)
            } label: {
                Label("在 Finder 中显示", systemImage: "folder")
            }

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(item.path, forType: .string)
            } label: {
                Label("复制完整路径", systemImage: "doc.on.doc")
            }
        }
    }

    private func revealInFinder(path: String) {
        let url = URL(fileURLWithPath: path)
        if FileManager.default.fileExists(atPath: path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else {
            let parent = url.deletingLastPathComponent()
            if FileManager.default.fileExists(atPath: parent.path) {
                NSWorkspace.shared.open(parent)
            }
        }
    }
}
