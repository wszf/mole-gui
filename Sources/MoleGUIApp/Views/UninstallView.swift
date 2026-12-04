import AppKit
import MoleCore
import SwiftUI

struct UninstallView: View {
    enum SortMode: String, CaseIterable, Identifiable {
        case sizeDesc = "体积从大到小"
        case nameAsc = "名称 A–Z"
        case source = "按来源"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    @State private var searchText = ""
    @State private var sortMode: SortMode = .sizeDesc
    @State private var showRawLog = false

    private var filteredApps: [UninstallAppItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = appState.uninstallStore.apps.filter { app in
            if query.isEmpty { return true }
            return app.name.lowercased().contains(query)
                || app.bundleId.lowercased().contains(query)
                || app.path.lowercased().contains(query)
        }
        switch sortMode {
        case .sizeDesc:
            return base.sorted { ($0.sizeBytes ?? -1) > ($1.sizeBytes ?? -1) }
        case .nameAsc:
            return base.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .source:
            return base.sorted {
                if $0.source == $1.source {
                    return ($0.sizeBytes ?? -1) > ($1.sizeBytes ?? -1)
                }
                return $0.source < $1.source
            }
        }
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let store = appState.uninstallStore

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                PageHeaderView(
                    title: "卸载应用",
                    subtitle: "基于 mo uninstall --list 列出已安装应用，支持预览残留并通过终端安全卸载（默认移至废纸篓）"
                ) {
                    Button {
                        store.loadApps()
                    } label: {
                        Label(store.isLoading ? "加载中…" : "刷新列表", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(store.isLoading)
                }

                // Search & Sort Controls
                HStack(spacing: 12) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(palette.textMuted)
                        TextField("搜索应用名称、Bundle ID 或路径…", text: $searchText)
                            .textFieldStyle(.plain)
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textPrimary)
                        if !searchText.isEmpty {
                            Button {
                                searchText = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(palette.textMuted)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .fill(palette.bgCard)
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .strokeBorder(palette.cardBorder, lineWidth: 1)
                            )
                    )

                    Picker("排序", selection: $sortMode) {
                        ForEach(SortMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 280)
                }

                // Two-column layout: App Cards List + Right Selection Preview Panel
                HStack(alignment: .top, spacing: 16) {
                    // App List
                    GlassCard(padding: 12, cornerRadius: 18) {
                        if store.isLoading && store.apps.isEmpty {
                            VStack(spacing: 12) {
                                ProgressView()
                                Text("正在扫描已安装应用…")
                                    .font(.system(size: 13.5))
                                    .foregroundStyle(palette.textSecondary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 360)
                        } else {
                            ScrollView {
                                LazyVStack(spacing: 7) {
                                    ForEach(filteredApps) { app in
                                        appRow(app: app, palette: palette)
                                    }
                                }
                                .padding(4)
                            }
                        }
                    }
                    .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)

                    // Right Preview & Terminal Handoff Panel
                    VStack(spacing: 14) {
                        GlassCard(padding: 18, cornerRadius: 18) {
                            VStack(alignment: .leading, spacing: 14) {
                                HStack {
                                    Text("卸载预览与终端移交")
                                        .font(.system(size: 15.5, weight: .bold))
                                        .foregroundStyle(palette.textPrimary)
                                    Spacer()
                                    Text("已选 \(store.selectedApps.count) 款")
                                        .font(.system(size: 12, weight: .semibold))
                                        .monospacedDigit()
                                        .foregroundStyle(palette.accentCyan)
                                }

                                if store.selectedApps.isEmpty {
                                    VStack(spacing: 10) {
                                        Image(systemName: "cursorarrow.click.2")
                                            .font(.system(size: 28))
                                            .foregroundStyle(palette.textMuted)
                                        Text("请在左侧勾选要检查或卸载的应用")
                                            .font(.system(size: 13))
                                            .foregroundStyle(palette.textSecondary)
                                        Text("Mole 1.75 的卸载确认必须运行在交互式终端中（以防误删），GUI 提供只读残留预览及一键打开终端命令。")
                                            .font(.system(size: 11.5))
                                            .foregroundStyle(palette.textMuted)
                                            .multilineTextAlignment(.center)
                                    }
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 26)
                                } else {
                                    // Selected app chips
                                    let totalSelectedBytes = store.selectedApps.compactMap(\.sizeBytes).reduce(0, +)
                                    VStack(alignment: .leading, spacing: 6) {
                                        ForEach(store.selectedApps.prefix(6)) { app in
                                            HStack {
                                                Text(app.name)
                                                    .font(.system(size: 13, weight: .semibold))
                                                    .foregroundStyle(palette.textPrimary)
                                                    .lineLimit(1)
                                                Spacer()
                                                Text(app.sizeDisplay)
                                                    .font(.system(size: 12))
                                                    .monospacedDigit()
                                                    .foregroundStyle(palette.textSecondary)
                                            }
                                        }
                                        if store.selectedApps.count > 6 {
                                            Text("…及其他 \(store.selectedApps.count - 6) 款应用")
                                                .font(.system(size: 11.5))
                                                .foregroundStyle(palette.textMuted)
                                        }
                                        Divider().overlay(palette.cardBorder)
                                        HStack {
                                            Text("已选应用本体合计")
                                                .font(.system(size: 12))
                                                .foregroundStyle(palette.textSecondary)
                                            Spacer()
                                            Text(ByteSizeParser.formatDecimal(totalSelectedBytes))
                                                .font(.system(size: 15, weight: .bold, design: .rounded))
                                                .monospacedDigit()
                                                .foregroundStyle(palette.accentCyan)
                                        }
                                    }

                                    // Safe Dry-Run Preview button
                                    Button {
                                        store.previewSelectedApps()
                                    } label: {
                                        Label(
                                            store.isPreviewing ? "正在分析残留文件…" : "预览卸载计划（dry-run）",
                                            systemImage: "eye.fill"
                                        )
                                        .frame(maxWidth: .infinity)
                                    }
                                    .buttonStyle(SecondaryGlassButtonStyle())
                                    .disabled(store.isPreviewing)

                                    if store.isPreviewing {
                                        FlowingProgressBar()
                                    }

                                    if let preview = store.preview {
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text("将移除的相关路径（\(preview.filesToRemove.count) 项）")
                                                .font(.system(size: 12, weight: .semibold))
                                                .foregroundStyle(palette.textSecondary)
                                            ScrollView {
                                                VStack(alignment: .leading, spacing: 4) {
                                                    ForEach(preview.filesToRemove.prefix(30), id: \.self) { file in
                                                        Text(file)
                                                            .font(.system(size: 11, design: .monospaced))
                                                            .foregroundStyle(palette.textPrimary)
                                                            .lineLimit(1)
                                                            .truncationMode(.middle)
                                                    }
                                                }
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                                .padding(8)
                                            }
                                            .frame(maxHeight: 130)
                                            .background(RoundedRectangle(cornerRadius: 10).fill(palette.bgSubtleSurface))
                                        }
                                    }

                                    // Terminal Handoff Section
                                    VStack(alignment: .leading, spacing: 8) {
                                        Text("交互式终端命令（默认移至废纸篓，不自动执行）")
                                            .font(.system(size: 11.5, weight: .semibold))
                                            .foregroundStyle(palette.textSecondary)

                                        let cmd = store.terminalCommandForSelection()
                                        Text(cmd)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .foregroundStyle(Color(hex: 0xD6E0F5))
                                            .textSelection(.enabled)
                                            .padding(10)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .background(RoundedRectangle(cornerRadius: 10).fill(Color(hex: 0x09071A)))

                                        HStack(spacing: 10) {
                                            Button {
                                                TerminalHandoff.copyAndOpenTerminal(command: cmd)
                                                appState.showToast("已复制卸载命令并打开终端，请粘贴后确认执行")
                                            } label: {
                                                Label("在终端中卸载", systemImage: "terminal.fill")
                                                    .frame(maxWidth: .infinity)
                                            }
                                            .buttonStyle(PrimaryGradientButtonStyle())

                                            Button {
                                                store.selectedAppIDs.removeAll()
                                                store.preview = nil
                                            } label: {
                                                Text("清空")
                                            }
                                            .buttonStyle(SecondaryGlassButtonStyle())
                                        }
                                    }
                                }
                            }
                        }

                        if let preview = store.preview {
                            TerminalLogCard(
                                title: "卸载预览原始输出",
                                logText: preview.rawLog,
                                isRunning: store.isPreviewing,
                                isExpanded: $showRawLog
                            )
                        }
                    }
                    .frame(width: 360)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(26)
        }
    }

    private func appRow(app: UninstallAppItem, palette: MolePalette) -> some View {
        let selected = appState.uninstallStore.selectedAppIDs.contains(app.id)
        let isExternal = PathSafety.isExternalVolume(app.path)
        let icon = NSWorkspace.shared.icon(forFile: app.path)

        return HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 17))
                .foregroundStyle(selected ? palette.accentCyan : palette.textMuted)

            Image(nsImage: icon)
                .resizable()
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(app.name)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                    if app.source.lowercased() == "homebrew" {
                        Text("Brew")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(palette.accentCyan)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(palette.accentCyan.opacity(0.15)))
                    }
                }
                Text(app.bundleId == "unknown" ? app.path : app.bundleId)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(app.sizeDisplay)
                .font(.system(size: 13, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(app.sizeBytes != nil ? palette.textPrimary : palette.textMuted)
                .frame(minWidth: 74, alignment: .trailing)

            Button {
                TerminalHandoff.revealInFinder(path: app.path)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("在访达中显示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(selected ? palette.accentEnd.opacity(0.18) : palette.bgSubtleSurface.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(selected ? palette.accentEnd.opacity(0.45) : Color.clear, lineWidth: 1)
                )
        )
        .opacity(isExternal ? 0.55 : 1.0)
        .contentShape(Rectangle())
        .onTapGesture {
            guard !isExternal else { return }
            if selected {
                appState.uninstallStore.selectedAppIDs.remove(app.id)
            } else {
                appState.uninstallStore.selectedAppIDs.insert(app.id)
            }
            appState.uninstallStore.preview = nil
        }
    }
}
