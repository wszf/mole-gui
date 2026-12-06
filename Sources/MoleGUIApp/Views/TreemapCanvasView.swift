import MoleCore
import SwiftUI

struct TreemapCanvasView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let entries: [AnalyzeEntry]
    var measureMode: DiskMeasureMode = .allocated
    @Binding var hoveredEntry: AnalyzeEntry?
    @Binding var selectedEntry: AnalyzeEntry?
    let markStateProvider: (AnalyzeEntry) -> AnalyzeMarkState
    let refusalReasonProvider: (AnalyzeEntry) -> String?
    let markedCount: Int
    let markedTotalDisplay: String
    let onDrillDown: (AnalyzeEntry) -> Void
    let onToggleMark: (AnalyzeEntry) -> Void
    let onOpenReview: () -> Void
    let onShowRefusal: (String) -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        GeometryReader { geo in
            let validSize = geo.size.width.isFinite && geo.size.height.isFinite
                && geo.size.width > 2 && geo.size.height > 2
            let bounds = validSize ? CGRect(origin: .zero, size: geo.size) : .zero
            let tiles = validSize ? SquarifiedTreemap.layout(entries: entries, in: bounds, maxTiles: 40, measureMode: measureMode) : []

            ZStack(alignment: .topLeading) {
                ForEach(tiles) { tile in
                    if let insetRect = tile.safeInsetRect(maxInset: 2.5, minimumDimension: 1.5) {
                        treemapTileView(tile: tile, insetRect: insetRect, palette: palette)
                    }
                }
            }
            .frame(width: max(0, geo.size.width.isFinite ? geo.size.width : 0),
                   height: max(0, geo.size.height.isFinite ? geo.size.height : 0))
        }
    }

    private func treemapTileView(tile: TreemapTile, insetRect: CGRect, palette: MolePalette) -> some View {
        let isHovered = hoveredEntry?.id == tile.id
        let isSelected = selectedEntry?.id == tile.id
        let markState = markStateProvider(tile.entry)
        let isMarked = markState.isMarked
        let refusalReason = isMarked ? nil : refusalReasonProvider(tile.entry)
        let w = insetRect.width
        let h = insetRect.height

        let amberTop = colorScheme == .dark ? Color(hex: 0xF59E0B) : Color(hex: 0xD97706)
        let amberBottom = colorScheme == .dark ? Color(hex: 0xB45309) : Color(hex: 0xB45309)
        let amberBorder = Color(hex: 0xFCD34D)

        let baseColor: Color = {
            if isMarked {
                return amberTop
            }
            if tile.entry.isAggregate || tile.entry.scanStatus == .unavailable {
                return colorScheme == .dark ? Color(hex: 0x5B5E78) : Color(hex: 0x696D88)
            }
            return palette.chartColor(at: tile.colorIndex)
        }()

        let isUnmeasured = tile.entry.scanStatus != .complete
        let cornerRadius = min(10, min(w, h) * 0.35)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return ZStack(alignment: .topLeading) {
            // Fill gradient (rich amber overlay when marked for removal)
            if isMarked {
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                amberTop.opacity(isHovered ? 0.98 : 0.90),
                                amberBottom.opacity(isHovered ? 0.92 : 0.82),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            } else {
                shape
                    .fill(
                        LinearGradient(
                            colors: [
                                baseColor.opacity(tile.entry.scanStatus == .unavailable ? (colorScheme == .dark ? 0.50 : 0.72) : (isHovered ? 0.96 : 0.84)),
                                baseColor.opacity(tile.entry.scanStatus == .unavailable ? (colorScheme == .dark ? 0.34 : 0.56) : (isHovered ? 0.78 : 0.62)),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
            }

            // Gray diagonal hatching for partial / unavailable entries (DESIGN.md 4.2)
            if isUnmeasured && w >= 6 && h >= 6 {
                DiagonalStripePattern(
                    stripeColor: Color.white.opacity(tile.entry.scanStatus == .unavailable ? 0.24 : 0.16),
                    spacing: 10,
                    lineWidth: 3
                )
                .clipShape(shape)
            }

            // Inner glass / amber / selection border
            if w >= 4 && h >= 4 {
                shape
                    .strokeBorder(
                        isMarked
                            ? (isHovered ? Color.white.opacity(0.95) : amberBorder.opacity(0.92))
                            : (isHovered
                                ? Color.white.opacity(0.88)
                                : (isSelected ? palette.accentCyan.opacity(0.92) : Color.white.opacity(0.22))),
                        lineWidth: (isMarked || isHovered || isSelected) ? 2 : 1
                    )
            }

            // Label content scaled gracefully to tile size
            if w > 64 && h > 36 {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if tile.entry.isAggregate {
                            Image(systemName: "square.stack.3d.down.right.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        } else if tile.entry.isDir {
                            Image(systemName: "folder.fill")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        }
                        Text(tile.entry.name)
                            .font(.system(size: w > 140 ? 13 : 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.trailing, (isMarked && w > 84) ? 22 : 0)

                    if h > 54 {
                        if tile.entry.scanStatus == .unavailable {
                            Text("无法测量")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        } else {
                            HStack(spacing: 5) {
                                let metricVal = tile.entry.metricValue(for: measureMode)
                                let metricText = w > 120
                                    ? measureMode.format(metricVal)
                                    : measureMode.formatCompact(metricVal)
                                Text(metricText)
                                    .font(.system(size: w > 140 ? 12.5 : 11, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.94))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                if tile.entry.scanStatus == .partial && w > 118 {
                                    Text("· 部分测量")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                } else if tile.entry.scanStatus == .complete && tile.share >= 0.02 && w > 120 {
                                    Text(String(format: "%.0f%%", tile.share * 100))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                }
                            }
                            if tile.entry.scanStatus == .partial && w <= 118 && h > 72 {
                                Text("部分测量")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.82))
                                    .lineLimit(1)
                            }
                        }
                    }

                    if h > 82 {
                        if isMarked {
                            HStack(spacing: 4) {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.system(size: 9.5, weight: .bold))
                                Text(markState == .markedDirectly ? "待删除" : "已随上级标记")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.32)))
                            .padding(.top, 2)
                        } else if tile.entry.isAggregate {
                            Text("聚合项 · 不可标记")
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.28)))
                                .padding(.top, 2)
                        } else if tile.entry.cleanable && !tile.entry.isExternalVolume {
                            Text("可清理洞察")
                                .font(.system(size: 9.5, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.28)))
                                .padding(.top, 2)
                        }
                    }
                }
                .padding(9)
            }

            // Top-right amber check badge on marked tiles (visible even on medium tiles)
            if isMarked && w >= 24 && h >= 24 {
                VStack {
                    HStack {
                        Spacer()
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: min(16, max(11, min(w, h) * 0.28)), weight: .bold))
                            .foregroundStyle(.white)
                            .background(
                                Circle()
                                    .fill(Color(hex: 0x92400E).opacity(0.85))
                                    .padding(-1.5)
                            )
                            .shadow(color: .black.opacity(0.28), radius: 3, x: 0, y: 1)
                    }
                    Spacer()
                }
                .padding(6)
            }
        }
        .frame(width: w, height: h)
        .shadow(
            color: isMarked ? amberTop.opacity(isHovered ? 0.55 : 0.35) : (isHovered ? baseColor.opacity(0.45) : .clear),
            radius: isHovered ? 10 : 6,
            x: 0,
            y: 4
        )
        .scaleEffect(isHovered && !reduceMotion ? 1.012 : 1.0)
        .zIndex(isHovered ? 10 : (isMarked ? 5 : 1))
        .position(x: insetRect.midX, y: insetRect.midY)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .onHover { hovering in
            if hovering {
                hoveredEntry = tile.entry
            } else if hoveredEntry?.id == tile.id {
                hoveredEntry = nil
            }
        }
        .onTapGesture(count: 2) {
            if tile.entry.isDir && !tile.entry.isAggregate {
                onDrillDown(tile.entry)
            }
        }
        .onTapGesture(count: 1) {
            selectedEntry = tile.entry
            hoveredEntry = tile.entry
        }
        .contextMenu {
            if tile.entry.isDir && !tile.entry.isAggregate {
                Button {
                    onDrillDown(tile.entry)
                } label: {
                    Label("进入目录", systemImage: "folder")
                }
            }

            if markState == .markedDirectly {
                Button {
                    onToggleMark(tile.entry)
                } label: {
                    Label("取消标记", systemImage: "xmark.circle")
                }
            } else if let reason = refusalReason {
                Button {
                    onShowRefusal(reason)
                } label: {
                    Label("无法标记：\(reason)", systemImage: "lock.fill")
                }
            } else if case .coveredByAncestor = markState {
                Button {
                    onToggleMark(tile.entry)
                } label: {
                    Label("已随上级目录标记", systemImage: "checkmark.circle")
                }
            } else {
                Button {
                    onToggleMark(tile.entry)
                } label: {
                    Label("标记删除", systemImage: "trash")
                }
            }

            if markedCount > 0 {
                Divider()
                Button {
                    onOpenReview()
                } label: {
                    Label("待删除 \(markedCount) 项 · \(markedTotalDisplay)…", systemImage: "checklist")
                }
            }

            if !tile.entry.isAggregate && !tile.entry.path.isEmpty {
                Divider()
                Button {
                    TerminalHandoff.revealInFinder(path: tile.entry.path)
                } label: {
                    Label("在访达中显示", systemImage: "magnifyingglass")
                }
            }
        }
        .help(tooltipText(for: tile.entry, markState: markState, refusalReason: refusalReason))
    }

    private func tooltipText(for entry: AnalyzeEntry, markState: AnalyzeMarkState, refusalReason: String?) -> String {
        if entry.isAggregate {
            return "\(entry.name) — \(refusalReason ?? "聚合项无法直接标记删除")"
        }
        if markState == .markedDirectly {
            return "\(entry.name)（已标记删除 · 按空格取消）\n\(entry.path)"
        }
        if case .coveredByAncestor = markState {
            return "\(entry.name)（上级目录已标记删除）\n\(entry.path)"
        }
        if let reason = refusalReason {
            return "\(entry.name)（不可标记：\(reason)）\n\(entry.path)"
        }
        return "\(entry.name)（按空格标记删除）\n\(entry.path)"
    }
}
