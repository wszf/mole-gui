import MoleCore
import SwiftUI

struct TreemapCanvasView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let entries: [AnalyzeEntry]
    @Binding var hoveredEntry: AnalyzeEntry?
    let onDrillDown: (AnalyzeEntry) -> Void

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        GeometryReader { geo in
            let validSize = geo.size.width.isFinite && geo.size.height.isFinite
                && geo.size.width > 2 && geo.size.height > 2
            let bounds = validSize ? CGRect(origin: .zero, size: geo.size) : .zero
            let tiles = validSize ? SquarifiedTreemap.layout(entries: entries, in: bounds, maxTiles: 40) : []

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
        let w = insetRect.width
        let h = insetRect.height
        let baseColor = tile.entry.scanStatus == .unavailable
            ? (colorScheme == .dark ? Color(hex: 0x5B5E78) : Color(hex: 0x696D88))
            : palette.chartColor(at: tile.colorIndex)
        let isUnmeasured = tile.entry.scanStatus != .complete
        let cornerRadius = min(10, min(w, h) * 0.35)
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        return ZStack(alignment: .topLeading) {
            // Fill gradient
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

            // Gray diagonal hatching for partial / unavailable entries (DESIGN.md 4.2)
            if isUnmeasured && w >= 6 && h >= 6 {
                DiagonalStripePattern(
                    stripeColor: Color.white.opacity(tile.entry.scanStatus == .unavailable ? 0.24 : 0.16),
                    spacing: 10,
                    lineWidth: 3
                )
                .clipShape(shape)
            }

            // Inner glass border
            if w >= 4 && h >= 4 {
                shape
                    .strokeBorder(
                        isHovered ? Color.white.opacity(0.85) : Color.white.opacity(0.22),
                        lineWidth: isHovered ? 2 : 1
                    )
            }

            // Label content scaled gracefully to tile size
            if w > 64 && h > 36 {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 4) {
                        if tile.entry.isDir {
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

                    if h > 54 {
                        if tile.entry.scanStatus == .unavailable {
                            Text("无法测量")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        } else {
                            HStack(spacing: 5) {
                                Text(ByteSizeParser.formatDecimal(tile.entry.size))
                                    .font(.system(size: w > 140 ? 12.5 : 11, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.92))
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
                                        .foregroundStyle(.white.opacity(0.78))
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

                    if h > 82 && tile.entry.cleanable && !tile.entry.isExternalVolume {
                        Text("可清理洞察")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule(style: .continuous).fill(Color.black.opacity(0.28)))
                            .padding(.top, 2)
                    }
                }
                .padding(9)
            }
        }
        .frame(width: w, height: h)
        .shadow(color: isHovered ? baseColor.opacity(0.45) : .clear, radius: 10, x: 0, y: 4)
        .scaleEffect(isHovered && !reduceMotion ? 1.012 : 1.0)
        .zIndex(isHovered ? 10 : 1)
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
            if tile.entry.isDir {
                onDrillDown(tile.entry)
            }
        }
        .onTapGesture(count: 1) {
            hoveredEntry = tile.entry
        }
        .help("\(tile.entry.name) — \(tile.entry.path)")
    }
}
