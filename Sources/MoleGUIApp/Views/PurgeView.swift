import MoleCore
import SwiftUI

struct PurgeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var forceReduceMotion
    @Bindable var appState: AppState
    @State private var showRawLog = false

    private var reduceMotion: Bool {
        systemReduceMotion || forceReduceMotion
    }

    private var purgeScrollResetToken: String {
        let store = appState.purgeStore
        let execID = store.executionResult.map { "\($0.removedBytes)-\($0.removedCount)-\($0.wasCancelled)" }
        return OperationPageScrollToken.purge(
            showsProgress: store.showsOperationProgressStage,
            executionResultID: execID,
            isScanning: store.isScanning,
            reportItemCount: store.report?.items.count ?? 0
        )
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.purgeStore

        VStack(spacing: 0) {
            // Pinned Page Header (stays visible at top across preview, progress, and result states)
            PageHeaderView(
                title: "项目构建产物清理",
                subtitle: store.showsOperationProgressStage
                    ? "正在执行 mo purge --yes 永久删除旧构建目录，可随时安全终止进程"
                    : "通过 mo purge --dry-run 扫描开发目录中的旧 build / node_modules / target 等构建缓存"
            ) {
                if store.isScanning {
                    Button {
                        store.cancel()
                    } label: {
                        Label("取消扫描", systemImage: "xmark")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                }

                if !store.showsOperationProgressStage {
                    Button {
                        store.startDryRunScan()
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

            MoleScrollContainer(resetID: purgeScrollResetToken) {
                VStack(alignment: .leading, spacing: 18) {
                    if store.showsOperationProgressStage, let progress = store.executionProgress {
                        OperationProgressStage(
                            title: "正在永久清理项目构建产物",
                            subtitle: "mo purge --yes · 自动跳过近期活跃项目与云同步目录（永久删除，不进废纸篓）",
                            style: .permanent,
                            progress: progress,
                            completion: store.completionTransition,
                            isCancelling: store.isCancellingExecution,
                            compact: false,
                            itemUnitLabel: "个目录",
                            onCancel: store.completionTransition == nil ? {
                                store.requestCancelExecution()
                            } : nil
                        )
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))

                        TerminalLogCard(
                            title: "Mole Purge 实时输出日志",
                            logText: store.liveLog,
                            isRunning: store.isExecuting,
                            isExpanded: $showRawLog
                        )
                    } else {
                        if let result = store.executionResult {
                            let isCleanSuccess = result.failures.isEmpty && !result.wasCancelled
                            GlassCard(padding: 20, cornerRadius: 18, accentTint: isCleanSuccess ? palette.safe : palette.review) {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack(spacing: 16) {
                                        SquircleIcon(
                                            symbol: result.wasCancelled
                                                ? "pause.circle.fill"
                                                : (result.failures.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"),
                                            colors: isCleanSuccess
                                                ? [Color(hex: 0x22B573), Color(hex: 0x3DD6F5)]
                                                : [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                                            size: 50,
                                            iconScale: 0.48
                                        )
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 8) {
                                                Text(result.wasCancelled ? "项目清理已取消（部分已完成）" : "项目构建产物清理完成")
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
                                                .font(.system(size: 28, weight: .bold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.textPrimary)
                                            HStack(spacing: 14) {
                                                if result.removedCount > 0 {
                                                    Text("共清理 \(result.removedCount) 个构建目录")
                                                }
                                                if let before = result.freeSpaceBefore {
                                                    Text("清理前可用：\(ByteSizeParser.formatDecimal(before))")
                                                }
                                                if let after = result.freeSpaceAfterText {
                                                    Text("清理后可用：\(after)")
                                                        .foregroundStyle(palette.accentCyan)
                                                }
                                            }
                                            .font(.system(size: 12))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.textSecondary)
                                        }
                                        Spacer()
                                        Button {
                                            store.startDryRunScan()
                                        } label: {
                                            Label("重新扫描", systemImage: "arrow.clockwise")
                                        }
                                        .buttonStyle(PrimaryGradientButtonStyle())
                                    }

                                    if !result.failures.isEmpty {
                                        Divider().overlay(palette.cardBorder)
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text("失败或跳过项（\(result.failures.count) 项）")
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
                            .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 8)))
                        } else {
                            PreviewModeBanner(
                                message: "当前为预览模式（mo purge --dry-run），不会删除任何项目目录。确认清理将执行 mo purge --yes 永久删除非活跃项目的构建产物；如需逐项挑选，请点击「在终端中选择」。"
                            )
                        }

                        if let error = store.errorMessage {
                            GlassCard(padding: 14, cornerRadius: 14, accentTint: palette.caution) {
                                Label(error, systemImage: "exclamationmark.triangle.fill")
                                    .foregroundStyle(palette.caution)
                            }
                        }

                        if store.isScanning {
                            GlassCard(padding: 16, cornerRadius: 16) {
                                VStack(alignment: .leading, spacing: 10) {
                                    HStack {
                                        MoleSpinner(size: 16)
                                        Text("正在扫描常见开发目录（大型代码仓库可能耗时较长，可随时取消）…")
                                            .font(.system(size: 13.5, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Spacer()
                                    }
                                    FlowingProgressBar()
                                }
                            }
                        }

                        if let report = store.report {
                            if report.items.isEmpty && !store.isScanning {
                                GlassCard(padding: 28, cornerRadius: 18) {
                                    VStack(spacing: 10) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .font(.system(size: 34))
                                            .foregroundStyle(palette.safe)
                                        Text("未发现可清理的旧构建产物")
                                            .font(.system(size: 16, weight: .bold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text("近期活跃项目与受白名单保护的目录已自动跳过。")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.textSecondary)
                                    }
                                    .frame(maxWidth: .infinity)
                                }
                            } else if !report.items.isEmpty {
                                GlassCard(padding: 18, cornerRadius: 18) {
                                    VStack(alignment: .leading, spacing: 12) {
                                        HStack {
                                            Text("可清理的构建产物（\(report.items.count) 项）")
                                                .font(.system(size: 15.5, weight: .bold))
                                                .foregroundStyle(palette.textPrimary)
                                            Spacer()
                                            Text("合计 \(ByteSizeParser.formatDecimal(report.totalMeasuredBytes))")
                                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.accentCyan)
                                        }
                                        Divider().overlay(palette.cardBorder)
                                        VStack(spacing: 8) {
                                            ForEach(report.items) { item in
                                                HStack(spacing: 12) {
                                                    Image(systemName: "folder.badge.minus")
                                                        .foregroundStyle(item.isExternalVolume ? palette.review : palette.accentOrange)
                                                    VStack(alignment: .leading, spacing: 2) {
                                                        Text(item.path)
                                                            .font(.system(size: 12.5, weight: .medium, design: .monospaced))
                                                            .foregroundStyle(palette.textPrimary)
                                                            .lineLimit(1)
                                                            .truncationMode(.middle)
                                                        if item.isExternalVolume {
                                                            Text("外接卷·只读保护")
                                                                .font(.system(size: 11))
                                                                .foregroundStyle(palette.review)
                                                        }
                                                    }
                                                    Spacer()
                                                    Text(item.sizeText)
                                                        .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                                        .monospacedDigit()
                                                        .foregroundStyle(palette.textPrimary)
                                                    Button {
                                                        TerminalHandoff.revealInFinder(path: item.path)
                                                    } label: {
                                                        Image(systemName: "folder")
                                                            .foregroundStyle(palette.textSecondary)
                                                    }
                                                    .buttonStyle(.plain)
                                                    .help("在访达中显示")
                                                }
                                                .padding(.horizontal, 12)
                                                .padding(.vertical, 8)
                                                .background(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .fill(palette.bgSubtleSurface.opacity(0.6))
                                                )
                                            }
                                        }
                                    }
                                }
                            }

                            if !report.skippedItems.isEmpty {
                                GlassCard(padding: 16, cornerRadius: 16) {
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("已自动跳过的目录（\(report.skippedItems.count) 项）")
                                            .font(.system(size: 13.5, weight: .bold))
                                            .foregroundStyle(palette.textSecondary)
                                        ForEach(report.skippedItems) { skip in
                                            HStack {
                                                Text(skip.path)
                                                    .font(.system(size: 12, design: .monospaced))
                                                    .foregroundStyle(palette.textSecondary)
                                                    .lineLimit(1)
                                                    .truncationMode(.middle)
                                                Spacer()
                                                Text(skip.skippedReason ?? "已保护")
                                                    .font(.system(size: 11.5))
                                                    .foregroundStyle(palette.review)
                                            }
                                        }
                                    }
                                }
                            }
                        }

                        if store.executionResult != nil && store.report == nil && !store.isScanning {
                            GlassCard(padding: 16, cornerRadius: 16) {
                                HStack(spacing: 14) {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text("清理后建议操作")
                                            .font(.system(size: 13.5, weight: .bold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text("已同步刷新磁盘空间与历史记录，可返回概览查看释放效果或重新扫描开发目录。")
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
                                    }
                                }
                            }
                        }

                        TerminalLogCard(
                            title: "Mole Purge 原始输出日志",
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
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.28), value: store.executionResult != nil)
            }
            .frame(minHeight: 0, maxHeight: .infinity)

            // Bottom Action Bar
            HStack(spacing: 14) {
                if store.showsOperationProgressStage, let progress = store.executionProgress {
                    HStack(spacing: 10) {
                        if store.completionTransition == nil {
                            MoleSpinner(size: 15)
                        } else {
                            Image(systemName: store.completionTransition?.wasCancelled == true ? "pause.circle.fill" : "checkmark.circle.fill")
                                .foregroundStyle(store.completionTransition?.wasCancelled == true ? palette.review : palette.safe)
                        }
                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(store.completionTransition?.title ?? "正在永久删除项目构建产物（mo purge --yes）")
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Text("已用时 \(progress.formattedElapsed) · 已处理 \(progress.completed) 个目录")
                                .font(.system(size: 11.5))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                        }
                    }
                    Spacer()
                    Label("不触碰 /Volumes · 不使用 sudo", systemImage: "checkmark.shield.fill")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(palette.textSecondary)
                } else if let result = store.executionResult {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("本次项目清理已完成（永久删除，不可撤销）")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.safe)
                        Text("已释放 \(result.removedText)")
                            .font(.system(size: 20, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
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
                        Text("预计可释放构建产物")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                        Text(store.report.map { ByteSizeParser.formatDecimal($0.totalMeasuredBytes) } ?? "--")
                            .font(.system(size: 21, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    }
                    Spacer()

                    Button {
                        TerminalHandoff.copyAndOpenTerminal(command: "mo purge")
                        appState.showToast("已复制 mo purge 并打开终端，可逐项勾选清理")
                    } label: {
                        Label("在终端中选择", systemImage: "terminal")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())

                    Button {
                        guard let req = store.buildConfirmationRequest() else { return }
                        let freeBefore = appState.statusStore.snapshot?.primaryDisk?.free
                        appState.requestConfirmation(req) {
                            showRawLog = true
                            appState.purgeStore.executeConfirmedPurge(freeSpaceBefore: freeBefore) {
                                Task {
                                    await appState.statusStore.refreshOnce()
                                    appState.historyStore.load()
                                }
                            }
                        }
                    } label: {
                        Label("清理全部预览产物…", systemImage: "flame.fill")
                    }
                    .buttonStyle(DestructiveGradientButtonStyle())
                    .disabled(!store.canStartPurge)
                }
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider().overlay(palette.cardBorder) }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
    }
}
