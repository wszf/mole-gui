import AppKit
import MoleCore
import SwiftUI

struct CleanView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var forceReduceMotion
    @Bindable var appState: AppState

    @State private var showRawLog = false
    @State private var showAllNotes = false
    @State private var celebrateScale: CGFloat = 0.92

    private var reduceMotion: Bool {
        systemReduceMotion || forceReduceMotion
    }

    private var cleanScrollResetToken: String {
        let store = appState.cleanStore
        let selID = store.selectionResult.map { "\($0.movedCount)-\($0.movedBytes)-\($0.wasCancelled)-\($0.mode.rawValue)" }
        let execID = store.executionResult.map { "\($0.removedBytes)-\($0.itemsRemoved ?? 0)-\($0.wasCancelled)" }
        return OperationPageScrollToken.clean(
            showsProgress: store.showsOperationProgressStage,
            selectionResultID: selID,
            executionResultID: execID,
            isScanning: store.isScanning,
            snapshotDate: store.snapshot?.scannedAt
        )
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        @Bindable var store = appState.cleanStore

        VStack(spacing: 0) {
            // Pinned Page Header (never scrolls off-screen across preview, progress, and result states)
            PageHeaderView(
                title: "系统清理",
                subtitle: store.showsOperationProgressStage
                    ? (store.isExecutingFullMoleClean
                        ? "正在通过 Mole 执行用户级清理，实时解析清理进度与释放空间"
                        : "正在处理你勾选的清理项目，可随时点击取消并在当前文件完成后安全停止")
                    : "扫描用户级缓存、日志与开发工具残留，可按分类全选或逐项勾选后再安全清理"
            ) {
                if !store.showsOperationProgressStage {
                    MoleToggleChip(title: "详细风险分析", isOn: $store.useDebugFlag)
                        .disabled(store.isScanning || store.isExecuting)
                }

                if store.isScanning || store.isVerifyingWithMole {
                    Button {
                        store.cancel()
                    } label: {
                        Label(store.isScanning ? "取消扫描" : "取消核验", systemImage: "xmark")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                }

                if !store.showsOperationProgressStage {
                    Button {
                        store.startDryRunScan(loadCacheFirst: false)
                    } label: {
                        Label(store.isScanning ? "扫描中…" : "重新扫描", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(store.isScanning || store.isExecuting)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            .padding(.bottom, 12)

            MoleScrollContainer(resetID: cleanScrollResetToken) {
                VStack(alignment: .leading, spacing: 16) {
                    // First-class Cleaning-In-Progress Page State (replaces the item checklist completely)
                    if store.showsOperationProgressStage, let progress = store.executionProgress {
                        let style: OperationDeletionStyle = (store.isExecutingFullMoleClean || store.executionMode == .permanentDelete)
                            ? .permanent
                            : .trash
                        let stageTitle: String = {
                            if store.isExecutingFullMoleClean {
                                return "正在执行用户级清理（mo clean）"
                            }
                            return store.executionMode == .moveToTrash
                                ? "正在将所选项目移至废纸篓"
                                : "正在逐项永久删除所选文件"
                        }()
                        let stageSubtitle: String = {
                            if store.isExecutingFullMoleClean {
                                return "不会触碰外接磁盘 /Volumes，不使用 sudo 管理员权限"
                            }
                            return store.executionMode == .moveToTrash
                                ? "正在后台安全移入系统废纸篓，界面保持流畅响应，完成后支持一键撤销"
                                : "正在后台逐项复核安全规则并永久删除，未勾选项目保持原样"
                        }()

                        OperationProgressStage(
                            title: stageTitle,
                            subtitle: stageSubtitle,
                            style: style,
                            progress: progress,
                            completion: store.completionTransition,
                            isCancelling: store.isCancellingExecution,
                            compact: false,
                            itemUnitLabel: store.isExecutingFullMoleClean ? "类" : "项",
                            onCancel: store.completionTransition == nil ? {
                                store.requestCancelExecution()
                            } : nil
                        )
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))

                        // Collapsible live terminal log remains accessible below the hero stage
                        TerminalLogCard(
                            title: "实时清理日志",
                            logText: store.liveLog,
                            isRunning: store.isExecuting,
                            isExpanded: $showRawLog
                        )
                    } else {
                        // Result / Preview Banner
                        if let selResult = store.selectionResult {
                            CleanSelectionResultCard(
                                result: selResult,
                                restoreResult: store.restoreResult,
                                isRestoring: store.isRestoring,
                                isBackgroundRescanning: store.isBackgroundRescanning,
                                onRevealInTrash: {
                                    revealTrashedItems(selResult)
                                },
                                onUndoRestore: {
                                    store.restoreLastTrashedSelection {
                                        Task { await appState.statusStore.refreshOnce() }
                                    }
                                },
                                onEmptyTrash: {
                                    appState.requestEmptyTrashConfirmation()
                                },
                                onRescan: {
                                    store.startDryRunScan()
                                }
                            )
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8)))
                        } else if let result = store.executionResult {
                            celebrationCard(result: result, palette: palette)
                                .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8)))
                        } else {
                            // Single unified status banner with fixed structure so transitioning between
                            // stale cache -> streaming scan -> Mole verification -> verified never causes
                            // abrupt vertical content shifts.
                            cleanUnifiedStatusBanner(store: store, palette: palette)
                        }

                        if let error = store.errorMessage {
                            GlassCard(padding: 14, cornerRadius: 14, accentTint: palette.caution) {
                                HStack(spacing: 10) {
                                    Image(systemName: "exclamationmark.triangle.fill")
                                        .foregroundStyle(palette.caution)
                                    Text(error)
                                        .font(.system(size: 13))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                }
                            }
                        }

                        // Mole Notes / Whitelist Info (compact collapsible when >2 notes)
                        if let report = store.report, (!report.notes.isEmpty || report.whitelistSummary != nil) {
                            GlassCard(padding: 12, cornerRadius: 14) {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 10) {
                                        if let wl = report.whitelistSummary {
                                            Label(MoleMessageLocalizer.localizeWhitelist(wl), systemImage: "checkmark.shield.fill")
                                                .font(.system(size: 12.5, weight: .medium))
                                                .foregroundStyle(palette.safe)
                                        } else if let firstNote = report.notes.first {
                                            Label(MoleMessageLocalizer.localizeCleanNote(firstNote), systemImage: "info.circle")
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.textSecondary)
                                                .lineLimit(1)
                                        }
                                        Spacer()
                                        if !report.notes.isEmpty {
                                            Button {
                                                showAllNotes.toggle()
                                            } label: {
                                                HStack(spacing: 4) {
                                                    Text(showAllNotes ? "收起说明" : "扫描说明（\(report.notes.count) 条）")
                                                        .font(.system(size: 11.5, weight: .medium))
                                                    Image(systemName: showAllNotes ? "chevron.up" : "chevron.down")
                                                        .font(.system(size: 10, weight: .bold))
                                                }
                                                .foregroundStyle(palette.textSecondary)
                                            }
                                            .buttonStyle(.plain)
                                        }
                                    }

                                    if showAllNotes {
                                        ForEach(report.notes, id: \.self) { note in
                                            Label(MoleMessageLocalizer.localizeCleanNote(note), systemImage: "info.circle")
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }

                        // Per-Item Selection Mode vs Legacy Fallback
                        if store.hasPerItemSelection {
                            if let snap = store.snapshot, snap.isEmpty && !store.isScanning {
                                emptyCleanCard(palette: palette)
                            } else {
                                CleanSelectionToolbar(store: store)

                                let sections = store.filteredSections()
                                if sections.isEmpty {
                                    GlassCard(padding: 24, cornerRadius: 16) {
                                        VStack(spacing: 8) {
                                            Image(systemName: "line.3.horizontal.decrease.circle")
                                                .font(.system(size: 28))
                                                .foregroundStyle(palette.textMuted)
                                            Text("没有匹配的清理项目")
                                                .font(.system(size: 15, weight: .bold))
                                                .foregroundStyle(palette.textPrimary)
                                            Text("请尝试调整搜索关键词或关闭「只看已勾选」筛选。")
                                                .font(.system(size: 12.5))
                                                .foregroundStyle(palette.textSecondary)
                                        }
                                        .frame(maxWidth: .infinity)
                                    }
                                } else {
                                    LazyVStack(spacing: 14) {
                                        ForEach(sections) { filteredSection in
                                            CleanSelectionSectionCard(filteredSection: filteredSection, store: store)
                                        }
                                    }
                                }
                            }
                        } else if let report = store.report {
                            if report.sections.isEmpty && !store.isScanning {
                                emptyCleanCard(palette: palette)
                            } else {
                                ForEach(report.sections) { section in
                                    legacyCleanSectionCard(section: section, palette: palette)
                                }
                            }
                        }

                        // Next-step quick links when result card is displayed without a checklist below (avoids empty void)
                        if (store.executionResult != nil || (store.selectionResult != nil && !store.hasPerItemSelection)) && !store.isScanning {
                            cleanPostResultNextStepsCard(palette: palette)
                        }

                        // Collapsible Raw Terminal Log
                        TerminalLogCard(
                            title: "Mole 原始输出日志",
                            logText: store.liveLog,
                            isRunning: store.isScanning,
                            isExpanded: $showRawLog
                        )
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 4)
                .padding(.bottom, 22)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: store.showsOperationProgressStage)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: store.selectionResult != nil)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: store.executionResult != nil)
            }
            .frame(minHeight: 0, maxHeight: .infinity)

            // Sticky Bottom Action Bar (DESIGN.md 4.3; slim cancel/status bar during active execution)
            bottomActionBar(palette: palette)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }

    private func cleanUnifiedStatusBanner(store: CleanStore, palette: MolePalette) -> some View {
        let accent: Color = {
            if store.isShowingStaleCache {
                return palette.review
            }
            switch store.verificationState {
            case .verified(let summary):
                return summary.lockedItemCount > 0 ? palette.review : palette.safe
            case .verificationFailed:
                return store.effectiveReadyBeforeVerificationCount > 0 ? palette.review : palette.caution
            case .verifyingWithMole:
                return store.effectiveReadyBeforeVerificationCount > 0 ? palette.safe : palette.accentCyan
            case .scanningFastPreview, .staleCache, .idle:
                return palette.accentCyan
            }
        }()

        let isBusy = store.isScanning || store.isVerifyingWithMole

        return GlassCard(padding: 14, cornerRadius: 14, accentTint: accent) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    if isBusy && !reduceMotion {
                        MoleSpinner(size: 15)
                    } else {
                        Image(systemName: statusBannerSymbol(store: store))
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(accent)
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text(statusBannerTitle(store: store))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text(statusBannerSubtitle(store: store))
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 8)

                    if store.isScanning {
                        let done = min(store.completedSectionCount, store.totalExpectedSectionCount)
                        let total = max(1, store.totalExpectedSectionCount)
                        Text("已完成 \(done)/\(total) 分类")
                            .font(.system(size: 11.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.accentCyan)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(palette.accentCyan.opacity(0.14)))
                    } else if store.isShowingStaleCache {
                        Text("缓存预览 · 暂不可清理")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.review)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(Capsule().fill(palette.review.opacity(0.15)))
                    } else if case .verifyingWithMole = store.verificationState {
                        let readyCount = store.effectiveReadyBeforeVerificationCount
                        let pendingCount = store.effectivePendingVerificationCount
                        let badgeText: String = {
                            if readyCount > 0 && pendingCount > 0 {
                                return "可立即清理 \(readyCount) · 核验中 \(pendingCount)"
                            } else if readyCount > 0 {
                                return "可立即清理 \(readyCount) 项 · 复核中"
                            } else {
                                return "后台安全核验中"
                            }
                        }()
                        Text(badgeText)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(readyCount > 0 ? palette.safe : palette.accentCyan)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(
                                    (readyCount > 0 ? palette.safe : palette.accentCyan).opacity(0.14)
                                )
                            )
                    } else if case .verified(let summary) = store.verificationState {
                        let label = summary.lockedItemCount > 0
                            ? "已核验 \(summary.verifiedItemCount) 项 · 锁定 \(summary.lockedItemCount) 项"
                            : "Mole 已核验 \(summary.verifiedItemCount) 项"
                        Text(label)
                            .font(.system(size: 11, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(summary.lockedItemCount > 0 ? palette.review : palette.safe)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule().fill(
                                    (summary.lockedItemCount > 0 ? palette.review : palette.safe).opacity(0.14)
                                )
                            )
                    } else if case .verificationFailed = store.verificationState {
                        Button {
                            store.retryMoleVerification()
                        } label: {
                            Label("重试安全核验", systemImage: "arrow.clockwise")
                                .font(.system(size: 11.5, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                    }
                }

                // Fixed-height 4pt progress rail keeps card height identical across scanning,
                // verifying, and completed states (prevents upward content shift).
                Group {
                    if store.isScanning {
                        let fraction = Double(min(store.completedSectionCount, store.totalExpectedSectionCount))
                            / Double(max(1, store.totalExpectedSectionCount))
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(palette.bgSubtleSurface)
                                Capsule()
                                    .fill(palette.accentGradient)
                                    .frame(width: max(geo.size.width * max(0.08, fraction), 18))
                                    .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: fraction)
                            }
                        }
                        .frame(height: 4)
                    } else if store.isVerifyingWithMole {
                        FlowingProgressBar()
                            .frame(height: 4)
                    } else {
                        Capsule()
                            .fill(accent.opacity(0.28))
                            .frame(height: 4)
                    }
                }
            }
        }
    }

    private func statusBannerSymbol(store: CleanStore) -> String {
        if store.isShowingStaleCache {
            return "clock.arrow.circlepath"
        }
        switch store.verificationState {
        case .verified(let summary):
            return summary.lockedItemCount > 0 ? "checkmark.shield.fill" : "checkmark.seal.fill"
        case .verificationFailed:
            return "exclamationmark.shield.fill"
        case .verifyingWithMole, .scanningFastPreview, .staleCache, .idle:
            return "eye.fill"
        }
    }

    private func statusBannerTitle(store: CleanStore) -> String {
        if store.isShowingStaleCache {
            let stamp = store.staleCacheScannedAt.map { formatCacheTimestamp($0) } ?? "较早时间"
            if store.isScanning {
                return "上次扫描于 \(stamp) · 正在后台刷新"
            }
            return "上次扫描于 \(stamp) · 缓存预览（不可直接清理）"
        }
        if store.isScanning {
            if let snap = store.snapshot, !snap.isEmpty {
                return "正在并行扫描剩余分类 · 已发现 \(snap.totalPrimaryItemCount) 项（\(ByteSizeParser.formatDecimal(snap.totalMeasuredBytes))）"
            }
            return "正在原生并行扫描可清理分类与逐项清单…"
        }
        switch store.verificationState {
        case .verifyingWithMole:
            let readyCount = store.effectiveReadyBeforeVerificationCount
            let readySize = ByteSizeParser.formatDecimal(store.effectiveReadyBeforeVerificationBytes)
            let pendingCount = store.effectivePendingVerificationCount
            if readyCount > 0 && pendingCount > 0 {
                return "可立即清理 \(readyCount) 项 · \(readySize)；\(pendingCount) 项等待 Mole 核验"
            } else if readyCount > 0 {
                return "可立即清理 \(readyCount) 项 · \(readySize)（后台 Mole 正在复核）"
            } else if pendingCount > 0 {
                return "快速预览已完成 · \(pendingCount) 项等待 Mole 核验"
            }
            if let dur = store.lastFastMetrics?.totalDuration {
                return String(format: "快速预览已完成（%.2f 秒）· 正在后台通过 Mole 安全核验", dur)
            }
            return "快速预览已完成 · 正在后台通过 Mole 安全核验"
        case .verified(let summary):
            let verifiedSize = ByteSizeParser.formatDecimal(store.effectiveExecutableBytes)
            if summary.lockedItemCount > 0 {
                return "已完成 Mole 权威安全核验 · \(summary.verifiedItemCount) 项可清理（\(verifiedSize)），\(summary.lockedItemCount) 项已锁定"
            }
            return "已完成 Mole 权威安全核验 · \(summary.verifiedItemCount) 项可清理（\(verifiedSize)）"
        case .verificationFailed:
            let readyCount = store.effectiveReadyBeforeVerificationCount
            if readyCount > 0 {
                let readySize = ByteSizeParser.formatDecimal(store.effectiveReadyBeforeVerificationBytes)
                return "可立即清理 \(readyCount) 项 · \(readySize)；\(store.effectiveUnverifiedCount) 项因核验未完成已锁定"
            }
            return "后台 Mole 安全核验未完成 · 为确保安全暂禁止清理"
        case .staleCache(let at):
            return "上次扫描于 \(formatCacheTimestamp(at)) · 正在后台刷新"
        case .scanningFastPreview, .idle:
            return "当前为预览模式，不会删除任何文件"
        }
    }

    private func statusBannerSubtitle(store: CleanStore) -> String {
        if store.isShowingStaleCache {
            return "当前展示上次保存的只读快照，新扫描结果将自动替换；刷新完成后安全规则项将立即可清理。"
        }
        if store.isScanning {
            if !store.completedSectionTitles.isEmpty {
                let recent = store.completedSectionTitles.suffix(3).joined(separator: "、")
                return "已就绪：\(recent)；可先行浏览与展开分组，快速扫描完成后明确安全项即可立即清理。"
            }
            return "当前为只读预览扫描，不会删除任何文件；已完成分类会实时流式展示。"
        }
        switch store.verificationState {
        case .verifyingWithMole:
            let readyCount = store.effectiveReadyBeforeVerificationCount
            let pendingCount = store.effectivePendingVerificationCount
            if readyCount > 0 && pendingCount > 0 {
                return "已匹配 Mole 明确安全缓存/日志规则的条目可直接点击「清理所选」；其余 \(pendingCount) 项启发式或项目目录项等待后台核验后解锁。"
            } else if readyCount > 0 {
                return "已匹配 Mole 明确安全规则，可立即点击「清理所选」；后台仍在同步运行 Mole 复核。"
            }
            return "当前条目均属启发式或项目目录项，等待后台 Mole 1.75.0 干跑核验确认后自动解锁。"
        case .verified(let summary):
            if summary.lockedItemCount > 0 {
                let extra = summary.moleSkippedSlowRoots ? "（含超时跳过目录）" : ""
                return "\(summary.lockedItemCount) 项未被 Mole 列出\(extra)已锁定；安全缓存默认勾选，默认移至废纸篓。"
            }
            return "只处理已勾选项目，未勾选将保留；默认移至废纸篓（可恢复），确认弹窗可切换永久删除。"
        case .verificationFailed(let reason):
            if store.effectiveReadyBeforeVerificationCount > 0 {
                return "\(reason)。明确安全规则项仍可立即清理；其余模糊/项目类路径已锁定，可点击右侧重试核验。"
            }
            return "\(reason)。请点击右侧「重试安全核验」或「重新扫描」。"
        case .staleCache, .scanningFastPreview, .idle:
            return "只会处理你勾选的项目；安全缓存默认已勾选，「谨慎」项目默认不勾选。"
        }
    }

    private func formatCacheTimestamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = Calendar.current.isDateInToday(date) ? "HH:mm" : "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func cleanPostResultNextStepsCard(palette: MolePalette) -> some View {
        GlassCard(padding: 16, cornerRadius: 16) {
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("清理后建议操作")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                    Text("磁盘可用空间与历史记录已同步刷新，你可继续查看磁盘分布或按需清理项目产物。")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 8)
                HStack(spacing: 8) {
                    Button {
                        appState.selectedPage = .overview
                    } label: {
                        Label("磁盘概览", systemImage: "gauge.with.dots.needle.33percent")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Button {
                        appState.selectedPage = .analyze
                    } label: {
                        Label("磁盘分析", systemImage: "square.grid.2x2.fill")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Button {
                        appState.selectedPage = .history
                    } label: {
                        Label("历史记录", systemImage: "clock.arrow.circlepath")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }
            }
        }
    }

    private func revealTrashedItems(_ result: CleanSelectionResult) {
        let urls = result.trashURLs.filter { FileManager.default.fileExists(atPath: $0.path) }
        if !urls.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(Array(urls.prefix(20)))
        } else {
            let trashURL = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".Trash")
            NSWorkspace.shared.open(trashURL)
        }
    }

    private func emptyCleanCard(palette: MolePalette) -> some View {
        GlassCard(padding: 28, cornerRadius: 18) {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(palette.safe)
                Text("没有可清理项目")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
                Text("你的 Mac 用户级缓存与日志非常整洁。")
                    .font(.system(size: 13))
                    .foregroundStyle(palette.textSecondary)
            }
            .frame(maxWidth: .infinity)
        }
    }

    private func celebrationCard(result: CleanExecutionResult, palette: MolePalette) -> some View {
        let isCleanSuccess = result.failures.isEmpty && !result.wasCancelled
        return GlassCard(padding: 22, cornerRadius: 20, accentTint: isCleanSuccess ? palette.safe : palette.review) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 20) {
                    SquircleIcon(
                        symbol: result.wasCancelled
                            ? "pause.circle.fill"
                            : (result.failures.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"),
                        colors: isCleanSuccess
                            ? [Color(hex: 0x22B573), Color(hex: 0x3DD6F5)]
                            : [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                        size: 56,
                        iconScale: 0.50
                    )
                    .scaleEffect(reduceMotion ? 1.0 : celebrateScale)
                    .onAppear {
                        guard !reduceMotion else { return }
                        celebrateScale = 0.85
                        withAnimation(.spring(response: 0.5, dampingFraction: 0.6)) {
                            celebrateScale = 1.0
                        }
                    }

                    VStack(alignment: .leading, spacing: 5) {
                        HStack(spacing: 8) {
                            Text(
                                result.wasCancelled
                                    ? "清理已取消（部分清理已完成）"
                                    : (result.failures.isEmpty ? "清理完成" : "清理完成（含部分跳过/失败）")
                            )
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(isCleanSuccess ? palette.safe : palette.review)
                            Text("永久删除 · 不进废纸篓 · 不可撤销")
                                .font(.system(size: 10.5, weight: .bold))
                                .foregroundStyle(palette.accentOrange)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(palette.accentOrange.opacity(0.15)))
                        }
                        Text("已释放 \(result.removedText)")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)

                        HStack(spacing: 16) {
                            if let before = result.freeSpaceBefore {
                                Text("清理前可用：\(ByteSizeParser.formatDecimal(before))")
                            }
                            if let afterText = result.freeSpaceAfterText {
                                Text("清理后可用：\(afterText)")
                                    .foregroundStyle(palette.accentCyan)
                            }
                            if let items = result.itemsRemoved {
                                Text("共清理 \(items) 项")
                            }
                        }
                        .font(.system(size: 12.5, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                    }

                    Spacer()

                    Button {
                        appState.cleanStore.startDryRunScan()
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                }

                if !result.failures.isEmpty {
                    Divider().overlay(palette.cardBorder)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("执行期间报告的失败/跳过项（\(result.failures.count) 项）")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(palette.review)
                        ForEach(result.failures.prefix(6), id: \.self) { fail in
                            Text("• \(fail)")
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(2)
                        }
                    }
                }
            }
        }
    }

    private func legacyCleanSectionCard(section: CleanSection, palette: MolePalette) -> some View {
        GlassCard(padding: 18, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .center) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(MoleMessageLocalizer.localizeSectionTitle(section.title))
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text(section.title)
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textMuted)
                    }
                    Spacer()
                    if section.nothingToClean || section.items.isEmpty {
                        Label("无需清理", systemImage: "checkmark.circle.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.safe)
                    } else {
                        Text(ByteSizeParser.formatDecimal(section.totalBytes, includePlus: section.items.contains(where: \.wouldCleanOnly)))
                            .font(.system(size: 16, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.accentCyan)
                    }
                }

                if !section.items.isEmpty {
                    Divider().overlay(palette.cardBorder)

                    VStack(spacing: 8) {
                        ForEach(section.items) { item in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        let localizedName = MoleMessageLocalizer.localizeCategoryTitle(item.name)
                                        HStack(spacing: 6) {
                                            Text(localizedName)
                                                .font(.system(size: 13.5, weight: .semibold))
                                                .foregroundStyle(palette.textPrimary)
                                            if localizedName != item.name {
                                                Text(item.name)
                                                    .font(.system(size: 11))
                                                    .foregroundStyle(palette.textMuted)
                                            }
                                        }
                                        if let detail = item.riskDetail {
                                            Text(detail)
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(palette.textMuted)
                                                .lineLimit(1)
                                        }
                                    }

                                    Spacer()

                                    if let count = item.itemCount {
                                        Text("\(count) 项")
                                            .font(.system(size: 11.5, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textSecondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(Capsule(style: .continuous).fill(palette.bgSubtleSurface))
                                    }

                                    SafetyBadge(level: item.riskLevel)

                                    Text(item.sizeText)
                                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .foregroundStyle(item.wouldCleanOnly ? palette.textSecondary : palette.textPrimary)
                                        .frame(minWidth: 82, alignment: .trailing)
                                }

                                if !item.keptNotes.isEmpty {
                                    VStack(alignment: .leading, spacing: 2) {
                                        ForEach(item.keptNotes.prefix(3), id: \.self) { kept in
                                            Text("已自动保护：\(kept)")
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(palette.textMuted)
                                                .lineLimit(1)
                                                .truncationMode(.middle)
                                        }
                                    }
                                    .padding(.leading, 8)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .fill(palette.bgSubtleSurface.opacity(colorScheme == .dark ? 0.55 : 0.7))
                            )
                        }
                    }
                }
            }
        }
    }

    private func bottomActionBar(palette: MolePalette) -> some View {
        let store = appState.cleanStore

        return HStack(spacing: 16) {
            if store.showsOperationProgressStage, let progress = store.executionProgress {
                HStack(spacing: 10) {
                    if store.completionTransition != nil {
                        Image(systemName: store.completionTransition?.wasCancelled == true ? "pause.circle.fill" : "checkmark.circle.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(store.completionTransition?.wasCancelled == true ? palette.review : palette.safe)
                    } else if !reduceMotion {
                        MoleSpinner(size: 15)
                    } else {
                        Circle()
                            .fill(palette.accentCyan)
                            .frame(width: 8, height: 8)
                    }
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(
                            store.completionTransition?.title
                                ?? (store.isCancellingExecution
                                    ? "正在当前项目完成后安全停止…"
                                    : (store.isExecutingFullMoleClean ? "正在执行 mo clean（永久删除）" : "正在处理已选清理项目"))
                        )
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)

                        HStack(spacing: 8) {
                            if progress.total > 0 {
                                Text("已处理 \(progress.completed) / \(progress.total) \(store.isExecutingFullMoleClean ? "类" : "项")")
                            }
                            if progress.totalBytes > 0 {
                                Text("· \(progress.processedBytesText) / \(progress.totalBytesText)")
                            } else if progress.processedBytes > 0 {
                                Text("· 已处理 \(progress.processedBytesText)")
                            }
                            Text("· 已用时 \(progress.formattedElapsed)")
                        }
                        .font(.system(size: 11.5))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                    }
                }

                Spacer()

                Label("不触碰 /Volumes · 不使用 sudo", systemImage: "checkmark.shield.fill")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(palette.textSecondary)
            } else if store.selectionResult != nil || store.executionResult != nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.selectionResult != nil ? "本次清理已完成" : "本次清理已完成（永久删除，不可撤销）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.safe)
                    Text("已刷新磁盘容量与历史记录，点击右侧可重新扫描")
                        .font(.system(size: 12))
                        .foregroundStyle(palette.textMuted)
                }

                Spacer()

                Button {
                    store.startDryRunScan()
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .disabled(store.isScanning || store.isExecuting)
            } else if store.hasPerItemSelection {
                let selectedCount = store.effectiveSelectedCount
                let unselectedCount = store.effectiveUnselectedCount
                let cautionCount = store.effectiveSelectedCautionCount
                let pendingCount = store.effectivePendingVerificationCount
                let unverifiedCount = store.effectiveUnverifiedCount
                let sizeText = ByteSizeParser.formatDecimal(
                    store.effectiveSelectedBytes,
                    includePlus: store.effectiveSelectedHasUnmeasured
                )
                let canClean = store.canExecuteSelection
                let cleanButtonTitle: String = {
                    if store.isShowingStaleCache {
                        return "等待刷新完成"
                    }
                    if store.isScanning {
                        return "扫描中…"
                    }
                    if canClean {
                        return "清理所选…"
                    }
                    if store.isVerifyingWithMole {
                        return "等待核验…"
                    }
                    if case .verificationFailed = store.verificationState {
                        return "等待核验通过"
                    }
                    return "清理所选…"
                }()

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("已选 \(selectedCount) 项 · \(sizeText)")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(reduceMotion ? .identity : .numericText())
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: selectedCount)
                            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: store.effectiveSelectedBytes)
                            .foregroundStyle(palette.textPrimary)

                        if cautionCount > 0 {
                            Label("含 \(cautionCount) 项谨慎", systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.review)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(palette.review.opacity(0.16)))
                        }

                        if pendingCount > 0 && !store.isShowingStaleCache {
                            Label("\(pendingCount) 项等待 Mole 核验", systemImage: "lock.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(palette.bgSubtleSurface))
                        }

                        if unverifiedCount > 0 {
                            Label("锁定 \(unverifiedCount) 项未核验", systemImage: "lock.shield.fill")
                                .font(.system(size: 11.5, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 2.5)
                                .background(Capsule().fill(palette.bgSubtleSurface))
                        }
                    }

                    Text(
                        store.isShowingStaleCache
                            ? "缓存快照仅供预览不可清理，请等待后台刷新完成"
                            : (store.isVerifyingWithMole
                                ? (canClean
                                    ? "未选 \(unselectedCount) 项将保留 · 明确安全项可立即移至废纸篓，\(pendingCount) 项等待 Mole 核验暂已锁定"
                                    : "未选 \(unselectedCount) 项将保留 · 等待后台 Mole 安全核验完成后解锁")
                                : "未选 \(unselectedCount) 项将保留 · 默认移至废纸篓（可在确认弹窗切换永久删除）")
                    )
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)
                }

                Spacer()

                Button {
                    store.startDryRunScan(loadCacheFirst: false)
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .disabled(store.isScanning || store.isExecuting)

                Button {
                    guard let req = store.buildSelectionConfirmationRequest() else { return }
                    let freeBefore = appState.statusStore.snapshot?.primaryDisk?.free
                    appState.requestConfirmationWithMode(req) { usePermanent in
                        let mode: CleanExecutionMode = usePermanent ? .permanentDelete : .moveToTrash
                        appState.cleanStore.executeConfirmedSelection(mode: mode, freeSpaceBefore: freeBefore) {
                            Task {
                                await appState.statusStore.refreshOnce()
                                appState.historyStore.load()
                            }
                        }
                    }
                } label: {
                    Label(cleanButtonTitle, systemImage: canClean ? "sparkles" : "lock.shield")
                }
                .buttonStyle(DestructiveGradientButtonStyle())
                .disabled(!canClean)
            } else {
                // Fallback when per-item snapshot is unavailable
                let report = store.report
                let totalText = report.map { ByteSizeParser.formatDecimal($0.measuredTotalBytes, includePlus: $0.hasUnmeasuredItems) } ?? "--"

                VStack(alignment: .leading, spacing: 2) {
                    Text("预计可释放总计")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(totalText)
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                        if let report {
                            Text("共 \(report.totalCategoryCount) 个分类 · 永久删除")
                                .font(.system(size: 12))
                                .foregroundStyle(palette.textMuted)
                        }
                    }
                }

                Spacer()

                Button {
                    guard let req = store.buildConfirmationRequest() else { return }
                    let freeBefore = appState.statusStore.snapshot?.primaryDisk?.free
                    appState.requestConfirmation(req) {
                        showRawLog = true
                        appState.cleanStore.executeConfirmedClean(freeSpaceBefore: freeBefore) {
                            Task {
                                await appState.statusStore.refreshOnce()
                                appState.historyStore.load()
                            }
                        }
                    }
                } label: {
                    Label("开始清理…", systemImage: "sparkles")
                }
                .buttonStyle(DestructiveGradientButtonStyle())
                .disabled(!store.canStartClean)
            }
        }
        .padding(.horizontal, 26)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) {
            Divider().overlay(palette.cardBorder)
        }
    }
}
