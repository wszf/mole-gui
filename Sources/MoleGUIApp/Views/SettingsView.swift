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
                    subtitle: "自定义外观主题、系统权限、软件更新、索引管理与安全保护策略说明"
                ) {
                    EmptyView()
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

                // Stage p21: Permissions Card (Full Disk Access)
                permissionsCard(palette: palette)

                // Stage p19: Software Update Card (Sparkle 2)
                softwareUpdateCard(palette: palette)

                // Stage p20: Read-only Bundled Mole Engine Info Card
                moleEngineInfoCard(palette: palette)

                // Stage p17: Disk Analysis Persistent Index Management Card
                diskIndexManagementCard(palette: palette)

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
        .onAppear {
            appState.refreshDiskIndexes()
            appState.updaterService.refreshStatus()
            appState.recheckFullDiskAccess(showFeedback: false)
        }
    }

    // MARK: - Stage p21: Permissions Card (Full Disk Access)

    private func permissionsCard(palette: MolePalette) -> some View {
        let fda = appState.fullDiskAccessState
        let orangeColor = colorScheme == .dark ? Color(hex: 0xFF9838) : Color(hex: 0xD96B12)
        let statusPillText: String
        let statusPillColor: Color
        let statusPillBackground: Color
        let headerIconColor: Color

        switch fda.status {
        case .granted:
            statusPillText = "已授权"
            statusPillColor = palette.safe
            statusPillBackground = palette.safe.opacity(0.15)
            headerIconColor = palette.safe
        case .denied:
            statusPillText = "未授权"
            statusPillColor = orangeColor
            statusPillBackground = orangeColor.opacity(0.16)
            headerIconColor = orangeColor
        case .unknown:
            statusPillText = "未知"
            statusPillColor = palette.textSecondary
            statusPillBackground = palette.bgSubtleSurface
            headerIconColor = palette.textSecondary
        }

        return GlassCard(
            padding: 20,
            cornerRadius: 18,
            accentTint: fda.status == .granted ? palette.safe : (fda.status == .denied ? orangeColor : nil)
        ) {
            VStack(alignment: .leading, spacing: 14) {
                // Card header
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.shield.fill")
                            .font(.system(size: 14.5, weight: .bold))
                            .foregroundStyle(headerIconColor)
                        Text("权限")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                    }

                    Spacer(minLength: 8)
                }

                // Row: 完全磁盘访问 + status pill
                HStack(alignment: .center, spacing: 10) {
                    Text("完全磁盘访问")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)

                    Text(statusPillText)
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(statusPillColor)
                        .padding(.horizontal, 8.5)
                        .padding(.vertical, 2.5)
                        .background(Capsule().fill(statusPillBackground))
                        .fixedSize()

                    Spacer(minLength: 8)
                }

                if fda.status == .granted {
                    // Calm confirmation when granted (steps hidden)
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(palette.safe)
                        Text("已授予完全磁盘访问权限，Mole 及磁盘分析可完整扫描 ~/Library 受保护目录、全盘空间与废纸篓。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.safe.opacity(colorScheme == .dark ? 0.11 : 0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(palette.safe.opacity(0.28), lineWidth: 1)
                            )
                    )

                    HStack(spacing: 10) {
                        Button {
                            appState.openFullDiskAccessSettings()
                        } label: {
                            Label("打开“完全磁盘访问权限”设置", systemImage: "gearshape")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()

                        Button {
                            appState.revealAppInFinder()
                        } label: {
                            Label("在访达中显示 App", systemImage: "folder")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()

                        Button {
                            appState.recheckFullDiskAccess(showFeedback: true)
                        } label: {
                            Label("重新检测", systemImage: "arrow.clockwise")
                                .font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()

                        Spacer(minLength: 0)
                    }
                } else {
                    Text("没有权限时 Mole 扫描 ~/Library 里受保护的目录会漏掉一部分，清理预估偏小。授权后 Mole 子进程会自动继承该权限。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)

                    if fda.needsReauthorizationHint {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(orangeColor)
                                .padding(.top, 1)
                            Text("更新后需要重新授权：系统按应用签名记录授权，应用更新后可能失效。请在列表里关闭再重新打开 MoleGUI（或删除后重新添加）")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .fill(orangeColor.opacity(colorScheme == .dark ? 0.13 : 0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        .strokeBorder(orangeColor.opacity(0.32), lineWidth: 1)
                                )
                        )
                    }

                    // Concise 3-step guide
                    VStack(alignment: .leading, spacing: 7) {
                        fdaStepRow(number: "1", text: "点击下方按钮打开系统设置", palette: palette)
                        fdaStepRow(number: "2", text: "打开 MoleGUI 的开关；列表里没有时点 + 添加 App（可先用「在访达中显示 App」找到它）", palette: palette)
                        fdaStepRow(number: "3", text: "按提示「稍后重新打开」或点击「重新检测」", palette: palette)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 11)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )

                    // Action buttons
                    HStack(spacing: 10) {
                        Button {
                            appState.openFullDiskAccessSettings()
                        } label: {
                            Label("打开“完全磁盘访问权限”设置", systemImage: "gearshape.fill")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(PrimaryGradientButtonStyle())
                        .fixedSize()

                        Button {
                            appState.revealAppInFinder()
                        } label: {
                            Label("在访达中显示 App", systemImage: "folder")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()

                        Button {
                            appState.recheckFullDiskAccess(showFeedback: true)
                        } label: {
                            Label("重新检测", systemImage: "arrow.clockwise")
                                .font(.system(size: 12.5, weight: .semibold))
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .fixedSize()

                        Spacer(minLength: 0)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fdaStepRow(number: String, text: String, palette: MolePalette) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.system(size: 10.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.accentCyan)
                .frame(width: 18, height: 18)
                .background(
                    Circle().fill(palette.accentCyan.opacity(0.16))
                )
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Stage p19: Software Update Card (Sparkle 2)

    private func softwareUpdateCard(palette: MolePalette) -> some View {
        let updater = appState.updaterService
        let autoCheckEnabled = updater.automaticallyChecksForUpdates

        return GlassCard(padding: 20, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 14) {
                // Header: Title + Check Now Button
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.2.circlepath.circle.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(palette.accentCyan)
                        Text("软件更新")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                    }

                    Text(autoCheckEnabled ? "每日自动检查" : "仅手动检查")
                        .font(.system(size: 10.5, weight: .bold))
                        .foregroundStyle(autoCheckEnabled ? palette.safe : palette.textSecondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule().fill(autoCheckEnabled ? palette.safe.opacity(0.15) : palette.bgSubtleSurface)
                        )
                        .fixedSize()

                    Spacer(minLength: 8)

                    Button {
                        updater.checkForUpdates()
                    } label: {
                        HStack(spacing: 6) {
                            if updater.isCheckingForUpdates {
                                MoleSpinner(size: 11)
                                Text("正在检查…")
                            } else {
                                Image(systemName: "arrow.down.circle")
                                    .font(.system(size: 12.5, weight: .semibold))
                                Text("立即检查更新")
                            }
                        }
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(updater.isCheckButtonDisabled)
                    .fixedSize()
                }

                // Current version + Last check timestamp strip
                HStack(spacing: 16) {
                    HStack(spacing: 6) {
                        Text("当前版本")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Text(updater.formattedVersion)
                            .font(.system(size: 12, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                            .textSelection(.enabled)
                    }

                    Rectangle()
                        .fill(palette.cardBorder)
                        .frame(width: 1, height: 14)

                    HStack(spacing: 6) {
                        Text("上次检查时间")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Text(updater.formattedLastCheckDate)
                            .font(.system(size: 12, weight: .medium))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    }

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                        )
                )

                // Toggle 1: Automatic checks
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("自动检查更新")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text("每天自动检查一次新版本，发现更新时提示下载安装。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    MoleSwitch(
                        isOn: Binding(
                            get: { updater.automaticallyChecksForUpdates },
                            set: { updater.automaticallyChecksForUpdates = $0 }
                        )
                    )
                }

                Divider().overlay(palette.cardBorder)

                // Toggle 2: Automatic download & install (disabled while Toggle 1 is off)
                HStack(alignment: .center, spacing: 16) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("自动下载并安装更新")
                            .font(.system(size: 13.5, weight: .semibold))
                            .foregroundStyle(autoCheckEnabled ? palette.textPrimary : palette.textMuted)
                        Text("在后台自动下载新版本并在退出或重启 MoleGUI 时完成更新。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(autoCheckEnabled ? palette.textSecondary : palette.textMuted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    MoleSwitch(
                        isOn: Binding(
                            get: { updater.automaticallyDownloadsUpdates },
                            set: { updater.automaticallyDownloadsUpdates = $0 }
                        )
                    )
                    .disabled(!autoCheckEnabled)
                }

                // Verification note
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.shield.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.safe)
                    Text("更新通过 EdDSA 签名校验，来源 GitHub Releases")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textMuted)
                }
                .padding(.top, 2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Stage p20: Read-only Bundled Mole Engine Info Card

    private func moleEngineInfoCard(palette: MolePalette) -> some View {
        let displayVersion = appState.moleVersion ?? appState.bundledMetadata?.version
        let isReady = appState.moleBinaryPath != nil
        let tagLabel = appState.bundledSourceTagLabel
            ?? displayVersion.map { $0.hasPrefix("V") || $0.hasPrefix("v") ? $0 : "V\($0)" }

        return GlassCard(padding: 18, cornerRadius: 18) {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        Image(systemName: "shippingbox.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(isReady || appState.isCheckingBinary ? palette.accentCyan : palette.accentOrange)
                        Text("Mole 引擎")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                    }

                    if let version = displayVersion, isReady {
                        Text("内置 Mole \(version) · GPL-3.0")
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                    } else if appState.isCheckingBinary {
                        HStack(spacing: 6) {
                            MoleSpinner(size: 11)
                            Text("正在准备内置 Mole · GPL-3.0")
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(palette.textSecondary)
                        }
                    } else {
                        Text("内置 Mole 组件不可用 · 请重新下载 MoleGUI")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.accentOrange)
                    }

                    Text("随 MoleGUI 一起更新")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                }

                Spacer(minLength: 12)

                HStack(spacing: 8) {
                    Button {
                        appState.openBundledLicense()
                    } label: {
                        Label("许可证", systemImage: "doc.text")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .disabled(appState.bundledLicenseFileURL == nil)
                    .fixedSize()

                    Button {
                        appState.openBundledSourceTag()
                    } label: {
                        let label = tagLabel.map { "源码（\($0)）" } ?? "源码"
                        Label(label, systemImage: "arrow.up.right.square")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .disabled(appState.bundledSourceTagURL == nil)
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: - Stage p17: Disk Analysis Index Management Card

    private func diskIndexManagementCard(palette: MolePalette) -> some View {
        let totalText = ByteSizeParser.formatDecimal(appState.totalDiskIndexBytes)
        let indexDirDisplay: String = {
            let path = appState.analyzeStore.indexManager.indexDirectoryURL.path
            let home = NSHomeDirectory()
            if path.hasPrefix(home + "/") {
                return "~" + path.dropFirst(home.count)
            }
            return path
        }()

        return GlassCard(padding: 20, cornerRadius: 18) {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .center, spacing: 10) {
                    HStack(spacing: 8) {
                        Image(systemName: "cylinder.split.1x2.fill")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(palette.accentCyan)
                        Text("索引管理")
                            .font(.system(size: 15.5, weight: .bold))
                            .foregroundStyle(palette.textPrimary)
                    }

                    Text("共 \(appState.diskIndexes.count) 个 · \(totalText)")
                        .font(.system(size: 11.5, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(palette.accentCyan)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .background(Capsule().fill(palette.accentCyan.opacity(0.15)))
                        .fixedSize()

                    Spacer(minLength: 8)

                    Button {
                        appState.refreshDiskIndexes()
                    } label: {
                        Label("刷新", systemImage: "arrow.clockwise")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .disabled(appState.isLoadingDiskIndexes)
                    .fixedSize()
                }

                Text("索引存放在 \(indexDirDisplay) 下，自动清理 30 天未使用的索引，总容量上限 2 GB（按最旧优先淘汰）。")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)

                if appState.isLoadingDiskIndexes && appState.diskIndexes.isEmpty {
                    HStack(spacing: 10) {
                        MoleSpinner(size: 16)
                        Text("正在读取索引列表…")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .padding(.vertical, 8)
                } else if appState.diskIndexes.isEmpty {
                    HStack(spacing: 10) {
                        Image(systemName: "tray")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.textMuted)
                        Text("暂无已保存的磁盘索引；在「磁盘分析」中扫描目录或整个磁盘后将自动建立持久化索引。")
                            .font(.system(size: 12.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.bgSubtleSurface)
                    )
                } else {
                    VStack(spacing: 8) {
                        ForEach(appState.diskIndexes) { item in
                            diskIndexRow(item, palette: palette)
                        }
                    }
                }

                Divider().overlay(palette.cardBorder)

                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("总占用：\(totalText) / 上限 2.00 GB")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                        Text("「清除索引」仅删除 MoleGUI 索引目录内的 .sqlite 文件，绝不触碰任何用户文件。")
                            .font(.system(size: 11))
                            .foregroundStyle(palette.textMuted)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 8)

                    Button {
                        appState.pruneExpiredDiskIndexes()
                    } label: {
                        Label("自动整理", systemImage: "sparkles")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .disabled(appState.diskIndexes.isEmpty)
                    .fixedSize()

                    Button {
                        appState.clearAllDiskIndexes()
                    } label: {
                        Label("清除索引", systemImage: "trash")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(appState.diskIndexes.isEmpty ? palette.textMuted : palette.accentOrange)
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .disabled(appState.diskIndexes.isEmpty)
                    .fixedSize()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func diskIndexRow(_ item: DiskIndexEntryInfo, palette: MolePalette) -> some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill((item.isWholeVolume ? palette.accentEnd : palette.accentCyan).opacity(0.15))
                    .frame(width: 32, height: 32)
                Image(systemName: item.isWholeVolume ? "internaldrive.fill" : "folder.fill")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(item.isWholeVolume ? palette.accentEnd : palette.accentCyan)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 7) {
                    Text(item.displayRootPath())
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if item.isWholeVolume {
                        Text("全盘")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.accentEnd)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.accentEnd.opacity(0.16)))
                            .fixedSize()
                    }

                    if item.hasFSEventsCursor {
                        Text("FSEvents")
                            .font(.system(size: 9.5, weight: .bold))
                            .foregroundStyle(palette.safe)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.safe.opacity(0.15)))
                            .fixedSize()
                    }
                }

                let timeStr = Self.indexDateFormatter.string(from: item.lastScanAt)
                Text("上次扫描：\(timeStr) · \(DiskMeasureMode.formatCount(item.totalFiles)) 个文件 · \(DiskMeasureMode.formatCount(item.totalDirectories)) 个目录")
                    .font(.system(size: 11))
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Text(item.sizeDisplay)
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
                .fixedSize()

            Button {
                appState.deleteDiskIndex(item)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.textSecondary)
                    .frame(width: 28, height: 28)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(palette.bgCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )
            }
            .buttonStyle(.plain)
            .help("删除此目录的 SQLite 索引文件（不影响真实磁盘文件）")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(palette.bgSubtleSurface)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
        )
        .help(item.rootPath)
    }

    private static let indexDateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "zh_CN")
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f
    }()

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
