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

                // SmartDelete Opt-In Card (default OFF)
                GlassCard(padding: 20, cornerRadius: 18) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 8) {
                                    Text("SmartDelete 废纸篓残留联动")
                                        .font(.system(size: 15.5, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)

                                    let isActive = appState.smartDeleteWatchMode.isActive
                                    Text(appState.smartDeleteWatchMode.displayTitle)
                                        .font(.system(size: 10.5, weight: .bold))
                                        .foregroundStyle(isActive ? palette.safe : palette.textSecondary)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            Capsule().fill(isActive ? palette.safe.opacity(0.15) : palette.bgSubtleSurface)
                                        )
                                }
                                Text("开启后将在后台监听废纸篓及应用目录；当你手动删除或拖走 .app 时，自动弹出悬浮窗列出 ~/Library 残留文件并经你确认后移至废纸篓，关闭窗口仍保留菜单栏常驻。")
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(palette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 16)
                            MoleSwitch(isOn: $appState.smartDeleteEnabled)
                        }

                        // Calm FDA degradation hint when ~/.Trash is unreadable
                        if appState.smartDeleteEnabled && appState.smartDeleteTrashAccessDenied {
                            HStack(alignment: .center, spacing: 12) {
                                Image(systemName: "lock.shield.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(palette.review)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("需要「完全磁盘访问权限」才能监听废纸篓")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(palette.review)
                                    Text("当前已自动降级为「应用程序目录快照监听」模式，无需额外权限也可检测 /Applications 与 ~/Applications 中的应用移除。")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(palette.textSecondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                Spacer(minLength: 8)
                                Button("打开权限设置") {
                                    appState.openFullDiskAccessSettings()
                                }
                                .buttonStyle(SecondaryGlassButtonStyle())
                                .fixedSize()
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(palette.review.opacity(0.11))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(palette.review.opacity(0.32), lineWidth: 1)
                                    )
                            )
                        }

                        Divider().overlay(palette.cardBorder)

                        // Launch at Login (SMAppService.mainApp)
                        HStack(alignment: .center) {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text("登录时自动启动（后台监听）")
                                        .font(.system(size: 13.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    if appState.loginItemService.status == .requiresApproval {
                                        Text("需在系统设置中批准")
                                            .font(.system(size: 10.5, weight: .bold))
                                            .foregroundStyle(palette.review)
                                            .padding(.horizontal, 7)
                                            .padding(.vertical, 2)
                                            .background(Capsule().fill(palette.review.opacity(0.15)))
                                    }
                                }
                                Text("使用 macOS 原生 SMAppService 注册登录项（绝不私自写入 LaunchAgents），开启 SmartDelete 后可随系统启动。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 16)
                            MoleSwitch(
                                isOn: Binding(
                                    get: { appState.loginItemService.isEnabled },
                                    set: { appState.loginItemService.setEnabled($0) }
                                )
                            )
                        }

                        if appState.loginItemService.status == .requiresApproval {
                            HStack(spacing: 10) {
                                Text("macOS 要求在「系统设置 → 通用 → 登录项与扩展」中批准 MoleGUI。")
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(palette.review)
                                Spacer()
                                Button("打开登录项设置") {
                                    appState.loginItemService.openSystemSettingsLoginItems()
                                }
                                .buttonStyle(SecondaryGlassButtonStyle())
                                .fixedSize()
                            }
                        }

                        if let err = appState.loginItemService.lastErrorMessage {
                            Text(err)
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.review)
                                .fixedSize(horizontal: false, vertical: true)
                        }

                        if !appState.smartDeleteIgnoredBundleIDs.isEmpty {
                            Divider().overlay(palette.cardBorder)
                            HStack {
                                Text("已忽略 \(appState.smartDeleteIgnoredBundleIDs.count) 款应用的 SmartDelete 提醒")
                                    .font(.system(size: 12))
                                    .foregroundStyle(palette.textSecondary)
                                Spacer()
                                Button("清空忽略列表") {
                                    appState.clearSmartDeleteIgnoredBundleIDs()
                                }
                                .buttonStyle(SecondaryGlassButtonStyle())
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
