import MoleCore
import SwiftUI

struct TreemapCanvasView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var debugForceReduceMotion

    let entries: [AnalyzeEntry]
    var measureMode: DiskMeasureMode = .allocated
    var colorByCategory: Bool = true
    var highlightedCategory: DiskItemCategory? = nil
    var transitionKey: String = ""
    var navigationDirection: AnalyzeNavigationDirection = .none
    @Binding var camera: TreemapCameraState
    @Binding var hoveredEntry: AnalyzeEntry?
    @Binding var selectedEntry: AnalyzeEntry?
    let markStateProvider: (AnalyzeEntry) -> AnalyzeMarkState
    let refusalReasonProvider: (AnalyzeEntry) -> String?
    let markedCount: Int
    let markedTotalDisplay: String
    var onViewportSizeChange: ((CGSize) -> Void)?
    let onDrillDown: (AnalyzeEntry) -> Void
    let onToggleMark: (AnalyzeEntry) -> Void
    let onOpenReview: () -> Void
    let onShowRefusal: (String) -> Void

    @State private var pinchBaseScale: CGFloat?
    @State private var dragBaseOffset: CGSize?
    @State private var isLiveGestureActive = false

    private var reduceMotion: Bool {
        systemReduceMotion || debugForceReduceMotion
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        GeometryReader { geo in
            let validSize = geo.size.width.isFinite && geo.size.height.isFinite
                && geo.size.width > 2 && geo.size.height > 2
            let viewportSize = validSize ? geo.size : .zero
            let bounds = validSize ? CGRect(origin: .zero, size: viewportSize) : .zero
            let tiles = validSize
                ? SquarifiedTreemap.layout(entries: entries, in: bounds, maxTiles: 40, measureMode: measureMode)
                : []
            let safeCamera = camera.clamped(in: viewportSize)

            let magnifyGesture = MagnifyGesture(minimumScaleDelta: 0.01)
                .onChanged { value in
                    isLiveGestureActive = true
                    if pinchBaseScale == nil {
                        pinchBaseScale = camera.scale
                    }
                    let base = pinchBaseScale ?? camera.scale
                    let anchor = CGPoint(
                        x: value.startAnchor.x * viewportSize.width,
                        y: value.startAnchor.y * viewportSize.height
                    )
                    var updated = camera
                    updated.zoom(to: base * value.magnification, anchor: anchor, in: viewportSize)
                    camera = updated
                }
                .onEnded { _ in
                    pinchBaseScale = nil
                    isLiveGestureActive = false
                    camera = camera.clamped(in: viewportSize)
                }

            let dragGesture = DragGesture(minimumDistance: 6)
                .onChanged { value in
                    guard camera.isZoomed else { return }
                    isLiveGestureActive = true
                    if dragBaseOffset == nil {
                        dragBaseOffset = camera.offset
                    }
                    let base = dragBaseOffset ?? camera.offset
                    let proposed = CGSize(
                        width: base.width + value.translation.width,
                        height: base.height + value.translation.height
                    )
                    var updated = camera
                    updated.offset = TreemapCameraState.clampedOffset(
                        proposed,
                        scale: updated.scale,
                        viewportSize: viewportSize
                    )
                    camera = updated
                }
                .onEnded { _ in
                    dragBaseOffset = nil
                    isLiveGestureActive = false
                }

            ZStack(alignment: .topLeading) {
                // Animated directory transition layer with crisp vector-space zoom & pan
                ZStack(alignment: .topLeading) {
                    let cx = viewportSize.width / 2
                    let cy = viewportSize.height / 2
                    ForEach(tiles) { tile in
                        let screenRect = CGRect(
                            x: (tile.rect.minX - cx) * safeCamera.scale + cx + safeCamera.offset.width,
                            y: (tile.rect.minY - cy) * safeCamera.scale + cy + safeCamera.offset.height,
                            width: tile.rect.width * safeCamera.scale,
                            height: tile.rect.height * safeCamera.scale
                        )
                        if screenRect.intersects(bounds) {
                            let scaledTile = TreemapTile(
                                entry: tile.entry,
                                rect: screenRect,
                                colorIndex: tile.colorIndex,
                                share: tile.share
                            )
                            if let insetRect = scaledTile.safeInsetRect(maxInset: 2.5, minimumDimension: 1.5) {
                                treemapTileView(
                                    tile: scaledTile,
                                    insetRect: insetRect,
                                    viewportBounds: bounds,
                                    palette: palette
                                )
                            }
                        }
                    }
                }
                .frame(width: viewportSize.width, height: viewportSize.height)
                .id(transitionKey)
                .transition(directoryTransition)
                .animation(
                    (reduceMotion || isLiveGestureActive) ? nil : .spring(response: 0.24, dampingFraction: 0.88),
                    value: safeCamera
                )
            }
            .frame(width: viewportSize.width, height: viewportSize.height)
            .contentShape(Rectangle())
            .clipped()
            .animation(
                reduceMotion ? nil : .spring(response: 0.30, dampingFraction: 0.86),
                value: transitionKey
            )
            .gesture(dragGesture)
            .simultaneousGesture(magnifyGesture)
            .overlay(alignment: .bottomTrailing) {
                zoomControlHUD(viewportSize: viewportSize, safeCamera: safeCamera, palette: palette)
                    .padding(10)
            }
            .overlay(alignment: .topTrailing) {
                if safeCamera.isZoomed {
                    HStack(spacing: 6) {
                        Image(systemName: "hand.draw.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("已缩放 \(safeCamera.percentageText) · 拖动平移 · ⌘0 复位")
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(Color.black.opacity(0.62))
                            .overlay(
                                Capsule(style: .continuous)
                                    .strokeBorder(palette.accentCyan.opacity(0.55), lineWidth: 1)
                            )
                    )
                    .padding(10)
                    .allowsHitTesting(false)
                }
            }
            .onAppear {
                if validSize {
                    onViewportSizeChange?(viewportSize)
                }
            }
            .onChange(of: geo.size) { _, newSize in
                if newSize.width.isFinite, newSize.height.isFinite, newSize.width > 2, newSize.height > 2 {
                    onViewportSizeChange?(newSize)
                    let clamped = camera.clamped(in: newSize)
                    if clamped != camera {
                        camera = clamped
                    }
                }
            }
        }
    }

    private var directoryTransition: AnyTransition {
        if reduceMotion {
            return .identity
        }
        switch navigationDirection {
        case .drillDown:
            return .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 0.92)),
                removal: .opacity.combined(with: .scale(scale: 1.07))
            )
        case .ascend:
            return .asymmetric(
                insertion: .opacity.combined(with: .scale(scale: 1.07)),
                removal: .opacity.combined(with: .scale(scale: 0.92))
            )
        case .jump, .none:
            return .opacity
        }
    }

    private func zoomControlHUD(
        viewportSize: CGSize,
        safeCamera: TreemapCameraState,
        palette: MolePalette
    ) -> some View {
        HStack(spacing: 2) {
            Button {
                var next = camera
                next.zoomOut(in: viewportSize)
                camera = next
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(!safeCamera.isZoomed)
            .opacity(safeCamera.isZoomed ? 1 : 0.4)
            .help("缩小矩形树图 (⌘-)")

            Button {
                var next = camera
                next.reset()
                camera = next
            } label: {
                Text(safeCamera.percentageText)
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .frame(minWidth: 38, minHeight: 22)
            }
            .buttonStyle(.plain)
            .disabled(!safeCamera.isZoomed)
            .help("重置缩放与平移 (⌘0)")

            Button {
                var next = camera
                next.zoomIn(in: viewportSize)
                camera = next
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 11, weight: .bold))
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .disabled(safeCamera.scale >= TreemapCameraState.maxScale - 0.01)
            .opacity(safeCamera.scale >= TreemapCameraState.maxScale - 0.01 ? 0.4 : 1)
            .help("放大矩形树图 (⌘+)")
        }
        .foregroundStyle(Color.white.opacity(0.94))
        .padding(.horizontal, 5)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.black.opacity(safeCamera.isZoomed ? 0.68 : 0.48))
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            safeCamera.isZoomed ? palette.accentCyan.opacity(0.6) : Color.white.opacity(0.18),
                            lineWidth: 1
                        )
                )
        )
        .shadow(color: Color.black.opacity(0.28), radius: 8, x: 0, y: 3)
    }

    private func treemapTileView(
        tile: TreemapTile,
        insetRect: CGRect,
        viewportBounds: CGRect,
        palette: MolePalette
    ) -> some View {
        let isHovered = hoveredEntry?.id == tile.id
        let isSelected = selectedEntry?.id == tile.id
        let markState = markStateProvider(tile.entry)
        let isMarked = markState.isMarked
        let refusalReason = isMarked ? nil : refusalReasonProvider(tile.entry)
        let w = insetRect.width
        let h = insetRect.height
        let visibleRect = insetRect.intersection(viewportBounds)
        let visW = visibleRect.isNull ? 0 : visibleRect.width
        let visH = visibleRect.isNull ? 0 : visibleRect.height
        let labelLeadingPad = visibleRect.isNull ? 9 : max(9, min(w - 50, visibleRect.minX - insetRect.minX + 9))
        let labelTopPad = visibleRect.isNull ? 9 : max(9, min(h - 32, visibleRect.minY - insetRect.minY + 9))

        let amberTop = colorScheme == .dark ? Color(hex: 0xF59E0B) : Color(hex: 0xD97706)
        let amberBottom = colorScheme == .dark ? Color(hex: 0xB45309) : Color(hex: 0xB45309)
        let amberBorder = Color(hex: 0xFCD34D)
        let entryCategory = tile.entry.resolvedCategory
        let isFilterActive = highlightedCategory != nil
        let matchesCategoryFilter = !isFilterActive || (!tile.entry.isAggregate && entryCategory == highlightedCategory)
        let isDimmedByFilter = isFilterActive && !matchesCategoryFilter

        let baseColor: Color = {
            if isMarked {
                return amberTop
            }
            if tile.entry.isAggregate || tile.entry.scanStatus == .unavailable {
                return colorScheme == .dark ? Color(hex: 0x5B5E78) : Color(hex: 0x696D88)
            }
            if colorByCategory {
                return palette.categoryColor(for: entryCategory)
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
                                baseColor.opacity(tile.entry.scanStatus == .unavailable ? (colorScheme == .dark ? 0.50 : 0.72) : (isHovered || isSelected || (isFilterActive && matchesCategoryFilter) ? 0.96 : 0.86)),
                                baseColor.opacity(tile.entry.scanStatus == .unavailable ? (colorScheme == .dark ? 0.34 : 0.56) : (isHovered || isSelected || (isFilterActive && matchesCategoryFilter) ? 0.80 : 0.66)),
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

            // Inner glass / amber / category-filter / selection border
            if w >= 4 && h >= 4 {
                let borderColor: Color = {
                    if isSelected { return palette.accentCyan }
                    if isMarked { return isHovered ? Color.white.opacity(0.95) : amberBorder.opacity(0.92) }
                    if isFilterActive && matchesCategoryFilter { return Color.white.opacity(0.92) }
                    if isHovered { return Color.white.opacity(0.88) }
                    return Color.white.opacity(0.22)
                }()
                let borderWidth: CGFloat = isSelected ? 2.5 : ((isMarked || isHovered || (isFilterActive && matchesCategoryFilter)) ? 2 : 1)
                shape
                    .strokeBorder(borderColor, lineWidth: borderWidth)
            }

            // Label content scaled gracefully to visible tile region (stays crisp & legible when zoomed/panned)
            if visW > 64 && visH > 36 {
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
                            .font(.system(size: visW > 140 ? 13 : 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .padding(.trailing, (isMarked && visW > 84) ? 22 : 0)

                    if visH > 54 {
                        if tile.entry.scanStatus == .unavailable {
                            Text("无法测量")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.85))
                        } else {
                            HStack(spacing: 5) {
                                let metricVal = tile.entry.metricValue(for: measureMode)
                                let metricText = visW > 120
                                    ? measureMode.format(metricVal)
                                    : measureMode.formatCompact(metricVal)
                                Text(metricText)
                                    .font(.system(size: visW > 140 ? 12.5 : 11, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white.opacity(0.94))
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)
                                if tile.entry.scanStatus == .partial && visW > 118 {
                                    Text("· 部分测量")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                } else if tile.entry.scanStatus == .complete && tile.share >= 0.02 && visW > 120 {
                                    Text(String(format: "%.0f%%", tile.share * 100))
                                        .font(.system(size: 10.5, weight: .medium))
                                        .monospacedDigit()
                                        .foregroundStyle(.white.opacity(0.82))
                                        .lineLimit(1)
                                }
                            }
                            if tile.entry.scanStatus == .partial && visW <= 118 && visH > 72 {
                                Text("部分测量")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundStyle(.white.opacity(0.82))
                                    .lineLimit(1)
                            }
                        }
                    }

                    if visH > 78 {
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
                        } else if visW > 96 {
                            HStack(spacing: 4) {
                                HStack(spacing: 3.5) {
                                    Image(systemName: entryCategory.symbolName)
                                        .font(.system(size: 8.5, weight: .bold))
                                    Text(visW > 150 ? entryCategory.displayName : entryCategory.shortLabel)
                                        .font(.system(size: 9.5, weight: .bold))
                                        .lineLimit(1)
                                }
                                .foregroundStyle(.white.opacity(0.95))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule(style: .continuous).fill(Color.black.opacity(0.28)))

                                if tile.entry.cleanable && !tile.entry.isExternalVolume && visW > 185 {
                                    Text("可清理")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.28)))
                                }
                            }
                            .padding(.top, 2)
                        }
                    }
                }
                .padding(.leading, labelLeadingPad)
                .padding(.top, labelTopPad)
                .padding(.trailing, 9)
                .padding(.bottom, 9)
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
        .opacity(isDimmedByFilter ? (isHovered ? 0.50 : 0.22) : 1.0)
        .saturation(isDimmedByFilter ? 0.35 : 1.0)
        .shadow(
            color: isDimmedByFilter
                ? .clear
                : (isSelected
                    ? palette.accentCyan.opacity(0.55)
                    : (isMarked
                        ? amberTop.opacity(isHovered ? 0.55 : 0.35)
                        : ((isHovered || (isFilterActive && matchesCategoryFilter)) ? baseColor.opacity(0.45) : .clear))),
            radius: (isHovered || isSelected || (isFilterActive && matchesCategoryFilter)) ? 10 : 6,
            x: 0,
            y: 4
        )
        .scaleEffect(isHovered && !reduceMotion && !camera.isZoomed ? 1.012 : 1.0)
        .zIndex(isHovered ? 12 : (isSelected ? 8 : ((isFilterActive && matchesCategoryFilter) ? 6 : (isMarked ? 5 : 1))))
        .position(x: insetRect.midX, y: insetRect.midY)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: highlightedCategory)
        .onHover { hovering in
            if hovering {
                hoveredEntry = tile.entry
            } else if hoveredEntry?.id == tile.id {
                hoveredEntry = nil
            }
        }
        // Stage p15: Click to select; click selected again (or double-click) immediately enters directory!
        .onTapGesture {
            if isSelected && tile.entry.isDir && !tile.entry.isAggregate {
                onDrillDown(tile.entry)
            } else {
                selectedEntry = tile.entry
                hoveredEntry = tile.entry
            }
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
        .help(tooltipText(for: tile.entry, isSelected: isSelected, markState: markState, refusalReason: refusalReason))
    }

    private func tooltipText(
        for entry: AnalyzeEntry,
        isSelected: Bool,
        markState: AnalyzeMarkState,
        refusalReason: String?
    ) -> String {
        if entry.isAggregate {
            return "\(entry.name) — \(refusalReason ?? "聚合项无法直接标记删除")"
        }
        let categoryTag = "[\(entry.resolvedCategory.displayName)]"
        let enterHint = (entry.isDir && isSelected) ? " · 再次点击或按回车进入" : (entry.isDir ? " · 点击选中/双击进入" : "")
        if markState == .markedDirectly {
            return "\(entry.name) \(categoryTag)（已标记删除 · 按空格取消\(enterHint)）\n\(entry.path)"
        }
        if case .coveredByAncestor = markState {
            return "\(entry.name) \(categoryTag)（上级目录已标记删除\(enterHint)）\n\(entry.path)"
        }
        if let reason = refusalReason {
            return "\(entry.name) \(categoryTag)（不可标记：\(reason)\(enterHint)）\n\(entry.path)"
        }
        return "\(entry.name) \(categoryTag)（按空格标记删除\(enterHint)）\n\(entry.path)"
    }
}
