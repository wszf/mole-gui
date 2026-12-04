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

                        Text("MoleGUI 是开源命令行工具 Mole 的原生 macOS 图形界面。请先通过 Homebrew 安装 Mole CLI，或在「设置」中指定自定义的 mo 可执行文件路径。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 480)

                        HStack(spacing: 12) {
                            Text("brew install mole")
                                .font(.system(size: 14, weight: .semibold, design: .monospaced))
                                .foregroundStyle(Color(hex: 0xE4E9F5))
                                .textSelection(.enabled)
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString("brew install mole", forType: .string)
                                appState.showToast("已复制 brew install mole")
                            } label: {
                                Image(systemName: "doc.on.doc")
                                    .foregroundStyle(palette.accentCyan)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(hex: 0x09071A))
                        )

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
}
