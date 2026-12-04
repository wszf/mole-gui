import MoleCore
import SwiftUI

struct AnalyzeView: View {
    enum DisplayMode: String, CaseIterable, Identifiable {
        case treemap = "矩形树图"
        case list = "列表"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    @State private var displayMode: DisplayMode = .treemap
    @State private var hoveredEntry: AnalyzeEntry?

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.analyzeStore
        let snapshot = store.snapshot

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                PageHeaderView(
                    title: "磁盘空间分析",
                    subtitle: "基于 mo analyze --json 可视化目录占用，双击下钻，诚实标示受限与未测量目录"
                ) {
                    Picker("视图模式", selection: $displayMode) {
                        ForEach(DisplayMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 170)

                    if store.isScanning {
                        Button {
                            store.cancel()
                        } label: {
                            Label("取消", systemImage: "xmark")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                    }

                    Button {
                        store.scan(path: store.currentPath, forceRefresh: true)
                    } label: {
                        Label(store.isScanning ? "扫描中…" : "重新分析", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(store.isScanning)
                }

                // Breadcrumbs + Quick Roots Bar
                GlassCard(padding: 12, cornerRadius: 14) {
                    HStack(spacing: 10) {
                        // Breadcrumb trail
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                ForEach(Array(store.pathStack.enumerated()), id: \.offset) { index, path in
                                    if index > 0 {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(palette.textMuted)
                                    }
                                    let isLast = index == store.pathStack.count - 1
                                    Button {
                                        store.navigateToBreadcrumb(index: index)
                                    } label: {
                                        Text(breadcrumbTitle(for: path))
                                            .font(.system(size: 12.5, weight: isLast ? .bold : .medium))
                                            .foregroundStyle(isLast ? palette.textPrimary : palette.textSecondary)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(
                                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                                    .fill(isLast ? palette.accentEnd.opacity(0.22) : Color.clear)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Spacer()

                        // Quick jump pills
                        HStack(spacing: 6) {
                            quickRootButton("总览", path: nil, palette: palette)
                            quickRootButton("主目录", path: NSHomeDirectory(), palette: palette)
                            quickRootButton("应用程序", path: "/Applications", palette: palette)
                            quickRootButton("资源库", path: "\(NSHomeDirectory())/Library", palette: palette)
                        }
                    }
                }

                // External Volume Read-Only Notice OR Partial Scan Honesty Banner
                if store.isCurrentExternalVolume {
                    HStack(spacing: 10) {
                        Image(systemName: "externaldrive.fill.badge.checkmark")
                            .foregroundStyle(palette.review)
                        Text("外接磁盘（/Volumes）当前处于只读分析模式：MoleGUI 不会对外接卷提供任何清理或修改操作。")
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                    }
                    .padding(12)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.review.opacity(0.14))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.review.opacity(0.32), lineWidth: 1)
                            )
                    )
                }

                if let snapshot, snapshot.scanStatus != .complete {
                    HStack(spacing: 10) {
                        DiagonalStripePattern(stripeColor: palette.textSecondary.opacity(0.5), spacing: 6, lineWidth: 2)
                            .frame(width: 24, height: 16)
                            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        Text("灰色斜纹块表示因权限或系统保护导致的「部分测量 / 无法测量」目录，其真实占用可能大于已统计值，绝不伪造为 0。")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textSecondary)
                        Spacer()
                        Text("已统计：\(ByteSizeParser.formatDecimal(snapshot.totalSize))")
                            .font(.system(size: 12.5, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(palette.bgCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )
                }

                if let error = store.errorMessage {
                    GlassCard(padding: 14, cornerRadius: 14, accentTint: palette.caution) {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.caution)
                    }
                }

                if store.isScanning && snapshot == nil {
                    GlassCard(padding: 36, cornerRadius: 18) {
                        VStack(spacing: 14) {
                            ProgressView().controlSize(.regular)
                            Text("正在通过 mo analyze --json 扫描目录空间…")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            FlowingProgressBar()
                                .frame(maxWidth: 320)
                        }
                        .frame(maxWidth: .infinity)
                    }
                } else if let snapshot {
                    if displayMode == .treemap {
                        // Main Treemap Card
                        GlassCard(padding: 14, cornerRadius: 20) {
                            VStack(alignment: .leading, spacing: 12) {
                                TreemapCanvasView(
                                    entries: snapshot.entries,
                                    hoveredEntry: $hoveredEntry
                                ) { entry in
                                    store.drillDown(to: entry)
                                }
                                .frame(height: 390)

                                // Interactive Tooltip / Inspector Strip
                                inspectorStrip(
                                    entry: hoveredEntry ?? snapshot.entries.first,
                                    total: snapshot.totalSize,
                                    palette: palette
                                )
                            }
                        }
                    }

                    // Entries List Card (shown below treemap for quick inspection, or full view in list mode)
                    GlassCard(padding: 18, cornerRadius: 18) {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(displayMode == .list ? "目录与文件明细" : "最大占用明细（双击目录可下钻）")
                                    .font(.system(size: 15, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Text("共 \(snapshot.entries.count) 项 · 已统计 \(ByteSizeParser.formatDecimal(snapshot.totalSize))")
                                    .font(.system(size: 12))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textSecondary)
                            }

                            Divider().overlay(palette.cardBorder)

                            VStack(spacing: 7) {
                                ForEach(Array(snapshot.entries.enumerated()), id: \.element.id) { idx, entry in
                                    analyzeRow(entry: entry, index: idx, total: snapshot.totalSize, palette: palette)
                                }
                            }
                        }
                    }
                }
            }
            .padding(26)
        }
    }

    private func inspectorStrip(entry: AnalyzeEntry?, total: Int64, palette: MolePalette) -> some View {
        HStack(spacing: 12) {
            if let entry {
                Image(systemName: entry.isDir ? "folder.fill" : "doc.fill")
                    .foregroundStyle(palette.accentCyan)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(entry.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        if entry.scanStatus != .complete {
                            Text(entry.scanStatus.displayName)
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.review)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.review.opacity(0.16)))
                        }
                        if entry.isExternalVolume {
                            Text("外接卷·只读")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.review)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.review.opacity(0.16)))
                        }
                    }
                    Text(entry.path)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                VStack(alignment: .trailing, spacing: 2) {
                    Text(entry.scanStatus == .unavailable ? "无法测量" : ByteSizeParser.formatDecimal(entry.size))
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                    if total > 0 && entry.size > 0 {
                        let pct = Double(entry.size) / Double(total) * 100
                        Text(String(format: "占比 %.1f%%", pct))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                }

                if entry.isDir {
                    Button("下钻") {
                        appState.analyzeStore.drillDown(to: entry)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                }

                Button {
                    TerminalHandoff.revealInFinder(path: entry.path)
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .help("在访达中显示")
            } else {
                Text("将鼠标悬停在色块上查看详细信息，双击文件夹即可下钻分析")
                    .font(.system(size: 12.5))
                    .foregroundStyle(palette.textSecondary)
                Spacer()
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.bgSubtleSurface)
        )
    }

    private func analyzeRow(entry: AnalyzeEntry, index: Int, total: Int64, palette: MolePalette) -> some View {
        let share = (total > 0 && entry.size > 0) ? Double(entry.size) / Double(total) : 0
        let barColor = entry.scanStatus == .unavailable ? Color.gray : palette.chartColor(at: index)

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(barColor.opacity(0.22))
                if entry.scanStatus != .complete {
                    DiagonalStripePattern(stripeColor: barColor.opacity(0.5), spacing: 5, lineWidth: 1.5)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                Image(systemName: entry.isDir ? "folder.fill" : "doc.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(barColor)
            }
            .frame(width: 28, height: 28)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(entry.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    if entry.scanStatus != .complete {
                        Text(entry.scanStatus.displayName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.review)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.review.opacity(0.15)))
                    }
                    if entry.cleanable && !entry.isExternalVolume {
                        Text("建议检查清理")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.accentCyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.accentCyan.opacity(0.14)))
                    }
                }
                Text(entry.path)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            // Mini share bar
            if entry.scanStatus != .unavailable {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.bgSubtleSurface)
                        Capsule()
                            .fill(barColor)
                            .frame(width: max(4, g.size.width * min(1, share)))
                    }
                }
                .frame(width: 90, height: 6)
            }

            Text(entry.scanStatus == .unavailable ? "无法测量" : ByteSizeParser.formatDecimal(entry.size))
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(entry.scanStatus == .unavailable ? palette.textMuted : palette.textPrimary)
                .frame(width: 88, alignment: .trailing)

            Button {
                TerminalHandoff.revealInFinder(path: entry.path)
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("在访达中显示")

            if entry.isDir {
                Button {
                    appState.analyzeStore.drillDown(to: entry)
                } label: {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(palette.textSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(hoveredEntry?.id == entry.id ? palette.accentEnd.opacity(0.14) : palette.bgSubtleSurface.opacity(0.5))
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering { hoveredEntry = entry }
        }
        .onTapGesture(count: 2) {
            if entry.isDir {
                appState.analyzeStore.drillDown(to: entry)
            }
        }
    }

    private func quickRootButton(_ title: String, path: String?, palette: MolePalette) -> some View {
        let active = appState.analyzeStore.currentPath == path
        return Button(title) {
            appState.analyzeStore.jumpToRoot(path)
        }
        .font(.system(size: 11.5, weight: active ? .bold : .medium))
        .foregroundStyle(active ? .white : palette.textSecondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(active ? AnyShapeStyle(palette.accentGradient) : AnyShapeStyle(palette.bgSubtleSurface))
        )
        .buttonStyle(.plain)
    }

    private func breadcrumbTitle(for path: String?) -> String {
        guard let path else { return "全盘概览" }
        if path == "/" { return "/" }
        return (path as NSString).lastPathComponent
    }
}
