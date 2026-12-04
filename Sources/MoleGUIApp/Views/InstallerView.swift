import MoleCore
import SwiftUI

struct InstallerView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState
    @State private var showRawLog = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.installerStore

        VStack(spacing: 0) {
            MoleScrollContainer {
                VStack(alignment: .leading, spacing: 18) {
                    PageHeaderView(
                        title: "安装包扫描",
                        subtitle: "通过 mo installer --dry-run 查找下载与缓存目录中遗留的 .dmg / .pkg / .iso / .zip 安装包"
                    ) {
                        if store.isScanning {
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
                        .disabled(store.isScanning)
                    }

                    PreviewModeBanner(
                        message: "Mole 1.75 的安装包删除仅支持交互式终端选择（无非交互 --yes 参数），因此本页提供只读扫描预览、访达定位以及一键在终端中运行 mo installer。",
                        badgeText: "只读预览"
                    )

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
                                    ProgressView().controlSize(.small)
                                    Text("正在扫描遗留安装包…")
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
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.system(size: 34))
                                        .foregroundStyle(palette.safe)
                                    Text("未发现遗留安装包文件")
                                        .font(.system(size: 16, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                }
                                .frame(maxWidth: .infinity)
                            }
                        } else if !report.items.isEmpty {
                            GlassCard(padding: 18, cornerRadius: 18) {
                                VStack(alignment: .leading, spacing: 12) {
                                    HStack {
                                        Text("发现的安装包（\(report.items.count) 个）")
                                            .font(.system(size: 15.5, weight: .bold))
                                            .foregroundStyle(palette.textPrimary)
                                        Spacer()
                                        Text("合计 \(ByteSizeParser.formatDecimal(report.totalBytes))")
                                            .font(.system(size: 15, weight: .bold, design: .rounded))
                                            .monospacedDigit()
                                            .foregroundStyle(palette.accentCyan)
                                    }
                                    Divider().overlay(palette.cardBorder)
                                    VStack(spacing: 8) {
                                        ForEach(report.items) { item in
                                            HStack(spacing: 12) {
                                                SquircleIcon(
                                                    symbol: iconForInstaller(item.fileName),
                                                    colors: [Color(hex: 0x16A394), Color(hex: 0x3DD6F5)],
                                                    size: 32,
                                                    iconScale: 0.45
                                                )
                                                VStack(alignment: .leading, spacing: 2) {
                                                    Text(item.fileName)
                                                        .font(.system(size: 13.5, weight: .semibold))
                                                        .foregroundStyle(palette.textPrimary)
                                                        .lineLimit(1)
                                                    Text("来源目录：\(item.source)")
                                                        .font(.system(size: 11.5))
                                                        .foregroundStyle(palette.textSecondary)
                                                }
                                                Spacer()
                                                Text(item.sizeText)
                                                    .font(.system(size: 13.5, weight: .bold, design: .rounded))
                                                    .monospacedDigit()
                                                    .foregroundStyle(palette.textPrimary)
                                                if let path = item.resolvedPath {
                                                    Button {
                                                        TerminalHandoff.revealInFinder(path: path)
                                                    } label: {
                                                        Label("访达", systemImage: "folder")
                                                            .font(.system(size: 11.5, weight: .medium))
                                                    }
                                                    .buttonStyle(SecondaryGlassButtonStyle())
                                                }
                                            }
                                            .padding(.horizontal, 12)
                                            .padding(.vertical, 8)
                                            .background(
                                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                    .fill(palette.bgSubtleSurface.opacity(0.6))
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }

                    TerminalLogCard(
                        title: "Mole Installer 原始输出",
                        logText: store.liveLog,
                        isRunning: store.isScanning,
                        isExpanded: $showRawLog
                    )
                }
                .padding(26)
            }

            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("已发现安装包总计")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                    Text(store.report.map { ByteSizeParser.formatDecimal($0.totalBytes) } ?? "--")
                        .font(.system(size: 21, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.textPrimary)
                }
                Spacer()
                Button {
                    TerminalHandoff.copyAndOpenTerminal(command: "mo installer")
                    appState.showToast("已复制 mo installer 并打开终端，请在终端中勾选删除")
                } label: {
                    Label("在终端中清理安装包", systemImage: "terminal.fill")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
            }
            .padding(.horizontal, 26)
            .padding(.vertical, 14)
            .background(.ultraThinMaterial)
            .overlay(alignment: .top) { Divider().overlay(palette.cardBorder) }
        }
    }

    private func iconForInstaller(_ name: String) -> String {
        let lower = name.lowercased()
        if lower.hasSuffix(".dmg") { return "opticaldiscdrive.fill" }
        if lower.hasSuffix(".pkg") { return "shippingbox.fill" }
        if lower.hasSuffix(".zip") || lower.hasSuffix(".xip") { return "doc.zipper" }
        return "archivebox.fill"
    }
}
