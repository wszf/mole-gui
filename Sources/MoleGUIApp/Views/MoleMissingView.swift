import SwiftUI

struct MoleMissingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    @State private var showInstallLog = true

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        ScrollView {
            VStack(spacing: 24) {
                GlassCard(padding: 32, cornerRadius: 22) {
                    VStack(spacing: 18) {
                        SquircleIcon(
                            symbol: "terminal.fill",
                            colors: [palette.accentStart, palette.accentEnd, palette.accentCyan],
                            size: 64,
                            iconScale: 0.46
                        )

                        Text("未检测到 Mole CLI")
                            .font(.system(size: 24, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.textPrimary)

                        Text("MoleGUI 默认内置开箱即用的 Mole 运行时，但当前未找到可用的内置运行时，且系统中也未检测到 mo。若应用包不完整或已损坏，请重新下载完整版 MoleGUI；若是源码开发者构建，请先运行 ./Scripts/fetch-mole.sh 再运行 ./Scripts/build.sh，或通过 Homebrew 安装 Mole。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 540)

                        if let reason = appState.bundledPreparation?.unavailableReason {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.accentOrange)
                                Text(reason)
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.accentOrange)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(palette.accentOrange.opacity(0.10))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                                            .strokeBorder(palette.accentOrange.opacity(0.28), lineWidth: 1)
                                    )
                            )
                        }

                        VStack(spacing: 8) {
                            commandCopyBox(
                                command: "brew install mole",
                                label: "Homebrew 安装：",
                                palette: palette
                            )
                            commandCopyBox(
                                command: "./Scripts/fetch-mole.sh && ./Scripts/build.sh",
                                label: "开发者构建：",
                                palette: palette
                            )
                        }

                        HStack(spacing: 12) {
                            Button {
                                appState.installMoleViaHomebrew()
                            } label: {
                                Label(appState.isInstallingViaBrew ? "正在通过 Homebrew 安装…" : "使用 Homebrew 安装 Mole", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(PrimaryGradientButtonStyle())
                            .disabled(appState.isInstallingViaBrew)

                            Button {
                                Task { await appState.bootstrap() }
                            } label: {
                                Label("重新检测", systemImage: "arrow.clockwise")
                            }
                            .buttonStyle(SecondaryGlassButtonStyle())

                            Button {
                                appState.selectedPage = .settings
                            } label: {
                                Text("指定路径…")
                            }
                            .buttonStyle(SecondaryGlassButtonStyle())
                        }
                    }
                    .frame(maxWidth: .infinity)
                }

                if !appState.brewInstallLog.isEmpty {
                    TerminalLogCard(
                        title: "Homebrew 安装输出",
                        logText: appState.brewInstallLog,
                        isRunning: appState.isInstallingViaBrew,
                        isExpanded: $showInstallLog
                    )
                }
            }
            .padding(32)
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity)
        }
    }

    private func commandCopyBox(command: String, label: String, palette: MolePalette) -> some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color(hex: 0xABA4BC))
            Text(command)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(Color(hex: 0xE4E9F5))
                .textSelection(.enabled)
            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
                appState.showToast("已复制 \(command)")
            } label: {
                Image(systemName: "doc.on.doc")
                    .foregroundStyle(palette.accentCyan)
            }
            .buttonStyle(.plain)
            .help("复制命令")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color(hex: 0x09071A))
        )
    }
}
