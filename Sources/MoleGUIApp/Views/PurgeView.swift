import MoleCore
import SwiftUI

struct PurgeView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var showRawLog = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.purgeStore

        VStack(spacing: 0) {
            MoleScrollContainer {
                VStack(alignment: .leading, spacing: 18) {
                    PageHeaderView(
                        title: "项目构建产物清理",
                        subtitle: "通过 mo purge --dry-run 扫描开发目录中的旧 build / node_modules / target 等构建缓存"
                    ) {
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

                    if let result = store.executionResult {
                        GlassCard(padding: 20, cornerRadius: 18, accentTint: result.failures.isEmpty ? palette.safe : palette.review) {
                            VStack(alignment: .leading, spacing: 12) {
                                HStack(spacing: 16) {
                                    SquircleIcon(
                                        symbol: result.failures.isEmpty ? "checkmark.seal.fill" : "exclamationmark.triangle.fill",
                                        colors: result.failures.isEmpty
                                            ? [Color(hex: 0x22B573), Color(hex: 0x3DD6F5)]
                                            : [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)],
                                        size: 50,
                                        iconScale: 0.48
                                    )
                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 8) {
                                            Text("项目构建产物清理完成")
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

                    if store.isScanning || store.isExecuting {
                        GlassCard(padding: 16, cornerRadius: 16) {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack {
                                    MoleSpinner(size: 16)
                                    Text(store.isExecuting ? "正在执行 mo purge --yes…" : "正在扫描常见开发目录（大型代码仓库可能耗时较长，可随时取消）…")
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

                    TerminalLogCard(
                        title: "Mole Purge 原始输出日志",
                        logText: store.liveLog,
                        isRunning: store.isScanning || store.isExecuting,
                        isExpanded: $showRawLog
                    )
                }
                .padding(26)
            }

            // Bottom Action Bar
            HStack(spacing: 14) {
                if let result = store.executionResult {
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
    }
}
