import MoleCore
import SwiftUI

// MARK: - Category Badge Pill (Inspector Strip & List Rows)

struct DiskCategoryBadgeView: View {
    @Environment(\.colorScheme) private var colorScheme

    let category: DiskItemCategory
    var compact: Bool = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let color = palette.categoryColor(for: category)

        HStack(spacing: compact ? 3.5 : 4.5) {
            Image(systemName: category.symbolName)
                .font(.system(size: compact ? 8.5 : 9.5, weight: .bold))
            Text(category.displayName)
                .font(.system(size: compact ? 10 : 10.5, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(colorScheme == .dark ? color.opacity(0.98) : color)
        .padding(.horizontal, compact ? 6.5 : 8)
        .padding(.vertical, compact ? 2 : 2.5)
        .background(
            Capsule(style: .continuous)
                .fill(color.opacity(colorScheme == .dark ? 0.19 : 0.13))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(color.opacity(colorScheme == .dark ? 0.36 : 0.30), lineWidth: 0.85)
                )
        )
        .fixedSize()
        .help("\(category.displayName)：\(category.subtitle)")
    }
}

// MARK: - Wrapping Flow Layout for Legend & Filter Chips

struct WrappingFlowLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth: CGFloat = {
            if let proposed = proposal.width, proposed.isFinite, proposed > 1 {
                return proposed
            }
            return 840
        }()

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widestRow: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let w = size.width.isFinite ? max(0, size.width) : 0
            let h = size.height.isFinite ? max(0, size.height) : 0

            if x > 0 && x + w > maxWidth {
                widestRow = max(widestRow, x - spacing)
                x = 0
                y += rowHeight + rowSpacing
                rowHeight = 0
            }

            x += w + spacing
            rowHeight = max(rowHeight, h)
        }

        if x > 0 {
            widestRow = max(widestRow, x - spacing)
        }

        let finalHeight = y + rowHeight
        return CGSize(
            width: min(maxWidth, max(widestRow, 0)),
            height: finalHeight.isFinite ? max(0, finalHeight) : 0
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard bounds.width.isFinite, bounds.height.isFinite, bounds.width > 1 else { return }

        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            let w = size.width.isFinite ? max(0, size.width) : 0
            let h = size.height.isFinite ? max(0, size.height) : 0

            if x > bounds.minX && x + w > bounds.maxX {
                x = bounds.minX
                y += rowHeight + rowSpacing
                rowHeight = 0
            }

            subview.place(
                at: CGPoint(x: x, y: y),
                anchor: .topLeading,
                proposal: ProposedViewSize(width: w, height: h)
            )
            x += w + spacing
            rowHeight = max(rowHeight, h)
        }
    }
}

// MARK: - Classification Legend & Interactive Filter Chips Bar (Stage p16)

struct AnalyzeClassificationLegendBar: View {
    @Environment(\.colorScheme) private var colorScheme

    let breakdowns: [DiskCategoryBreakdown]
    let totalItemCount: Int
    let measureMode: DiskMeasureMode
    @Binding var colorByCategory: Bool
    let selectedCategory: DiskItemCategory?
    let onSelectCategory: (DiskItemCategory?) -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "tag.fill")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(palette.accentCyan)
                    Text("类型图例与筛选")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                }

                if let active = selectedCategory {
                    let activeColor = palette.categoryColor(for: active)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(activeColor)
                            .frame(width: 6.5, height: 6.5)
                        Text("已筛选：\(active.displayName)（其他色块已淡化）")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(colorScheme == .dark ? activeColor.opacity(0.98) : activeColor)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(
                        Capsule(style: .continuous)
                            .fill(activeColor.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    )

                    Button {
                        onSelectCategory(nil)
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                            Text("显示全部")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(palette.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.bgSubtleSurface)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                } else {
                    Text("点击任意类型可筛选列表并高亮对应树图色块（仅展示分类，不改变安全校验）")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                // Stage p16: "按类别着色" treemap color toggle
                colorByCategoryToggle(palette: palette)
            }

            if !breakdowns.isEmpty {
                WrappingFlowLayout(spacing: 6, rowSpacing: 6) {
                    // "全部" reset chip
                    allChip(palette: palette)

                    ForEach(breakdowns) { item in
                        categoryChip(item: item, palette: palette)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(colorScheme == .dark ? 0.72 : 0.85))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
    }

    private func colorByCategoryToggle(palette: MolePalette) -> some View {
        Button {
            colorByCategory.toggle()
        } label: {
            HStack(spacing: 7) {
                Image(systemName: "paintpalette.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(colorByCategory ? palette.accentCyan : palette.textMuted)
                Text("按类别着色")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(colorByCategory ? palette.textPrimary : palette.textSecondary)
                    .lineLimit(1)

                // Compact crisp pill switch indicator (renders reliably in live & static snapshot modes)
                ZStack(alignment: colorByCategory ? .trailing : .leading) {
                    Capsule(style: .continuous)
                        .fill(
                            colorByCategory
                                ? AnyShapeStyle(palette.accentGradient)
                                : AnyShapeStyle(palette.textMuted.opacity(0.32))
                        )
                        .frame(width: 28, height: 15)
                    Circle()
                        .fill(.white)
                        .frame(width: 11, height: 11)
                        .padding(2)
                        .shadow(color: .black.opacity(0.22), radius: 1.5, x: 0, y: 0.5)
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(colorByCategory ? palette.accentEnd.opacity(colorScheme == .dark ? 0.20 : 0.11) : palette.bgCard)
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                colorByCategory ? palette.accentEnd.opacity(0.45) : palette.cardBorder,
                                lineWidth: 1
                            )
                    )
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("开启时矩形树图与列表条按文件类型着色；关闭时按体积排序使用 8 色和谐调色板")
    }

    private func allChip(palette: MolePalette) -> some View {
        let isActive = selectedCategory == nil
        return Button {
            onSelectCategory(nil)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "square.grid.2x2")
                    .font(.system(size: 9.5, weight: .bold))
                Text("全部")
                    .font(.system(size: 11, weight: isActive ? .bold : .semibold))
                Text("\(totalItemCount)")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isActive ? .white.opacity(0.90) : palette.textMuted)
            }
            .foregroundStyle(isActive ? .white : palette.textSecondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(isActive ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(palette.bgCard))
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(isActive ? Color.clear : palette.cardBorder, lineWidth: 1)
                    )
            )
        }
        .buttonStyle(.plain)
        .fixedSize()
    }

    private func categoryChip(item: DiskCategoryBreakdown, palette: MolePalette) -> some View {
        let catColor = palette.categoryColor(for: item.category)
        let isSelected = selectedCategory == item.category
        let isOtherActive = selectedCategory != nil && !isSelected

        return Button {
            onSelectCategory(isSelected ? nil : item.category)
        } label: {
            HStack(spacing: 5.5) {
                Circle()
                    .fill(isSelected ? Color.white : catColor)
                    .frame(width: 7.5, height: 7.5)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(isSelected ? 0.0 : 0.25), lineWidth: 0.75)
                    )

                Text(item.category.displayName)
                    .font(.system(size: 11, weight: isSelected ? .bold : .semibold))
                    .foregroundStyle(isSelected ? .white : palette.textPrimary)
                    .lineLimit(1)

                Text(measureMode.formatCompact(item.totalMetricValue))
                    .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .white.opacity(0.92) : palette.textSecondary)
                    .lineLimit(1)

                Text("\(item.itemCount)")
                    .font(.system(size: 9.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isSelected ? .white : catColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(
                        Capsule(style: .continuous)
                            .fill(isSelected ? Color.black.opacity(0.24) : catColor.opacity(colorScheme == .dark ? 0.20 : 0.14))
                    )
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 4.5)
            .background(
                Capsule(style: .continuous)
                    .fill(
                        isSelected
                            ? catColor.opacity(colorScheme == .dark ? 0.90 : 0.92)
                            : palette.bgCard
                    )
                    .overlay(
                        Capsule(style: .continuous)
                            .strokeBorder(
                                isSelected
                                    ? Color.white.opacity(0.65)
                                    : catColor.opacity(colorScheme == .dark ? 0.35 : 0.28),
                                lineWidth: isSelected ? 1.25 : 1
                            )
                    )
            )
            .shadow(color: isSelected ? catColor.opacity(0.42) : .clear, radius: 6, x: 0, y: 2)
            .opacity(isOtherActive ? 0.56 : 1.0)
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help("\(item.category.displayName)（\(item.itemCount) 项 · \(measureMode.format(item.totalMetricValue))）— \(item.category.subtitle)")
    }
}
