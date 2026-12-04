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

                    PreviewModeBanner(
                        message: "当前为预览模式（mo purge --dry-run），不会删除任何项目目录。确认清理将执行 mo purge --yes 永久删除非活跃项目的构建产物；如需逐项挑选，请点击「在终端中选择」。"
                    )

                    if let msg = store.executionCompleteMessage {
                        GlassCard(padding: 16, cornerRadius: 16, accentTint: palette.safe) {
                            HStack(spacing: 12) {
                                Image(systemName: "checkmark.seal.fill")
                                    .font(.system(size: 22))
                                    .foregroundStyle(palette.safe)
                                Text(msg)
                                    .font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                                Spacer()
                            }
                        }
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
                                    ProgressView().controlSize(.small)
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
                    appState.requestConfirmation(req) {
                        showRawLog = true
                        appState.purgeStore.executeConfirmedPurge {
                            Task { await appState.statusStore.refreshOnce() }
                        }
                    }
                } label: {
                    Label("清理全部预览产物…", systemImage: "flame.fill")
                }
                .buttonStyle(DestructiveGradientButtonStyle())
                .disabled(store.isScanning || store.isExecuting || (store.report?.items.isEmpty ?? true))
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider().overlay(palette.cardBorder) }
        }
    }
}
