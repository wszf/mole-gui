import AppKit
import MoleCore
import SwiftUI

/// Scoped macOS keyboard monitor for Disk Analysis navigation:
/// - `Cmd+=` / `Cmd+-` / `Cmd+0`: treemap zoom in / out / reset
/// - `Alt+↑`: go up to parent directory
/// - Arrow keys (`↑`/`↓`/`←`/`→`): move selection in treemap or list
/// - `Enter` / `Return`: enter selected directory
/// - `Space`: toggle mark for removal (p12)
/// Never interferes with modal sheets or typing inside TextFields (except `Esc` to exit filter input and `Cmd+=/−/0` zoom).
private struct AnalyzeKeyboardMonitor: NSViewRepresentable {
    enum Action {
        case spaceMark
        case arrow(AnalyzeArrowDirection)
        case enterDirectory
        case ascendParent
        case zoomIn
        case zoomOut
        case zoomReset
    }

    let isEnabled: Bool
    let onAction: @MainActor (Action) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onAction: onAction)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onAction = onAction
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        var isEnabled: Bool
        var onAction: @MainActor (Action) -> Void
        private var monitor: Any?

        init(isEnabled: Bool, onAction: @escaping @MainActor (Action) -> Void) {
            self.isEnabled = isEnabled
            self.onAction = onAction
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled else { return event }

                let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])

                let windowState: (hasSheet: Bool, isEditingText: Bool) = MainActor.assumeIsolated {
                    guard let keyWindow = NSApp.keyWindow else { return (false, false) }
                    let hasSheet = !keyWindow.sheets.isEmpty
                    let responder = keyWindow.firstResponder
                    let editing = (responder is NSTextView) || (responder is NSTextField)
                    return (hasSheet, editing)
                }

                if windowState.hasSheet { return event }

                // Zoom shortcuts: Cmd+= / Cmd++ / Cmd+- / Cmd+0 (safe even if filter box has focus)
                if mods.contains(.command), !mods.contains(.control), !mods.contains(.option) {
                    let chars = event.charactersIgnoringModifiers ?? ""
                    if event.keyCode == 24 || event.keyCode == 69 || chars == "=" || chars == "+" {
                        self.dispatch(.zoomIn)
                        return nil
                    }
                    if event.keyCode == 27 || event.keyCode == 78 || chars == "-" {
                        self.dispatch(.zoomOut)
                        return nil
                    }
                    if event.keyCode == 29 || event.keyCode == 82 || chars == "0" {
                        self.dispatch(.zoomReset)
                        return nil
                    }
                    return event
                }

                // When editing in the filter TextField, allow Esc to blur back to page navigation,
                // and let all normal typing/arrow/space keys pass through to the text field.
                if windowState.isEditingText {
                    if event.keyCode == 53 && mods.isEmpty {
                        _ = MainActor.assumeIsolated {
                            NSApp.keyWindow?.makeFirstResponder(nil)
                        }
                        return nil
                    }
                    return event
                }

                // Alt+↑ (Option + Up Arrow) -> go up to parent directory
                if event.keyCode == 126 && mods == .option {
                    self.dispatch(.ascendParent)
                    return nil
                }

                // Remaining shortcuts require no modifier keys
                guard mods.isEmpty else { return event }

                switch event.keyCode {
                case 49: // Space
                    self.dispatch(.spaceMark)
                    return nil
                case 36, 76: // Return / Numpad Enter
                    self.dispatch(.enterDirectory)
                    return nil
                case 126: // Up Arrow
                    self.dispatch(.arrow(.up))
                    return nil
                case 125: // Down Arrow
                    self.dispatch(.arrow(.down))
                    return nil
                case 123: // Left Arrow
                    self.dispatch(.arrow(.left))
                    return nil
                case 124: // Right Arrow
                    self.dispatch(.arrow(.right))
                    return nil
                default:
                    return event
                }
            }
        }

        private func dispatch(_ action: Action) {
            let handler = self.onAction
            Task { @MainActor in
                handler(action)
            }
        }

        func uninstall() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            uninstall()
        }
    }
}

struct AnalyzeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    @Bindable var appState: AppState

    @State private var hoveredEntry: AnalyzeEntry?
    @State private var treemapViewportSize: CGSize = CGSize(width: 820, height: 360)

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.analyzeStore
        let snapshot = store.snapshot
        let effectiveMode = store.effectiveMeasureMode
        let listPage = store.currentListPage
        let scrollResetToken = OperationPageScrollToken.analyze(
            showsProgress: store.showsOperationProgressStage,
            removalResultID: store.removalResult?.id,
            currentPath: store.currentPath
        )

        VStack(spacing: 0) {
            // Pinned Page Header (p10 invariant: never scrolls out of viewport)
            PageHeaderView(
                title: "磁盘空间分析",
                subtitle: "原生并发引擎扫描；点击选中/再点或回车进入，方向键切换，⌥↑ 返回上级，空格标记删除"
            ) {
                if store.markedCount > 0 && !store.showsOperationProgressStage {
                    Button {
                        store.showingReviewSheet = true
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "trash.circle.fill")
                                .font(.system(size: 13.5, weight: .bold))
                            Text("待删除 \(store.markedCount) 项 · \(store.markedTotalDisplay)")
                                .font(.system(size: 12.5, weight: .bold))
                                .monospacedDigit()
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 13)
                        .padding(.vertical, 7.5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    LinearGradient(
                                        colors: [Color(hex: 0xEB7C24), Color(hex: 0xD97706)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                .shadow(color: Color(hex: 0xEB7C24).opacity(0.35), radius: 8, x: 0, y: 3)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                }

                if store.isScanning {
                    Button {
                        store.cancelScanOnly(userInitiated: true)
                    } label: {
                        Label("取消扫描", systemImage: "xmark")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }

                Button {
                    if store.currentPath != nil {
                        store.incrementalUpdateCurrentIndex()
                    } else {
                        store.scan(path: nil, forceRefresh: true)
                    }
                } label: {
                    Label(store.isScanning ? "扫描中…" : (store.isViewingCachedIndex ? "更新" : "重新分析"), systemImage: store.isViewingCachedIndex ? "arrow.triangle.2.circlepath" : "arrow.clockwise")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .disabled(store.isScanning || store.isRemoving)
                .fixedSize()

                // View options & Trash menu (Stage p13: 「清空废纸篓…」 entry in disk-analysis menu)
                let optionsIconLabel = Image(systemName: "ellipsis.circle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.textPrimary)
                    .frame(width: 32, height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )

                if staticSnapshotMode {
                    optionsIconLabel
                        .fixedSize()
                } else {
                    Menu {
                        if store.markedCount > 0 {
                            Button {
                                store.showingReviewSheet = true
                            } label: {
                                Label("查看待删除清单（\(store.markedCount) 项 · \(store.markedTotalDisplay)）", systemImage: "checklist")
                            }
                            Button {
                                store.clearAllMarks()
                                appState.showToast("已清空全部待删除标记")
                            } label: {
                                Label("清空全部标记", systemImage: "xmark.bin")
                            }
                            Divider()
                        }

                        if let snapshot, !snapshot.unreadablePaths.isEmpty {
                            Button {
                                store.showingUnreadablePathsSheet = true
                            } label: {
                                Label("查看不可读路径（\(snapshot.totalUnreadableCount) 处）", systemImage: "exclamationmark.shield")
                            }
                            Divider()
                        }

                        if store.displayMode == .treemap {
                            Button {
                                store.colorByCategory.toggle()
                            } label: {
                                Label(
                                    store.colorByCategory ? "关闭「按类别着色」" : "开启「按类别着色」",
                                    systemImage: "paintpalette"
                                )
                            }
                            if store.selectedCategoryFilter != nil {
                                Button {
                                    store.setCategoryFilter(nil)
                                } label: {
                                    Label("清除类型筛选", systemImage: "line.3.horizontal.decrease.circle")
                                }
                            }
                            Divider()
                            Button {
                                zoomTreemapIn()
                            } label: {
                                Label("放大矩形树图 (⌘+)", systemImage: "plus.magnifyingglass")
                            }
                            Button {
                                zoomTreemapOut()
                            } label: {
                                Label("缩小矩形树图 (⌘-)", systemImage: "minus.magnifyingglass")
                            }
                            .disabled(!store.camera.isZoomed)
                            Button {
                                resetTreemapZoom()
                            } label: {
                                Label("重置缩放与平移 (⌘0)", systemImage: "1.magnifyingglass")
                            }
                            .disabled(!store.camera.isZoomed)
                            Divider()
                        }

                        Button {
                            store.scanWholeDisk()
                        } label: {
                            Label("扫描整个磁盘 (Macintosh HD)", systemImage: "internaldrive")
                        }
                        .disabled(store.isScanning || store.isRemoving)

                        if store.currentPath != nil {
                            Button {
                                store.incrementalUpdateCurrentIndex()
                            } label: {
                                Label("增量更新索引", systemImage: "arrow.triangle.2.circlepath")
                            }
                            .disabled(store.isScanning || store.isRemoving)

                            Button {
                                store.fullRescanCurrentIndex()
                            } label: {
                                Label("完整重新扫描", systemImage: "arrow.clockwise")
                            }
                            .disabled(store.isScanning || store.isRemoving)
                        }
                        Divider()

                        Button {
                            appState.openTrashInFinder()
                        } label: {
                            Label("在访达中打开废纸篓", systemImage: "trash")
                        }

                        Button(role: .destructive) {
                            appState.requestEmptyTrashConfirmation()
                        } label: {
                            Label("清空废纸篓…", systemImage: "trash.slash")
                        }
                        .disabled(appState.isEmptyingTrash)
                    } label: {
                        optionsIconLabel
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("更多选项（含缩放控制与清空废纸篓）")
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 10)

            // Pinned Measure-Mode & View-Mode Control Strip (Stage p14 + p15)
            HStack(spacing: 12) {
                MoleSegmentedPicker(
                    options: DiskMeasureMode.allCases,
                    selection: Binding(
                        get: { store.measureMode },
                        set: { store.setMeasureMode($0) }
                    )
                )
                .fixedSize()
                .help(store.measureMode.shortDescription)

                if let snapshot, snapshot.hasIncompleteTotal {
                    Button {
                        if !snapshot.unreadablePaths.isEmpty {
                            store.showingUnreadablePathsSheet = true
                        } else {
                            appState.showToast("部分系统目录受权限保护，无法完整统计")
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 11, weight: .bold))
                            if snapshot.totalUnreadableCount > 0 {
                                Text("不完整 · \(snapshot.totalUnreadableCount) 处不可读")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .monospacedDigit()
                                    .lineLimit(1)
                            } else {
                                Text("部分测量")
                                    .font(.system(size: 11.5, weight: .bold))
                                    .lineLimit(1)
                            }
                            if !snapshot.unreadablePaths.isEmpty {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9.5, weight: .bold))
                            }
                        }
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(palette.review.opacity(0.16))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(palette.review.opacity(0.36), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .help("点击查看全部无法读取或跳过的路径")
                } else if let snapshot, snapshot.isNativeScan {
                    HStack(spacing: 5) {
                        Image(systemName: store.isViewingCachedIndex ? "internaldrive.fill" : "bolt.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(store.isViewingCachedIndex ? palette.review : palette.accentCyan)
                        if store.isViewingCachedIndex {
                            Text("SQLite 缓存索引 · \(ByteSizeParser.formatDecimal(store.activeIndexDatabaseSizeBytes))")
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        } else if let summary = store.lastScanSummary, summary.strategy != .fullScan {
                            Text(String(format: "增量更新 · 复用 %lld 目录 · %.2fs", summary.reusedDirectoryCount, summary.metadata.scanDuration))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        } else if let duration = store.lastNativeScanDuration {
                            Text(String(format: "SQLite 索引 · %.2fs", duration))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        } else {
                            Text("SQLite 索引")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                    .fixedSize()
                } else if let snapshot, snapshot.overview, store.measureMode != .allocated {
                    Text("全盘概览仅提供实际占用 · 进入目录可切换")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                MoleSegmentedPicker(
                    options: AnalyzeDisplayMode.allCases,
                    selection: Binding(
                        get: { store.displayMode },
                        set: { store.displayMode = $0 }
                    )
                )
                .fixedSize()
            }
            .padding(.horizontal, 26)
            .padding(.bottom, 12)

            MoleScrollContainer(resetID: scrollResetToken) {
                VStack(alignment: .leading, spacing: 16) {
                    if store.showsOperationProgressStage, let progress = store.removalProgress {
                        // p8 shared first-class in-progress hero stage
                        let isPermanent = store.activeRemovalMode == .permanentDelete
                        OperationProgressStage(
                            title: isPermanent ? "正在永久删除" : "正在移至废纸篓",
                            subtitle: isPermanent
                                ? "正在逐项复核安全校验并永久删除（不进废纸篓，不可恢复）"
                                : "将把已标记的磁盘项目安全移至系统废纸篓（可随时撤销放回）",
                            style: isPermanent ? .permanent : .trash,
                            progress: progress,
                            completion: store.completionTransition,
                            isCancelling: store.isCancellingRemoval,
                            compact: false,
                            itemUnitLabel: "项",
                            onCancel: {
                                store.requestCancelRemoval()
                            }
                        )
                    } else {
                        // Breadcrumbs (with middle-collapse overflow menu) + Up Button + Quick Roots Bar
                        breadcrumbsCard(store: store, palette: palette)

                        // Stage p17: Whole-Disk Scan Entry Callout on Overview
                        if let snapshot, snapshot.overview, !store.isScanning {
                            wholeDiskOverviewBanner(store: store, palette: palette)
                        }

                        // Stage p17: Cached SQLite Index Banner (never ship stale numbers silently)
                        if store.isViewingCachedIndex, !store.isScanning, let cachedAt = store.activeIndexLastScanAt {
                            cachedIndexBanner(cachedAt: cachedAt, store: store, palette: palette)
                        }

                        // Stage p17: Whole-Volume APFS Firmlink & Read-Only Scope Note
                        if store.isCurrentWholeVolume, !store.isScanning, snapshot != nil {
                            wholeVolumeScopeNotice(palette: palette)
                        }

                        // Post-Removal Result Card (p6/p12 Trash + p13 Permanent Delete & Empty Trash)
                        if let result = store.removalResult {
                            AnalyzeRemovalResultCard(
                                result: result,
                                restoreResult: store.restoreResult,
                                isRestoring: store.isRestoring,
                                isRefreshingMap: store.isScanning,
                                trashEmptied: store.trashEmptiedSinceLastRemoval,
                                onRevealInTrash: {
                                    store.revealLastTrashedInTrash()
                                },
                                onUndoRestore: {
                                    Task {
                                        if let restored = await store.undoLastRemoval() {
                                            if restored.failures.isEmpty && !restored.restoredPaths.isEmpty {
                                                appState.showToast("已撤销：\(restored.restoredPaths.count) 项已放回原路径")
                                            } else if !restored.failures.isEmpty {
                                                appState.showToast("部分项目未能放回（\(restored.failures.count) 项）")
                                            }
                                        }
                                    }
                                },
                                onEmptyTrash: {
                                    appState.requestEmptyTrashConfirmation()
                                },
                                onDismiss: {
                                    store.dismissRemovalResult()
                                }
                            )
                        }

                        // External Volume Read-Only Notice
                        if store.isCurrentExternalVolume {
                            HStack(spacing: 10) {
                                Image(systemName: "externaldrive.fill.badge.checkmark")
                                    .foregroundStyle(palette.review)
                                Text("外接磁盘（/Volumes）当前处于只读分析模式：MoleGUI 不会对外接卷提供任何标记或删除操作。")
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(palette.textPrimary)
                                    .lineLimit(2)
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

                        // Compact live native scan banner when refreshing over an existing snapshot
                        if store.isScanning, snapshot != nil, let scanProgress = store.scanProgress {
                            nativeScanCompactBanner(progress: scanProgress, store: store, palette: palette)
                        }

                        // Partial / Incomplete Scan Honesty Banner
                        if let snapshot, snapshot.hasIncompleteTotal {
                            let totalVal = snapshot.totalMetricValue(for: effectiveMode)
                            HStack(spacing: 10) {
                                DiagonalStripePattern(stripeColor: palette.textSecondary.opacity(0.5), spacing: 6, lineWidth: 2)
                                    .frame(width: 24, height: 16)
                                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(
                                        snapshot.totalUnreadableCount > 0
                                            ? "统计不完整：有 \(snapshot.totalUnreadableCount) 处路径无法读取或为云端占位（已跳过），真实占用可能大于已统计值。"
                                            : "灰色斜纹块表示因权限或系统保护导致的「部分测量 / 无法测量」目录，其真实占用可能大于已统计值，绝不伪造为 0。"
                                    )
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.textSecondary)
                                    .lineLimit(2)
                                }
                                Spacer(minLength: 8)

                                Text("已统计：\(effectiveMode.format(totalVal, includePlus: true))")
                                    .font(.system(size: 12.5, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(palette.textPrimary)
                                    .fixedSize()

                                if !snapshot.unreadablePaths.isEmpty {
                                    Button {
                                        store.showingUnreadablePathsSheet = true
                                    } label: {
                                        Label("查看不可读路径 (\(snapshot.totalUnreadableCount))", systemImage: "list.bullet.rectangle")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .buttonStyle(SecondaryGlassButtonStyle())
                                    .fixedSize()
                                }

                                if snapshot.totalUnreadableCount > 0 {
                                    Button {
                                        appState.openFullDiskAccessSettings()
                                    } label: {
                                        Label("完全磁盘访问", systemImage: "lock.shield")
                                            .font(.system(size: 11.5, weight: .semibold))
                                    }
                                    .buttonStyle(SecondaryGlassButtonStyle())
                                    .fixedSize()
                                    .help("打开「系统设置 → 隐私与安全性 → 完全磁盘访问权限」以减少不可读系统路径")
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 10)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(palette.bgCard)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(palette.review.opacity(0.32), lineWidth: 1)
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
                            if let scanProgress = store.scanProgress {
                                nativeScanHeroProgressCard(progress: scanProgress, store: store, palette: palette)
                            } else {
                                GlassCard(padding: 36, cornerRadius: 18) {
                                    VStack(spacing: 14) {
                                        MoleSpinner(size: 28)
                                        Text("正在通过 mo analyze --json 获取全盘概览…")
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        FlowingProgressBar()
                                            .frame(maxWidth: 320)
                                        Button {
                                            store.cancelScanOnly(userInitiated: true)
                                        } label: {
                                            Label("取消扫描", systemImage: "xmark")
                                        }
                                        .buttonStyle(SecondaryGlassButtonStyle())
                                        .padding(.top, 4)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                        } else if snapshot == nil && store.didUserCancelScan {
                            // Stage p15: Calm empty state honoring user cancellation without restarting
                            GlassCard(padding: 36, cornerRadius: 18) {
                                VStack(spacing: 12) {
                                    Image(systemName: "hand.raised.circle")
                                        .font(.system(size: 30, weight: .medium))
                                        .foregroundStyle(palette.textSecondary)
                                    Text("已取消磁盘分析扫描")
                                        .font(.system(size: 15, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text("不会自动重新开始扫描。你可以点击「重新分析」或选择上方目录继续。")
                                        .font(.system(size: 12.5))
                                        .foregroundStyle(palette.textSecondary)
                                        .lineLimit(2)
                                    Button {
                                        store.scan(path: store.currentPath, forceRefresh: true)
                                    } label: {
                                        Label("开始分析", systemImage: "arrow.clockwise")
                                    }
                                    .buttonStyle(PrimaryGradientButtonStyle())
                                    .padding(.top, 4)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else if let snapshot {
                            let activeTotal = snapshot.totalMetricValue(for: effectiveMode)
                            let transitionKey = "\(store.currentPath ?? "__overview__")|\(store.navigationEpoch)|\(effectiveMode.rawValue)"
                            let categoryBreakdowns = store.currentCategoryBreakdowns

                            if store.displayMode == .treemap {
                                // Main Treemap Card with classification legend/filter bar, color-by-category toggle,
                                // pinch zoom, drag pan, Cmd+/-/0, and animated directory transitions
                                GlassCard(padding: 14, cornerRadius: 20) {
                                    VStack(alignment: .leading, spacing: 11) {
                                        if !categoryBreakdowns.isEmpty {
                                            AnalyzeClassificationLegendBar(
                                                breakdowns: categoryBreakdowns,
                                                totalItemCount: listPage.totalUnfilteredCount,
                                                measureMode: effectiveMode,
                                                colorByCategory: Binding(
                                                    get: { store.colorByCategory },
                                                    set: { store.colorByCategory = $0 }
                                                ),
                                                selectedCategory: store.selectedCategoryFilter,
                                                onSelectCategory: { category in
                                                    store.setCategoryFilter(category)
                                                }
                                            )
                                        }

                                        TreemapCanvasView(
                                            entries: snapshot.entries,
                                            measureMode: effectiveMode,
                                            colorByCategory: store.colorByCategory,
                                            highlightedCategory: store.selectedCategoryFilter,
                                            transitionKey: transitionKey,
                                            navigationDirection: store.navigationDirection,
                                            camera: Binding(
                                                get: { store.camera },
                                                set: { store.camera = $0 }
                                            ),
                                            hoveredEntry: $hoveredEntry,
                                            selectedEntry: Binding(
                                                get: { store.selectedEntry },
                                                set: { store.selectedEntry = $0 }
                                            ),
                                            markStateProvider: { entry in
                                                store.markState(for: entry)
                                            },
                                            refusalReasonProvider: { entry in
                                                store.refusalReason(for: entry)
                                            },
                                            markedCount: store.markedCount,
                                            markedTotalDisplay: store.markedTotalDisplay,
                                            onViewportSizeChange: { newSize in
                                                treemapViewportSize = newSize
                                            },
                                            onDrillDown: { entry in
                                                hoveredEntry = nil
                                                store.drillDown(to: entry)
                                            },
                                            onToggleMark: { entry in
                                                handleToggleMark(entry)
                                            },
                                            onOpenReview: {
                                                store.showingReviewSheet = true
                                            },
                                            onShowRefusal: { reason in
                                                appState.showToast(reason)
                                            }
                                        )
                                        .frame(height: 315)

                                        // Interactive Tooltip / Inspector Strip
                                        inspectorStrip(
                                            entry: hoveredEntry ?? store.selectedEntry ?? snapshot.entries.first,
                                            total: activeTotal,
                                            measureMode: effectiveMode,
                                            palette: palette
                                        )
                                    }
                                }
                            } else if !categoryBreakdowns.isEmpty {
                                // Classification Legend & Filter Bar in List-only mode
                                GlassCard(padding: 12, cornerRadius: 16) {
                                    AnalyzeClassificationLegendBar(
                                        breakdowns: categoryBreakdowns,
                                        totalItemCount: listPage.totalUnfilteredCount,
                                        measureMode: effectiveMode,
                                        colorByCategory: Binding(
                                            get: { store.colorByCategory },
                                            set: { store.colorByCategory = $0 }
                                        ),
                                        selectedCategory: store.selectedCategoryFilter,
                                        onSelectCategory: { category in
                                            store.setCategoryFilter(category)
                                        }
                                    )
                                }
                            }

                            // Entries List Card (Stage p15: 80-item paging + directory-wide filter box)
                            entriesListCard(
                                snapshot: snapshot,
                                listPage: listPage,
                                activeTotal: activeTotal,
                                measureMode: effectiveMode,
                                store: store,
                                palette: palette
                            )
                        }
                    }
                }
                .padding(.horizontal, 26)
                .padding(.bottom, 26)
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }
        .background {
            if !staticSnapshotMode {
                AnalyzeKeyboardMonitor(
                    isEnabled: appState.selectedPage == .analyze
                        && !store.showingReviewSheet
                        && !store.showingPermanentDeleteSheet
                        && !store.showingUnreadablePathsSheet
                        && !store.showsOperationProgressStage
                        && appState.pendingConfirmation == nil
                        && !appState.showingEmptyTrashSheet
                ) { action in
                    handleKeyboardAction(action)
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { !staticSnapshotMode && appState.launchOptions.screenshotPath == nil && store.showingReviewSheet },
                set: { store.showingReviewSheet = $0 }
            )
        ) {
            AnalyzeReviewSheet(
                store: store,
                onClose: {
                    store.showingReviewSheet = false
                },
                onRequestMoveToTrash: {
                    presentMoveToTrashConfirmation()
                },
                onRequestPermanentDelete: {
                    presentPermanentDeleteConfirmation()
                }
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .sheet(
            isPresented: Binding(
                get: { !staticSnapshotMode && appState.launchOptions.screenshotPath == nil && store.showingPermanentDeleteSheet },
                set: { isPresented in
                    if !isPresented {
                        store.showingPermanentDeleteSheet = false
                        #if DEBUG
                        appState.debugPermanentDeleteIntercepted = false
                        #endif
                    }
                }
            )
        ) {
            PermanentDeleteConfirmationSheet(
                items: store.markedItems,
                totalBytes: store.markedTotalBytes,
                totalDisplay: store.markedTotalDisplay,
                homeDirectory: store.pathValidator.homeDirectory,
                onCancel: {
                    store.showingPermanentDeleteSheet = false
                    #if DEBUG
                    appState.debugPermanentDeleteIntercepted = false
                    #endif
                },
                onConfirmPermanentDelete: {
                    #if DEBUG
                    if appState.debugPermanentDeleteIntercepted {
                        store.showingPermanentDeleteSheet = false
                        appState.debugPermanentDeleteIntercepted = false
                        appState.showToast("调试预览模式：已拦截永久删除操作")
                        return
                    }
                    #endif
                    store.executeConfirmedPermanentDelete()
                }
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .sheet(
            isPresented: Binding(
                get: { !staticSnapshotMode && appState.launchOptions.screenshotPath == nil && store.showingUnreadablePathsSheet },
                set: { store.showingUnreadablePathsSheet = $0 }
            )
        ) {
            UnreadablePathsSheet(
                rootPath: store.snapshot?.path ?? store.currentPath ?? "/",
                unreadablePaths: store.snapshot?.unreadablePaths ?? [],
                totalUnreadableCount: store.snapshot?.totalUnreadableCount ?? 0,
                skippedCloudCount: store.snapshot?.skippedCloudCount ?? 0,
                onOpenFullDiskAccessSettings: {
                    appState.openFullDiskAccessSettings()
                },
                onClose: {
                    store.showingUnreadablePathsSheet = false
                }
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
    }

    // MARK: - Entries List Card with 80-Item Paging & Filter Box (Stage p15)

    private func entriesListCard(
        snapshot: AnalyzeSnapshot,
        listPage: AnalyzeListPage,
        activeTotal: Int64,
        measureMode: DiskMeasureMode,
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(store.displayMode == .list ? "目录与文件明细（每页 80 项 · 方向键切换 · 空格标记）" : "目录与文件明细（点击选中/再点或回车进入 · 空格标记）")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)

                        let summaryLine: String = {
                            let totalText = "\(measureMode.rawValue) \(measureMode.format(activeTotal, includePlus: snapshot.hasIncompleteTotal))"
                            if listPage.isFiltered {
                                var filterParts: [String] = []
                                if let cat = listPage.categoryFilter {
                                    filterParts.append("类型「\(cat.displayName)」")
                                }
                                if !listPage.filterQuery.isEmpty {
                                    filterParts.append("名称「\(listPage.filterQuery)」")
                                }
                                let filterLabel = filterParts.joined(separator: " + ")
                                return "\(filterLabel) 匹配 \(listPage.totalMatchingCount) 项（全目录共 \(listPage.totalUnfilteredCount) 项） · 目录总计 \(totalText)"
                            }
                            if listPage.totalPages > 1 {
                                return "显示第 \(listPage.displayRangeText) 项 / 共 \(listPage.totalMatchingCount) 项 · \(totalText)"
                            }
                            return "共 \(listPage.totalMatchingCount) 项 · \(totalText)"
                        }()
                        Text(summaryLine)
                            .font(.system(size: 11.5))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    // Directory-wide Filter Box
                    HStack(spacing: 6) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(listPage.isFiltered ? palette.accentCyan : palette.textMuted)

                        if staticSnapshotMode {
                            Text(store.listFilterQuery.isEmpty ? "筛选当前目录名称…" : store.listFilterQuery)
                                .font(.system(size: 12))
                                .foregroundStyle(store.listFilterQuery.isEmpty ? palette.textMuted : palette.textPrimary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            TextField(
                                "筛选当前目录名称…",
                                text: Binding(
                                    get: { store.listFilterQuery },
                                    set: { store.setListFilterQuery($0) }
                                )
                            )
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textPrimary)
                        }

                        if !store.listFilterQuery.isEmpty {
                            Button {
                                store.setListFilterQuery("")
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.textMuted)
                            }
                            .buttonStyle(.plain)
                            .help("清除筛选")
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(width: 224)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(
                                        listPage.isFiltered ? palette.accentCyan.opacity(0.55) : palette.cardBorder,
                                        lineWidth: 1
                                    )
                            )
                    )
                }

                if listPage.totalPages > 1 {
                    listPaginationBar(listPage: listPage, store: store, palette: palette)
                }

                Divider().overlay(palette.cardBorder)

                if listPage.entries.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: listPage.isFiltered ? "line.3.horizontal.decrease.circle" : "folder")
                            .font(.system(size: 24))
                            .foregroundStyle(palette.textMuted)
                        let emptyMessage: String = {
                            if let cat = listPage.categoryFilter, !listPage.filterQuery.isEmpty {
                                return "当前目录中未找到类型为「\(cat.displayName)」且包含「\(listPage.filterQuery)」的项目"
                            }
                            if let cat = listPage.categoryFilter {
                                return "当前目录中未找到类型为「\(cat.displayName)」的项目"
                            }
                            if !listPage.filterQuery.isEmpty {
                                return "当前目录中未找到包含「\(listPage.filterQuery)」的项目"
                            }
                            return "当前目录为空"
                        }()
                        Text(emptyMessage)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        if listPage.isFiltered {
                            Button("清除筛选") {
                                store.setListFilterQuery("")
                                store.setCategoryFilter(nil)
                            }
                            .buttonStyle(SecondaryGlassButtonStyle())
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 24)
                } else {
                    LazyVStack(spacing: 7) {
                        ForEach(Array(listPage.entries.enumerated()), id: \.element.id) { idx, entry in
                            analyzeRow(
                                entry: entry,
                                index: listPage.startIndex + idx,
                                total: activeTotal,
                                measureMode: measureMode,
                                palette: palette
                            )
                        }
                    }
                }

                if listPage.totalPages > 1 {
                    Divider().overlay(palette.cardBorder)
                    listPaginationBar(listPage: listPage, store: store, palette: palette)
                }
            }
        }
    }

    private func listPaginationBar(
        listPage: AnalyzeListPage,
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        HStack(spacing: 10) {
            Text("当前页：第 \(listPage.displayRangeText) 项（每页 \(listPage.pageSize) 项，共 \(listPage.totalMatchingCount) 项）")
                .font(.system(size: 11.5, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)

            Spacer(minLength: 8)

            HStack(spacing: 6) {
                Button {
                    hoveredEntry = nil
                    store.goToPreviousListPage()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10.5, weight: .bold))
                        Text("上一页")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .disabled(!listPage.canGoPrevious)
                .opacity(listPage.canGoPrevious ? 1 : 0.45)
                .fixedSize()

                Text("第 \(listPage.pageIndex + 1) / \(listPage.totalPages) 页")
                    .font(.system(size: 11.5, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                    .fixedSize()

                Button {
                    hoveredEntry = nil
                    store.goToNextListPage()
                } label: {
                    HStack(spacing: 4) {
                        Text("下一页")
                            .font(.system(size: 11.5, weight: .semibold))
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10.5, weight: .bold))
                    }
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .disabled(!listPage.canGoNext)
                .opacity(listPage.canGoNext ? 1 : 0.45)
                .fixedSize()
            }
        }
    }

    // MARK: - Native Scan Progress Cards (Stage p14)

    private func nativeScanHeroProgressCard(
        progress: NativeDiskScanProgress,
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        GlassCard(padding: 28, cornerRadius: 20, accentTint: palette.accentCyan) {
            VStack(spacing: 16) {
                HStack(spacing: 12) {
                    MoleSpinner(size: 26)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(progress.phaseLabel ?? "正在建立持久化磁盘索引…")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text(progress.displayCurrentDirectory())
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Text("已用时 \(progress.formattedElapsed)")
                        .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                }

                FlowingProgressBar()

                HStack(spacing: 12) {
                    scanStatChip(
                        title: "已扫描文件",
                        value: "\(DiskMeasureMode.formatCount(progress.scannedFiles)) 个",
                        color: palette.accentCyan,
                        palette: palette
                    )
                    scanStatChip(
                        title: "已扫描目录",
                        value: "\(DiskMeasureMode.formatCount(progress.scannedDirectories)) 个",
                        color: palette.accentEnd,
                        palette: palette
                    )
                    scanStatChip(
                        title: "已统计实际占用",
                        value: ByteSizeParser.formatDecimal(progress.scannedAllocatedBytes),
                        color: palette.safe,
                        palette: palette
                    )
                    if progress.isIncremental && progress.reusedDirectories > 0 {
                        scanStatChip(
                            title: "已复用未变更目录",
                            value: "\(DiskMeasureMode.formatCount(progress.reusedDirectories)) 个",
                            color: palette.safe,
                            palette: palette
                        )
                    }
                    if progress.unreadableCount > 0 {
                        scanStatChip(
                            title: "不可读路径",
                            value: "\(progress.unreadableCount) 处",
                            color: palette.review,
                            palette: palette
                        )
                    }
                }

                HStack {
                    Text("SQLite 持久化紧凑索引（低内存占用） · 自动去重硬链接、APFS 固件链接并跳过 /Volumes 与云端占位")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        store.cancelScanOnly(userInitiated: true)
                    } label: {
                        Label("取消扫描", systemImage: "xmark.circle")
                            .font(.system(size: 12.5, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }
            }
        }
    }

    private func nativeScanCompactBanner(
        progress: NativeDiskScanProgress,
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        HStack(spacing: 12) {
            MoleSpinner(size: 16)
            VStack(alignment: .leading, spacing: 2) {
                let prefix = progress.phaseLabel ?? (progress.isIncremental ? "正在增量更新索引" : "正在建立持久化索引")
                let reusedPart = (progress.isIncremental && progress.reusedDirectories > 0)
                    ? " · 已复用 \(DiskMeasureMode.formatCount(progress.reusedDirectories)) 目录"
                    : ""
                Text("\(prefix) · \(DiskMeasureMode.formatCount(progress.scannedFiles)) 个文件 · \(ByteSizeParser.formatDecimal(progress.scannedAllocatedBytes))\(reusedPart) · \(progress.formattedElapsed)")
                    .font(.system(size: 12.5, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text(progress.displayCurrentDirectory())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 8)
            Button {
                store.cancelScanOnly(userInitiated: true)
            } label: {
                Label("取消", systemImage: "xmark")
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .buttonStyle(SecondaryGlassButtonStyle())
            .fixedSize()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.bgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.accentCyan.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private func scanStatChip(title: String, value: String, color: Color, palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
            Text(value)
                .font(.system(size: 15, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(color)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgSubtleSurface)
        )
    }

    // MARK: - Breadcrumbs Bar with Middle-Collapse Overflow Menu (Stage p15)

    private func breadcrumbsCard(store: AnalyzeStore, palette: MolePalette) -> some View {
        let crumbs = store.breadcrumbs

        return GlassCard(padding: 12, cornerRadius: 14) {
            HStack(spacing: 10) {
                // Ascend Parent button (Alt+↑)
                Button {
                    hoveredEntry = nil
                    store.navigateUp()
                } label: {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 11.5, weight: .bold))
                        .foregroundStyle(store.canNavigateUp ? palette.textPrimary : palette.textMuted)
                        .frame(width: 26, height: 26)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(palette.bgSubtleSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .disabled(!store.canNavigateUp)
                .opacity(store.canNavigateUp ? 1 : 0.45)
                .fixedSize()
                .help("返回上级目录 (⌥↑)")

                // Responsive middle-collapsing breadcrumb trail (explicit fixed height prevents layout bloat)
                GeometryReader { geo in
                    let collapsed = AnalyzeBreadcrumbBuilder.collapse(
                        crumbs: crumbs,
                        availableWidth: max(180, geo.size.width)
                    )
                    HStack(spacing: 5) {
                        if let root = collapsed.root {
                            breadcrumbButton(
                                crumb: root,
                                isLast: collapsed.tail.isEmpty && !collapsed.hasHidden,
                                store: store,
                                palette: palette
                            )
                        }

                        if collapsed.hasHidden {
                            breadcrumbChevron(palette: palette)

                            let overflowBadge = HStack(spacing: 3) {
                                Image(systemName: "ellipsis")
                                    .font(.system(size: 11, weight: .bold))
                                Text("\(collapsed.hidden.count)")
                                    .font(.system(size: 10, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                            }
                            .foregroundStyle(palette.accentCyan)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(palette.accentCyan.opacity(0.14))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .strokeBorder(palette.accentCyan.opacity(0.35), lineWidth: 1)
                                    )
                            )

                            if staticSnapshotMode {
                                overflowBadge
                                    .fixedSize()
                            } else {
                                Menu {
                                    ForEach(collapsed.hidden) { hiddenCrumb in
                                        Button {
                                            hoveredEntry = nil
                                            store.navigateToPath(hiddenCrumb.path, direction: .ascend)
                                        } label: {
                                            Label(
                                                hiddenCrumb.path ?? hiddenCrumb.title,
                                                systemImage: hiddenCrumb.path == nil ? "internaldrive" : "folder"
                                            )
                                        }
                                    }
                                } label: {
                                    overflowBadge
                                }
                                .menuStyle(.borderlessButton)
                                .menuIndicator(.hidden)
                                .fixedSize()
                                .help("展开已折叠的 \(collapsed.hidden.count) 级父目录")
                            }
                        }

                        ForEach(Array(collapsed.tail.enumerated()), id: \.element.id) { idx, crumb in
                            breadcrumbChevron(palette: palette)
                            breadcrumbButton(
                                crumb: crumb,
                                isLast: idx == collapsed.tail.count - 1,
                                store: store,
                                palette: palette
                            )
                        }

                        Spacer(minLength: 0)
                    }
                    .frame(width: max(0, geo.size.width), height: 28, alignment: .leading)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 28)

                HStack(spacing: 6) {
                    quickRootButton("总览", path: nil, palette: palette)
                    quickRootButton("整个磁盘", path: "/", palette: palette)
                    quickRootButton("主目录", path: NSHomeDirectory(), palette: palette)
                    quickRootButton("应用程序", path: "/Applications", palette: palette)
                    quickRootButton("资源库", path: "\(NSHomeDirectory())/Library", palette: palette)
                }
                .fixedSize()
            }
        }
    }

    // MARK: - Stage p17: Cached Index Banner, Whole-Disk Callout & APFS Scope Notice

    private func cachedIndexBanner(
        cachedAt: Date,
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        let formattedTime = Self.indexTimestampFormatter.string(from: cachedAt)
        let rootLabel: String = {
            guard let r = store.activeIndexRootPath else { return "" }
            if r == "/" { return "Macintosh HD (/)" }
            let home = store.pathValidator.homeDirectory
            if r == home { return "~" }
            if r.hasPrefix(home + "/") { return "~" + r.dropFirst(home.count) }
            return r
        }()
        let dbSizeText = ByteSizeParser.formatDecimal(store.activeIndexDatabaseSizeBytes)

        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(palette.accentCyan.opacity(0.16))
                    .frame(width: 32, height: 32)
                Image(systemName: "clock.arrow.circlepath")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(palette.accentCyan)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("使用 \(formattedTime) 的缓存索引")
                        .font(.system(size: 13, weight: .bold))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)

                    if store.activeIndexHasFSEventsCursor {
                        Text("支持 FSEvents 增量更新")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.safe)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(palette.safe.opacity(0.15)))
                            .fixedSize()
                    }
                }

                Text("范围：\(rootLabel) · 索引体积 \(dbSizeText) · 「更新」仅重扫变更目录，「完整重新扫描」重建索引")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Button {
                    store.incrementalUpdateCurrentIndex()
                } label: {
                    Label("更新", systemImage: "arrow.triangle.2.circlepath")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .disabled(store.isScanning || store.isRemoving)
                .fixedSize()

                Button {
                    store.fullRescanCurrentIndex()
                } label: {
                    Label("完整重新扫描", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .disabled(store.isScanning || store.isRemoving)
                .fixedSize()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(palette.bgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .strokeBorder(palette.accentCyan.opacity(0.38), lineWidth: 1)
                )
        )
    }

    private func wholeDiskOverviewBanner(
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        HStack(spacing: 14) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [palette.accentStart, palette.accentCyan],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 38, height: 38)
                Image(systemName: "internaldrive.fill")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("需要深度排查整块启动磁盘？")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                Text("扫描 Macintosh HD (/)：自动处理 APFS 固件链接避免重复统计，跳过 /Volumes 与云端占位，结果落盘至紧凑 SQLite 索引支持极速增量更新。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }

            Spacer(minLength: 10)

            Button {
                store.scanWholeDisk()
            } label: {
                Label("扫描整个磁盘", systemImage: "internaldrive")
                    .font(.system(size: 12.5, weight: .bold))
            }
            .buttonStyle(PrimaryGradientButtonStyle())
            .disabled(store.isScanning || store.isRemoving)
            .fixedSize()
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(palette.bgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(palette.accentEnd.opacity(0.35), lineWidth: 1)
                )
        )
    }

    private func wholeVolumeScopeNotice(palette: MolePalette) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "internaldrive.fill")
                .font(.system(size: 12.5, weight: .semibold))
                .foregroundStyle(palette.accentCyan)
            Text("启动卷全盘视角：APFS 固件链接已去重（不重复计入 /System/Volumes/Data），已跳过 /Volumes 与 /dev，/private/var/vm 只读计入。")
                .font(.system(size: 11.5))
                .foregroundStyle(palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgSubtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
    }

    private static let indexTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

    private func breadcrumbChevron(palette: MolePalette) -> some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 9.5, weight: .bold))
            .foregroundStyle(palette.textMuted)
            .fixedSize()
    }

    private func breadcrumbButton(
        crumb: AnalyzeBreadcrumb,
        isLast: Bool,
        store: AnalyzeStore,
        palette: MolePalette
    ) -> some View {
        Button {
            guard !isLast else { return }
            hoveredEntry = nil
            store.navigateToPath(crumb.path, direction: .ascend)
        } label: {
            Text(crumb.title)
                .font(.system(size: 12.5, weight: isLast ? .bold : .medium))
                .foregroundStyle(isLast ? palette.textPrimary : palette.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 156, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isLast ? palette.accentEnd.opacity(0.22) : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help(crumb.path ?? "全盘概览")
    }

    // MARK: - Inspector Strip

    private func inspectorStrip(
        entry: AnalyzeEntry?,
        total: Int64,
        measureMode: DiskMeasureMode,
        palette: MolePalette
    ) -> some View {
        let store = appState.analyzeStore

        return HStack(spacing: 12) {
            if let entry {
                let markState = store.markState(for: entry)
                let refusal = markState.isMarked ? nil : store.refusalReason(for: entry)
                let entryMetric = entry.metricValue(for: measureMode)
                let isSelectedDir = store.selectedEntry?.id == entry.id && entry.isDir && !entry.isAggregate

                Image(systemName: entry.isAggregate ? "square.stack.3d.down.right.fill" : (entry.isDir ? "folder.fill" : "doc.fill"))
                    .foregroundStyle(markState.isMarked ? palette.review : palette.accentCyan)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 7) {
                        Text(entry.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)

                        if !entry.isAggregate {
                            DiskCategoryBadgeView(category: entry.resolvedCategory, compact: false)
                        }

                        if isSelectedDir {
                            Text("再点或按 ⏎ 进入")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(palette.accentCyan)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.accentCyan.opacity(0.14)))
                        }

                        if markState == .markedDirectly {
                            Text("已标记删除")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(palette.review)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.review.opacity(0.18)))
                        } else if case .coveredByAncestor = markState {
                            Text("上级已标记")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(palette.review)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.review.opacity(0.16)))
                        }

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

                    if let apparent = entry.apparentSize, let files = entry.fileCount {
                        Text("实际占用 \(ByteSizeParser.formatDecimal(entry.size)) · 文件大小 \(ByteSizeParser.formatDecimal(apparent)) · \(DiskMeasureMode.formatCount(files)) 个文件")
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                    } else {
                        Text(entry.isAggregate ? (refusal ?? "多个较小项目的汇总块，不可直接标记删除") : entry.path)
                            .font(.system(size: 11.5, design: entry.isAggregate ? .default : .monospaced))
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }

                Spacer(minLength: 8)

                VStack(alignment: .trailing, spacing: 2) {
                    Text(entry.scanStatus == .unavailable ? "无法测量" : measureMode.format(entryMetric))
                        .font(.system(size: 15, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                    if total > 0 && entryMetric > 0 {
                        let pct = Double(entryMetric) / Double(total) * 100
                        Text(String(format: "占比 %.1f%%", pct))
                            .font(.system(size: 11))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                    }
                }

                // Mark / Unmark / Refusal button
                if markState == .markedDirectly {
                    Button {
                        handleToggleMark(entry)
                    } label: {
                        Label("取消标记", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.review)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                } else if let reason = refusal {
                    Button {
                        appState.showToast(reason)
                    } label: {
                        Label(entry.isAggregate ? "聚合项" : "受保护", systemImage: "lock.fill")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                    .help(reason)
                } else if case .coveredByAncestor = markState {
                    Button {
                        handleToggleMark(entry)
                    } label: {
                        Label("已包含", systemImage: "checkmark.circle")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(palette.review)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                } else {
                    Button {
                        handleToggleMark(entry)
                    } label: {
                        Label("标记删除", systemImage: "trash")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                    .help("按空格键快速切换标记")
                }

                if entry.isDir && !entry.isAggregate {
                    Button("下钻") {
                        hoveredEntry = nil
                        store.drillDown(to: entry)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }

                if !entry.isAggregate && !entry.path.isEmpty {
                    Button {
                        TerminalHandoff.revealInFinder(path: entry.path)
                    } label: {
                        Image(systemName: "folder")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .help("在访达中显示")
                }
            } else {
                Text("点击选中色块，再次点击或按回车进入目录；双指捏合缩放、⌘+/⌘-/⌘0 调整视角，空格键标记删除")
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

    // MARK: - List Row

    private func analyzeRow(
        entry: AnalyzeEntry,
        index: Int,
        total: Int64,
        measureMode: DiskMeasureMode,
        palette: MolePalette
    ) -> some View {
        let store = appState.analyzeStore
        let markState = store.markState(for: entry)
        let isMarked = markState.isMarked
        let refusal = isMarked ? nil : store.refusalReason(for: entry)
        let isSelected = store.selectedEntry?.id == entry.id
        let isHovered = hoveredEntry?.id == entry.id
        let entryMetric = entry.metricValue(for: measureMode)
        let share = (total > 0 && entryMetric > 0) ? Double(entryMetric) / Double(total) : 0
        let entryCategory = entry.resolvedCategory
        let barColor: Color = isMarked
            ? palette.review
            : (entry.scanStatus == .unavailable
                ? Color.gray
                : (store.colorByCategory ? palette.categoryColor(for: entryCategory) : palette.chartColor(at: index)))

        return HStack(spacing: 12) {
            // Mark / lock indicator button
            Button {
                if let refusal, !isMarked {
                    appState.showToast(refusal)
                } else {
                    handleToggleMark(entry)
                }
            } label: {
                ZStack {
                    if isMarked {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.review)
                    } else if refusal != nil {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textMuted.opacity(0.75))
                    } else {
                        Image(systemName: "circle")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(palette.textMuted)
                    }
                }
                .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help(
                isMarked
                    ? (markState == .markedDirectly ? "点击或按空格取消标记" : "上级目录已标记删除")
                    : (refusal ?? "点击或按空格标记删除")
            )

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

                    if !entry.isAggregate {
                        DiskCategoryBadgeView(category: entryCategory, compact: true)
                    }

                    if markState == .markedDirectly {
                        Text("待删除")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(palette.review)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.review.opacity(0.18)))
                    } else if case .coveredByAncestor = markState {
                        Text("已随上级标记")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.review)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.review.opacity(0.14)))
                    }

                    if entry.scanStatus != .complete {
                        Text(entry.scanStatus.displayName)
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(palette.review)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.review.opacity(0.15)))
                    }
                    if entry.cleanable && !entry.isExternalVolume && !isMarked {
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

            Spacer(minLength: 8)

            if entry.scanStatus != .unavailable {
                GeometryReader { g in
                    let w = (g.size.width.isFinite && g.size.width > 0) ? g.size.width : 0
                    let safeShare = share.isFinite ? min(max(share, 0), 1) : 0
                    ZStack(alignment: .leading) {
                        Capsule().fill(palette.bgSubtleSurface)
                        Capsule()
                            .fill(barColor)
                            .frame(width: min(w, max(w > 0 ? 4 : 0, w * safeShare)))
                    }
                }
                .frame(width: 90, height: 6)
            }

            Text(entry.scanStatus == .unavailable ? "无法测量" : measureMode.format(entryMetric))
                .font(.system(size: 13.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(entry.scanStatus == .unavailable ? palette.textMuted : palette.textPrimary)
                .frame(width: 104, alignment: .trailing)

            Button {
                TerminalHandoff.revealInFinder(path: entry.path)
            } label: {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("在访达中显示")

            if entry.isDir && !entry.isAggregate {
                Button {
                    hoveredEntry = nil
                    store.drillDown(to: entry)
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
                .fill(
                    isMarked
                        ? palette.review.opacity(colorScheme == .dark ? 0.16 : 0.12)
                        : ((isHovered || isSelected) ? palette.accentEnd.opacity(0.16) : palette.bgSubtleSurface.opacity(0.5))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isSelected
                                ? palette.accentCyan.opacity(0.85)
                                : (isMarked ? palette.review.opacity(0.45) : Color.clear),
                            lineWidth: isSelected ? 1.5 : 1
                        )
                )
        )
        .contentShape(Rectangle())
        .onHover { hovering in
            if hovering {
                hoveredEntry = entry
            } else if hoveredEntry?.id == entry.id {
                hoveredEntry = nil
            }
        }
        // Stage p15: Click to select; click selected again (or double-click) immediately enters directory!
        .onTapGesture {
            if isSelected && entry.isDir && !entry.isAggregate {
                hoveredEntry = nil
                store.drillDown(to: entry)
            } else {
                store.selectedEntry = entry
            }
        }
        .contextMenu {
            if entry.isDir && !entry.isAggregate {
                Button {
                    hoveredEntry = nil
                    store.drillDown(to: entry)
                } label: {
                    Label("进入目录", systemImage: "folder")
                }
            }

            if markState == .markedDirectly {
                Button {
                    handleToggleMark(entry)
                } label: {
                    Label("取消标记", systemImage: "xmark.circle")
                }
            } else if let reason = refusal {
                Button {
                    appState.showToast(reason)
                } label: {
                    Label("无法标记：\(reason)", systemImage: "lock.fill")
                }
            } else {
                Button {
                    handleToggleMark(entry)
                } label: {
                    Label("标记删除", systemImage: "trash")
                }
            }

            if store.markedCount > 0 {
                Divider()
                Button {
                    store.showingReviewSheet = true
                } label: {
                    Label("待删除 \(store.markedCount) 项 · \(store.markedTotalDisplay)…", systemImage: "checklist")
                }
            }

            if !entry.isAggregate && !entry.path.isEmpty {
                Divider()
                Button {
                    TerminalHandoff.revealInFinder(path: entry.path)
                } label: {
                    Label("在访达中显示", systemImage: "magnifyingglass")
                }
            }
        }
    }

    // MARK: - Keyboard Navigation & Zoom Actions (Stage p15)

    private func handleKeyboardAction(_ action: AnalyzeKeyboardMonitor.Action) {
        switch action {
        case .spaceMark:
            handleSpaceKeyMark()
        case .arrow(let direction):
            handleArrowSelection(direction)
        case .enterDirectory:
            handleEnterSelectedDirectory()
        case .ascendParent:
            hoveredEntry = nil
            appState.analyzeStore.navigateUp()
        case .zoomIn:
            zoomTreemapIn()
        case .zoomOut:
            zoomTreemapOut()
        case .zoomReset:
            resetTreemapZoom()
        }
    }

    private func handleArrowSelection(_ direction: AnalyzeArrowDirection) {
        let store = appState.analyzeStore
        guard let snapshot = store.snapshot else { return }

        if store.displayMode == .treemap {
            let bounds = CGRect(
                origin: .zero,
                size: CGSize(
                    width: max(200, treemapViewportSize.width),
                    height: max(180, treemapViewportSize.height)
                )
            )
            let tiles = SquarifiedTreemap.layout(
                entries: snapshot.entries,
                in: bounds,
                maxTiles: 40,
                measureMode: store.effectiveMeasureMode
            )
            if let next = AnalyzeKeyboardSelectionNavigator.moveInTreemap(
                currentID: store.selectedEntry?.id,
                direction: direction,
                tiles: tiles
            ) {
                store.selectedEntry = next
                hoveredEntry = nil
            }
        } else {
            let entries = store.currentListPage.entries
            if let next = AnalyzeKeyboardSelectionNavigator.moveInList(
                currentID: store.selectedEntry?.id,
                direction: direction,
                entries: entries
            ) {
                store.selectedEntry = next
                hoveredEntry = nil
            }
        }
    }

    private func handleEnterSelectedDirectory() {
        let store = appState.analyzeStore
        guard let selected = store.selectedEntry else { return }
        if selected.isDir && !selected.isAggregate {
            hoveredEntry = nil
            store.drillDown(to: selected)
        } else if selected.isAggregate {
            appState.showToast("聚合项包含多个较小项目，请切换至下方列表分页查看")
        }
    }

    private func zoomTreemapIn() {
        let store = appState.analyzeStore
        guard store.displayMode == .treemap else { return }
        var next = store.camera
        next.zoomIn(in: treemapViewportSize)
        store.camera = next
    }

    private func zoomTreemapOut() {
        let store = appState.analyzeStore
        guard store.displayMode == .treemap else { return }
        var next = store.camera
        next.zoomOut(in: treemapViewportSize)
        store.camera = next
    }

    private func resetTreemapZoom() {
        let store = appState.analyzeStore
        guard store.displayMode == .treemap else { return }
        var next = store.camera
        next.reset()
        store.camera = next
    }

    private func handleSpaceKeyMark() {
        let store = appState.analyzeStore
        guard let target = hoveredEntry ?? store.selectedEntry else {
            appState.showToast("请先悬停或点击选中一个色块或列表项，再按空格键标记删除")
            return
        }
        handleToggleMark(target)
    }

    private func handleToggleMark(_ entry: AnalyzeEntry) {
        let outcome = appState.analyzeStore.toggleMark(for: entry)
        switch outcome {
        case .marked(let item, let subsumed):
            if subsumed > 0 {
                appState.showToast("已标记「\(item.name)」，并自动合并了 \(subsumed) 个已标记子项")
            }
        case .unmarked:
            break
        case .refused(let reason):
            appState.showToast(reason)
        }
    }

    private func presentMoveToTrashConfirmation() {
        let store = appState.analyzeStore
        guard let request = store.buildMoveToTrashConfirmationRequest() else { return }
        store.showingReviewSheet = false
        // Brief handoff delay prevents macOS sheet dismissal/presentation collision.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
            appState.requestConfirmation(request) {
                store.executeConfirmedMoveToTrash()
            }
        }
    }

    private func presentPermanentDeleteConfirmation() {
        let store = appState.analyzeStore
        guard !store.markedItems.isEmpty else { return }
        store.showingReviewSheet = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.10) {
            store.showingPermanentDeleteSheet = true
        }
    }

    private func quickRootButton(_ title: String, path: String?, palette: MolePalette) -> some View {
        let active = appState.analyzeStore.currentPath == path
        return Button(title) {
            hoveredEntry = nil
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
}
