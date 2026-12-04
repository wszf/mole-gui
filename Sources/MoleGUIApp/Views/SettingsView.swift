import MoleCore
import SwiftUI

struct SettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        MoleScrollContainer {
            VStack(alignment: .leading, spacing: 18) {
                PageHeaderView(
                    title: "偏好设置",
                    subtitle: "自定义外观主题、Mole CLI 路径与安全保护策略说明"
                ) {
                    Button {
                        Task { await appState.refreshBinaryInfo() }
                    } label: {
                        Label("重新检测 Mole", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                }

                // Appearance Card
                GlassCard(padding: 20, cornerRadius: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("界面外观")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                        Text("深色模式基于深靛蓝与电光青设计体系，同时完整适配浅色模式与系统跟随。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)

                        MoleSegmentedPicker(
                            options: AppAppearance.allCases,
                            selection: $appState.appearance,
                            label: { $0.displayName }
                        )
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Mole Binary Info Card
                GlassCard(padding: 20, cornerRadius: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            Text("Mole CLI 配置")
                                .font(.system(size: 15.5, weight: .bold))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            if let version = appState.moleVersion {
                                Text("版本 \(version)")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(palette.safe)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(palette.safe.opacity(0.15)))
                            } else {
                                Text("未找到")
                                    .font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(palette.accentOrange)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 4)
                                    .background(Capsule().fill(palette.accentOrange.opacity(0.15)))
                            }
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("当前解析路径")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                            Text(appState.moleBinaryPath ?? "未检测到（默认查找 /opt/homebrew/bin/mo、/usr/local/bin/mo、~/.local/bin/mo）")
                                .font(.system(size: 12.5, design: .monospaced))
                                .foregroundStyle(palette.textPrimary)
                                .textSelection(.enabled)
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Text("自定义 mo 路径（留空则自动探测）")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(palette.textSecondary)
                            HStack(spacing: 10) {
                                MoleTextField(
                                    placeholder: "/opt/homebrew/bin/mo",
                                    text: $appState.customMolePath,
                                    font: .system(size: 12.5, design: .monospaced)
                                )
                                .padding(.horizontal, 12)
                                .padding(.vertical, 8)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.bgSubtleSurface)
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                                        )
                                )
                                if !appState.customMolePath.isEmpty {
                                    Button("恢复默认") {
                                        appState.customMolePath = ""
                                    }
                                    .buttonStyle(SecondaryGlassButtonStyle())
                                }
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Safety Guarantees Card
                GlassCard(padding: 20, cornerRadius: 18, accentTint: palette.safe) {
                    VStack(alignment: .leading, spacing: 10) {
                        Label("MoleGUI 安全准则", systemImage: "shield.checkered")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)

                        safetyLine("所有自动扫描均严格使用 --dry-run / --json / --list 只读模式，绝不静默删除任何文件。", palette: palette)
                        safetyLine("执行任何会修改或删除文件的操作前，必须弹出确认对话框（默认焦点为「取消」），明确显示将执行的 Mole 命令与预计释放空间。", palette: palette)
                        safetyLine("不请求 sudo 管理员权限，不直接篡改 ~/.config/mole 白名单。", palette: palette)
                        safetyLine("外接磁盘 /Volumes/* 严格保持只读分析，不传递 --external，隐藏并禁用外接卷清理入口。", palette: palette)
                        safetyLine("MoleGUI 使用独立 Bundle ID（com.wszf.MoleGUI），与官方 /Applications/Mole.app 互不冲突。", palette: palette)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            .padding(26)
        }
    }

    private func safetyLine(_ text: String, palette: MolePalette) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.safe)
                .padding(.top, 2)
            Text(text)
                .font(.system(size: 12.5))
                .foregroundStyle(palette.textSecondary)
        }
    }
}
