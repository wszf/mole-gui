import SwiftUI

struct MoleMissingView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    @State private var showDiagnostics = false

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        MoleScrollContainer {
            VStack(spacing: 24) {
                GlassCard(padding: 32, cornerRadius: 22) {
                    VStack(spacing: 18) {
                        SquircleIcon(
                            symbol: "exclamationmark.triangle.fill",
                            colors: [Color(hex: 0xFF8A2B), palette.accentOrange],
                            size: 64,
                            iconScale: 0.46
                        )

                        Text("App 内置组件损坏，请重新下载 MoleGUI")
                            .font(.system(size: 22, weight: .bold, design: .rounded))
                            .foregroundStyle(palette.textPrimary)
                            .multilineTextAlignment(.center)

                        Text("MoleGUI 内置的 Mole 引擎缺失、不完整或无法完成初始化。请前往 GitHub Releases 重新下载完整版 MoleGUI，或点击「重试」重新准备内置组件。")
                            .font(.system(size: 13.5))
                            .foregroundStyle(palette.textSecondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: 520)

                        HStack(spacing: 12) {
                            Button {
                                appState.openLatestReleasesPage()
                            } label: {
                                Label("重新下载 MoleGUI", systemImage: "arrow.down.circle.fill")
                            }
                            .buttonStyle(PrimaryGradientButtonStyle())
                            .fixedSize()

                            Button {
                                Task { await appState.retryBundledRuntimePreparation() }
                            } label: {
                                HStack(spacing: 6) {
                                    if appState.isCheckingBinary {
                                        MoleSpinner(size: 12)
                                        Text("正在重试…")
                                    } else {
                                        Image(systemName: "arrow.clockwise")
                                        Text("重试")
                                    }
                                }
                            }
                            .buttonStyle(SecondaryGlassButtonStyle())
                            .disabled(appState.isCheckingBinary)
                            .fixedSize()
                        }

                        if let reason = appState.bundledPreparation?.unavailableReason, !reason.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Button {
                                    withAnimation(.easeInOut(duration: 0.18)) {
                                        showDiagnostics.toggle()
                                    }
                                } label: {
                                    HStack(spacing: 6) {
                                        Image(systemName: showDiagnostics ? "chevron.down" : "chevron.right")
                                            .font(.system(size: 10.5, weight: .semibold))
                                        Text("诊断信息")
                                            .font(.system(size: 12, weight: .medium))
                                    }
                                    .foregroundStyle(palette.textMuted)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)

                                if showDiagnostics {
                                    Text(reason)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .foregroundStyle(palette.textSecondary)
                                        .textSelection(.enabled)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 9)
                                        .background(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .fill(palette.bgSubtleSurface)
                                                .overlay(
                                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                                                )
                                        )
                                }
                            }
                            .frame(maxWidth: 520, alignment: .leading)
                            .padding(.top, 4)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            .padding(32)
            .frame(maxWidth: 740)
            .frame(maxWidth: .infinity)
        }
    }
}
