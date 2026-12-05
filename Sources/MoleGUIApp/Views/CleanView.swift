import MoleCore
import SwiftUI

struct CleanView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var appState: AppState

    @State private var showRawLog = false
    @State private var celebrateScale: CGFloat = 0.92

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        @Bindable var store = appState.cleanStore

        VStack(spacing: 0) {
            MoleScrollContainer {
                VStack(alignment: .leading, spacing: 18) {
                    PageHeaderView(
                        title: "系统清理",
                        subtitle: "通过 mo clean --dry-run 扫描用户级缓存、日志与开发工具残留，确认后再执行清理"
                    ) {
                        MoleToggleChip(title: "详细风险分析", isOn: $store.useDebugFlag)
                            .disabled(store.isScanning || store.isExecuting)

                        if store.isScanning || store.isExecuting {
                            Button {
                                store.cancel()
                            } label: {
                                Label("取消", systemImage: "xmark")
                            }
                            .buttonStyle(SecondaryGlassButtonStyle())
                        }

                        Button {
                            store.startDryRunScan()
                        } label: {
                            Label(store.isScanning ? "扫描中…" : "重新扫描", systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(PrimaryGradientButtonStyle())
                        .disabled(store.isScanning || store.isExecuting)
                    }

                    // Prominent Preview Mode Banner (DESIGN.md 4.3)
                    if store.isExecuting {
                        GlassCard(padding: 16, cornerRadius: 16, accentTint: palette.accentOrange) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    MoleSpinner(size: 16)
                                    Text("正在执行用户级清理（mo clean）…")
                                        .font(.system(size: 14, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    Text("不会触碰 /Volumes，不使用 sudo")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textSecondary)
                                }
                                FlowingProgressBar()
                            }
                        }
                    } else if let result = store.executionResult {
                        celebrationCard(result: result, palette: palette)
                    } else {
                        PreviewModeBanner(
                            message: "当前为预览模式（mo clean --dry-run），不会删除任何文件。Mole 1.75 不支持单独勾选子分类，点击底部「开始清理…」并在确认弹窗中二次确认后将清理以下全部用户级项目。"
                        )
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

                    if store.isScanning {
                        GlassCard(padding: 16, cornerRadius: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    MoleSpinner(size: 16)
                                    Text("正在流式扫描可清理分类…")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    if let report = store.report {
                                        Text("已发现 \(report.totalCategoryCount) 项 · \(ByteSizeParser.formatDecimal(report.measuredTotalBytes))")
                                            .font(.system(size: 12, weight: .medium))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.accentCyan)
                                    }
                                }
                                FlowingProgressBar()
                            }
                        }
                    }

                    // Mole Notes / Whitelist Info
                    if let report = store.report, (!report.notes.isEmpty || report.whitelistSummary != nil) {
                        GlassCard(padding: 14, cornerRadius: 14) {
                            VStack(alignment: .leading, spacing: 6) {
                                if let wl = report.whitelistSummary {
                                    Label(MoleMessageLocalizer.localizeWhitelist(wl), systemImage: "checkmark.shield.fill")
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(palette.safe)
                                }
                                ForEach(report.notes, id: \.self) { note in
                                    Label(MoleMessageLocalizer.localizeCleanNote(note), systemImage: "info.circle")
                                        .font(.system(size: 12))
                                        .foregroundStyle(palette.textSecondary)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }

                    // Sections List
                    if let report = store.report {
                        if report.sections.isEmpty && !store.isScanning {
                            GlassCard(padding: 28, cornerRadius: 18) {
                                VStack(spacing: 10) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 36))
                                        .foregroundStyle(palette.safe)
                                    Text("未发现可清理项目")
                                        .font(.system(size: 17, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                    Text("你的 Mac 用户级缓存与日志非常整洁。")
                                        .font(.system(size: 13))
                                        .foregroundStyle(palette.textSecondary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else {
                            ForEach(report.sections) { section in
                                cleanSectionCard(section: section, palette: palette)
                            }
                        }
                    }

                    // Collapsible Raw Terminal Log
                    TerminalLogCard(
                        title: store.isExecuting ? "实时清理日志" : "Mole 原始输出日志",
                        logText: store.liveLog,
                        isRunning: store.isScanning || store.isExecuting,
                        isExpanded: $showRawLog
                    )
                }
                .padding(26)
            }

            // Fixed Bottom Action Bar (DESIGN.md 4.3)
            bottomActionBar(palette: palette)
        }
    }

    private func celebrationCard(result: CleanExecutionResult, palette: MolePalette) -> some View {
        GlassCard(padding: 22, cornerRadius: 20, accentTint: result.failures.isEmpty ? palette.safe : palette.review) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 20) {
                    SquircleIcon(
                        symbol: result.failures.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                        colors: result.failures.isEmpty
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
                            Text(result.failures.isEmpty ? "清理完成" : "清理完成（含部分跳过/失败）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(result.failures.isEmpty ? palette.safe : palette.review)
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

    private func cleanSectionCard(section: CleanSection, palette: MolePalette) -> some View {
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
        let report = store.report
        let totalText = report.map { ByteSizeParser.formatDecimal($0.measuredTotalBytes, includePlus: $0.hasUnmeasuredItems) } ?? "--"

        return HStack(spacing: 16) {
            if let result = store.executionResult {
                VStack(alignment: .leading, spacing: 2) {
                    Text("本次清理已完成（永久删除，不可撤销）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.safe)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("已释放 \(result.removedText)")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                        Text("已刷新磁盘容量与历史记录，点击右侧可重新扫描")
                            .font(.system(size: 12))
                            .foregroundStyle(palette.textMuted)
                    }
                }

                Spacer()

                Button {
                    store.startDryRunScan()
                } label: {
                    Label("重新扫描", systemImage: "arrow.clockwise")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .disabled(store.isScanning || store.isExecuting)
            } else {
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
