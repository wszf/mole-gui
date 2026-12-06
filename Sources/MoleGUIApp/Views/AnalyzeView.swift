import AppKit
import MoleCore
import SwiftUI

/// Scoped macOS keyboard monitor that captures bare Space key presses on Disk Analysis
/// without requiring explicit focus on a tile or row, and never interferes with TextFields or modal sheets.
private struct AnalyzeSpaceKeyMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onSpacePressed: @MainActor () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(isEnabled: isEnabled, onSpacePressed: onSpacePressed)
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        context.coordinator.install()
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isEnabled = isEnabled
        context.coordinator.onSpacePressed = onSpacePressed
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.uninstall()
    }

    final class Coordinator {
        var isEnabled: Bool
        var onSpacePressed: @MainActor () -> Void
        private var monitor: Any?

        init(isEnabled: Bool, onSpacePressed: @escaping @MainActor () -> Void) {
            self.isEnabled = isEnabled
            self.onSpacePressed = onSpacePressed
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled else { return event }
                // Bare Space key (keyCode 49), ignoring repeats with modifiers
                guard event.keyCode == 49 else { return event }
                let forbiddenModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift]
                guard event.modifierFlags.intersection(forbiddenModifiers).isEmpty else { return event }

                // Local NSEvent monitors always run on the main thread; check keyWindow safely on MainActor.
                let shouldPassThrough: Bool = MainActor.assumeIsolated {
                    if let keyWindow = NSApp.keyWindow {
                        if !keyWindow.sheets.isEmpty { return true }
                        if let responder = keyWindow.firstResponder,
                           responder is NSTextView || responder is NSTextField {
                            return true
                        }
                    }
                    return false
                }
                if shouldPassThrough { return event }

                let handler = self.onSpacePressed
                Task { @MainActor in
                    handler()
                }
                return nil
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
    enum DisplayMode: String, CaseIterable, Identifiable {
        case treemap = "矩形树图"
        case list = "列表"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    @Bindable var appState: AppState

    @State private var displayMode: DisplayMode = .treemap
    @State private var hoveredEntry: AnalyzeEntry?

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.analyzeStore
        let snapshot = store.snapshot
        let effectiveMode = store.effectiveMeasureMode
        let scrollResetToken = OperationPageScrollToken.analyze(
            showsProgress: store.showsOperationProgressStage,
            removalResultID: store.removalResult?.id,
            currentPath: store.currentPath
        )

        VStack(spacing: 0) {
            // Pinned Page Header (p10 invariant: never scrolls out of viewport)
            PageHeaderView(
                title: "磁盘空间分析",
                subtitle: "原生并发引擎扫描目录空间；双击目录深入分析，空格键或右键标记待删除"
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
                        store.cancelScanOnly()
                    } label: {
                        Label("取消扫描", systemImage: "xmark")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }

                Button {
                    store.scan(path: store.currentPath, forceRefresh: true)
                } label: {
                    Label(store.isScanning ? "扫描中…" : "重新分析", systemImage: "arrow.clockwise")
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
                    .help("更多选项（含清空废纸篓）")
                }
            }
            .padding(.horizontal, 26)
            .padding(.top, 22)
            .padding(.bottom, 10)

            // Pinned Measure-Mode & View-Mode Control Strip (Stage p14)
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
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.accentCyan)
                        if let duration = store.lastNativeScanDuration {
                            Text(String(format: "原生扫描 · %.2fs", duration))
                                .font(.system(size: 11, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                        } else {
                            Text("原生扫描")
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

                MoleSegmentedPicker(options: DisplayMode.allCases, selection: $displayMode)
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
                        // Breadcrumbs + Quick Roots Bar
                        breadcrumbsCard(store: store, palette: palette)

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
                                            store.cancelScanOnly()
                                        } label: {
                                            Label("取消扫描", systemImage: "xmark")
                                        }
                                        .buttonStyle(SecondaryGlassButtonStyle())
                                        .padding(.top, 4)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            }
                        } else if let snapshot {
                            let activeTotal = snapshot.totalMetricValue(for: effectiveMode)
                            if displayMode == .treemap {
                                // Main Treemap Card
                                GlassCard(padding: 14, cornerRadius: 20) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        TreemapCanvasView(
                                            entries: snapshot.entries,
                                            measureMode: effectiveMode,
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
                                        .frame(height: 360)

                                        // Interactive Tooltip / Inspector Strip
                                        inspectorStrip(
                                            entry: hoveredEntry ?? store.selectedEntry ?? snapshot.entries.first,
                                            total: activeTotal,
                                            measureMode: effectiveMode,
                                            palette: palette
                                        )
                                    }
                                }
                            }

                            // Entries List Card
                            GlassCard(padding: 18, cornerRadius: 18) {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text(displayMode == .list ? "目录与文件明细（按空格键标记待删除）" : "最大占用明细（双击目录可下钻 · 空格键标记）")
                                            .font(.system(size: 15, weight: .bold))
                                            .foregroundStyle(palette.textPrimary)
                                        Spacer()
                                        Text("共 \(snapshot.entries.count) 项 · \(effectiveMode.rawValue) \(effectiveMode.format(activeTotal, includePlus: snapshot.hasIncompleteTotal))")
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textSecondary)
                                    }

                                    Divider().overlay(palette.cardBorder)

                                    VStack(spacing: 7) {
                                        ForEach(Array(snapshot.entries.enumerated()), id: \.element.id) { idx, entry in
                                            analyzeRow(
                                                entry: entry,
                                                index: idx,
                                                total: activeTotal,
                                                measureMode: effectiveMode,
                                                palette: palette
                                            )
                                        }
                                    }
                                }
                            }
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
                AnalyzeSpaceKeyMonitor(
                    isEnabled: appState.selectedPage == .analyze
                        && !store.showingReviewSheet
                        && !store.showingPermanentDeleteSheet
                        && !store.showingUnreadablePathsSheet
                        && !store.showsOperationProgressStage
                        && appState.pendingConfirmation == nil
                        && !appState.showingEmptyTrashSheet
                ) {
                    handleSpaceKeyMark()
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
                        Text("正在使用原生并发引擎扫描目录…")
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
                    Text("使用 macOS getattrlistbulk 批量读取 · 自动去重硬链接、跳过云端占位与跨卷边界")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                        .lineLimit(1)
                    Spacer()
                    Button {
                        store.cancelScanOnly()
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
                Text("正在刷新目录扫描 · \(DiskMeasureMode.formatCount(progress.scannedFiles)) 个文件 · \(ByteSizeParser.formatDecimal(progress.scannedAllocatedBytes)) · \(progress.formattedElapsed)")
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
                store.cancelScanOnly()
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

    // MARK: - Breadcrumbs Bar

    private func breadcrumbsCard(store: AnalyzeStore, palette: MolePalette) -> some View {
        GlassCard(padding: 12, cornerRadius: 14) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    ForEach(Array(store.pathStack.enumerated()), id: \.offset) { index, path in
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(palette.textMuted)
                        }
                        let isLast = index == store.pathStack.count - 1
                        Button {
                            hoveredEntry = nil
                            store.navigateToBreadcrumb(index: index)
                        } label: {
                            Text(breadcrumbTitle(for: path))
                                .font(.system(size: 12.5, weight: isLast ? .bold : .medium))
                                .foregroundStyle(isLast ? palette.textPrimary : palette.textSecondary)
                                .lineLimit(1)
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

                Spacer(minLength: 8)

                HStack(spacing: 6) {
                    quickRootButton("总览", path: nil, palette: palette)
                    quickRootButton("主目录", path: NSHomeDirectory(), palette: palette)
                    quickRootButton("应用程序", path: "/Applications", palette: palette)
                    quickRootButton("资源库", path: "\(NSHomeDirectory())/Library", palette: palette)
                }
            }
        }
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

                Image(systemName: entry.isAggregate ? "square.stack.3d.down.right.fill" : (entry.isDir ? "folder.fill" : "doc.fill"))
                    .foregroundStyle(markState.isMarked ? palette.review : palette.accentCyan)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 8) {
                        Text(entry.name)
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)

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
                Text("悬停或点击色块查看详情，按空格键标记删除，双击文件夹可下钻分析")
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
        let barColor: Color = isMarked
            ? palette.review
            : (entry.scanStatus == .unavailable ? Color.gray : palette.chartColor(at: index))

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

            if entry.isDir {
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
                        : ((isHovered || isSelected) ? palette.accentEnd.opacity(0.14) : palette.bgSubtleSurface.opacity(0.5))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isMarked
                                ? palette.review.opacity(0.45)
                                : (isSelected ? palette.accentCyan.opacity(0.50) : Color.clear),
                            lineWidth: 1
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
        .onTapGesture(count: 2) {
            if entry.isDir {
                hoveredEntry = nil
                store.drillDown(to: entry)
            }
        }
        .onTapGesture(count: 1) {
            store.selectedEntry = entry
        }
        .contextMenu {
            if entry.isDir {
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

            Divider()
            Button {
                TerminalHandoff.revealInFinder(path: entry.path)
            } label: {
                Label("在访达中显示", systemImage: "magnifyingglass")
            }
        }
    }

    // MARK: - Actions & Helpers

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

    private func breadcrumbTitle(for path: String?) -> String {
        guard let path else { return "全盘概览" }
        if path == "/" { return "/" }
        return (path as NSString).lastPathComponent
    }
}
