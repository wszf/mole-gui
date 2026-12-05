import AppKit
import MoleCore
import SwiftUI
import UniformTypeIdentifiers

struct UninstallView: View {
    enum SortMode: String, CaseIterable, Identifiable {
        case sizeDesc = "按体积"
        case nameAsc = "按名称"
        case source = "按来源"
        var id: String { rawValue }
    }

    @Environment(\.colorScheme) private var colorScheme
    @Bindable var appState: AppState

    @State private var searchText = ""
    @State private var sortMode: SortMode = .sizeDesc
    @State private var isDropTargeted = false
    @State private var showMoleFallback = false
    @State private var showRawLog = false

    private var store: UninstallStore { appState.uninstallStore }

    private var filteredItems: [InstalledApp] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let base = store.currentTabItems.filter { item in
            if query.isEmpty { return true }
            return item.name.lowercased().contains(query)
                || item.bundleIdentifier.lowercased().contains(query)
                || item.path.lowercased().contains(query)
                || item.source.lowercased().contains(query)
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
                return $0.source.localizedCaseInsensitiveCompare($1.source) == .orderedAscending
            }
        }
    }

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let items = store.currentTabItems
        let totalSize = items.compactMap(\.sizeBytes).reduce(0, +)

        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 14) {
                PageHeaderView(
                    title: "卸载应用",
                    subtitle: items.isEmpty
                        ? "拖拽应用或从列表选择，深度扫描资料库残留文件并经确认后安全移至废纸篓"
                        : "当前「\(store.activeTab.title)」共发现 \(items.count) 项 · 合计 \(ByteSizeParser.formatDecimal(totalSize)) · 所有移除仅经废纸篓（可恢复）"
                ) {
                    Button {
                        store.loadItems(for: store.activeTab, force: true)
                    } label: {
                        Label(store.isLoading ? "扫描中…" : "刷新列表", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .disabled(store.isLoading)
                }

                // Category tabs (Apps / Plugins / Widgets / Preference Panes) + Drop Zone
                HStack(spacing: 12) {
                    MoleSegmentedPicker(
                        options: UninstallTab.allCases,
                        selection: Binding(
                            get: { store.activeTab },
                            set: { newTab in
                                store.activeTab = newTab
                                store.loadItemsIfNeeded(for: newTab)
                            }
                        ),
                        label: { $0.title }
                    )

                    Spacer()

                    if appState.smartDeleteEnabled {
                        HStack(spacing: 6) {
                            Circle()
                                .fill(palette.safe)
                                .frame(width: 7, height: 7)
                            Text("SmartDelete 已开启")
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(palette.safe)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(palette.safe.opacity(0.14)))
                    }
                }

                // Prominent AppCleaner-style Drop Zone
                dropZoneBanner(palette: palette)

                // Two-column layout: Left Searchable List + Right Related Files Inspector
                HStack(alignment: .top, spacing: 16) {
                    leftInventoryColumn(palette: palette)
                        .frame(width: 336)
                        .frame(maxHeight: .infinity)

                    rightInspectorColumn(palette: palette)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(24)
        }
        .moleFileDrop(isTargeted: $isDropTargeted) { providers in
            handleFileProviders(providers)
        }
        .onAppear {
            store.loadItemsIfNeeded(for: store.activeTab)
        }
    }

    // MARK: - Drop Zone

    private func dropZoneBanner(palette: MolePalette) -> some View {
        HStack(spacing: 14) {
            SquircleIcon(
                symbol: isDropTargeted ? "sparkles" : "arrow.down.app.dashed",
                colors: isDropTargeted
                    ? [palette.accentCyan, palette.accentEnd]
                    : [Color(hex: 0x373AAA), Color(hex: 0x3DD6F5)],
                size: 38,
                iconScale: 0.48
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(isDropTargeted ? "松开鼠标，立即扫描该应用关联文件…" : "将应用拖到这里，一键扫描全部关联残留")
                    .font(.system(size: 13.5, weight: .bold))
                    .foregroundStyle(isDropTargeted ? palette.accentCyan : palette.textPrimary)
                Text("支持 .app 应用本体、替身（Alias）、偏好设置面板（.prefPane）、小组件及插件；仅执行只读扫描预览，不会自动删除")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }

            Spacer()

            Text("拖拽或点击下方列表")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(isDropTargeted ? palette.accentCyan : palette.textMuted)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    Capsule(style: .continuous)
                        .fill(isDropTargeted ? palette.accentCyan.opacity(0.18) : palette.bgSubtleSurface)
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .fill(isDropTargeted ? palette.accentCyan.opacity(0.12) : palette.bgCard)
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .strokeBorder(
                            isDropTargeted ? palette.accentCyan : palette.accentEnd.opacity(0.38),
                            style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1.2, dash: [7, 5])
                        )
                )
        )
        .animation(.easeOut(duration: 0.16), value: isDropTargeted)
    }

    // MARK: - Left Column: Searchable Inventory

    private func leftInventoryColumn(palette: MolePalette) -> some View {
        VStack(spacing: 8) {
            HStack(spacing: 7) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12))
                    .foregroundStyle(palette.textMuted)
                MoleTextField(placeholder: "搜索名称、Bundle ID 或路径…", text: $searchText)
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
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.bgCard)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                    )
            )

            HStack {
                MoleSegmentedPicker(options: SortMode.allCases, selection: $sortMode)
                Spacer()
                Text("\(filteredItems.count) 项")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(palette.textMuted)
            }

            GlassCard(padding: 10, cornerRadius: 18) {
                if store.isLoading && store.currentTabItems.isEmpty {
                    VStack(spacing: 12) {
                        MoleSpinner(size: 24)
                        Text("正在发现本机「\(store.activeTab.title)」…")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if filteredItems.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: store.activeTab.symbol)
                            .font(.system(size: 28))
                            .foregroundStyle(palette.textMuted)
                        Text(searchText.isEmpty ? "当前分类未发现已安装项目" : "未找到匹配「\(searchText)」的项目")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                        Text("你也可以直接把 .app / .prefPane / 插件拖到上方扫描区。")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textMuted)
                            .multilineTextAlignment(.center)
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    MoleScrollContainer {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredItems) { item in
                                inventoryRow(item: item, palette: palette)
                            }
                        }
                        .padding(3)
                    }
                }
            }
            .frame(maxHeight: .infinity)
        }
    }

    private func inventoryRow(item: InstalledApp, palette: MolePalette) -> some View {
        let isActive = store.inspectedApp?.id == item.id
        let icon = NSWorkspace.shared.icon(forFile: item.path)

        return HStack(spacing: 10) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 32, height: 32)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                    Text(item.name)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)

                    if item.isSystemOrProtected {
                        badgePill("受保护", color: palette.review)
                    } else if item.isRunning {
                        badgePill("运行中", color: palette.accentCyan)
                    } else if item.source.lowercased() == "homebrew" {
                        badgePill("Brew", color: palette.accentCyan)
                    }
                }
                Text(item.bundleIdentifier == "unknown" ? store.abbreviateHomePath(item.path) : item.bundleIdentifier)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 4)

            Text(item.sizeDisplay)
                .font(.system(size: 12.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(item.sizeBytes != nil ? palette.textPrimary : palette.textMuted)
                .frame(minWidth: 62, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(isActive ? palette.accentEnd.opacity(0.20) : palette.bgSubtleSurface.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(isActive ? palette.accentCyan.opacity(0.65) : Color.clear, lineWidth: 1.2)
                )
        )
        .contentShape(Rectangle())
        .onTapGesture {
            store.inspectApp(item)
        }
    }

    // MARK: - Right Column: Related Files Inspector

    private func rightInspectorColumn(palette: MolePalette) -> some View {
        GlassCard(padding: 0, cornerRadius: 18) {
            if let app = store.inspectedApp {
                VStack(spacing: 0) {
                    // Header: Inspected App Identity
                    inspectorAppHeader(app: app, palette: palette)
                        .padding(18)

                    Divider().overlay(palette.cardBorder)

                    // Status / Protection / Running / Result Banners
                    VStack(spacing: 10) {
                        if app.isSystemOrProtected {
                            statusBanner(
                                icon: "lock.shield.fill",
                                color: palette.review,
                                title: app.protectionReason ?? "系统/Apple 应用受保护，不能卸载",
                                detail: "你可以只读浏览该应用的关联文件分布，但「移到废纸篓」操作已锁定禁用。"
                            )
                        }

                        if app.isRunning && !app.isSystemOrProtected {
                            HStack(alignment: .center, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 15))
                                    .foregroundStyle(palette.review)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("该应用当前正在运行")
                                        .font(.system(size: 12.5, weight: .bold))
                                        .foregroundStyle(palette.review)
                                    Text("建议先退出再扫描或卸载，以免锁定的缓存或偏好文件残留。")
                                        .font(.system(size: 11.5))
                                        .foregroundStyle(palette.textSecondary)
                                }
                                Spacer()
                                Button("先退出再扫描") {
                                    Task {
                                        let msg = await store.quitInspectedAppAndRescan()
                                        appState.showToast(msg)
                                    }
                                }
                                .buttonStyle(SecondaryGlassButtonStyle())
                                .fixedSize()
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(palette.review.opacity(0.12))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                                            .strokeBorder(palette.review.opacity(0.32), lineWidth: 1)
                                    )
                            )
                        }

                        if let result = store.lastTrashResult {
                            trashResultBanner(result: result, palette: palette)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, (app.isSystemOrProtected || app.isRunning || store.lastTrashResult != nil) ? 12 : 0)

                    // Related Files Checklist
                    if store.isScanningRelated {
                        VStack(spacing: 12) {
                            MoleSpinner(size: 26)
                            Text("正在扫描「\(app.name)」的关联残留文件…")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(palette.textPrimary)
                            Text("正在检查 Application Support、Caches、Preferences、Containers、LaunchAgents、日志与安装回执")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        .padding(32)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else if let report = store.scanReport {
                        // Selection control strip
                        HStack(spacing: 8) {
                            Text("共发现 \(report.relatedFiles.count) 项关联文件 · 总计 \(ByteSizeParser.formatDecimal(report.totalBytes))")
                                .font(.system(size: 12, weight: .semibold))
                                .monospacedDigit()
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            if report.adminOnlyCount > 0 {
                                Text("含 \(report.adminOnlyCount) 项需管理员授权（默认未选）")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(palette.review)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(palette.review.opacity(0.14)))
                                    .fixedSize()
                            }

                            Spacer(minLength: 4)

                            if app.canUninstall && store.removableFilesCount > 0 {
                                Button("全选") { store.selectAllRemovable() }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.accentCyan)
                                    .buttonStyle(.plain)
                                    .fixedSize()
                                Text("·").foregroundStyle(palette.textMuted)
                                Button("全不选") { store.deselectAll() }
                                    .font(.system(size: 11.5, weight: .semibold))
                                    .foregroundStyle(palette.textSecondary)
                                    .buttonStyle(.plain)
                                    .fixedSize()
                            }
                        }
                        .padding(.horizontal, 18)
                        .padding(.top, 12)
                        .padding(.bottom, 8)

                        MoleScrollContainer {
                            VStack(alignment: .leading, spacing: 14) {
                                ForEach(report.groupedFiles) { group in
                                    relatedGroupSection(group: group, app: app, palette: palette)
                                }

                                // Optional Mole CLI fallback disclosure
                                if app.kind == .application {
                                    moleTerminalFallbackDisclosure(app: app, palette: palette)
                                }
                            }
                            .padding(.horizontal, 18)
                            .padding(.bottom, 16)
                        }
                        .frame(maxHeight: .infinity)
                    }

                    Divider().overlay(palette.cardBorder)

                    // Sticky Footer Action Bar (Consistent running total + Trash-on-confirm)
                    inspectorFooterBar(app: app, palette: palette)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 14)
                }
            } else {
                // Empty Inspector State
                VStack(spacing: 14) {
                    SquircleIcon(
                        symbol: "sparkles.rectangle.stack.fill",
                        colors: [Color(hex: 0x373AAA), Color(hex: 0x3DD6F5)],
                        size: 56,
                        iconScale: 0.48
                    )
                    Text("选择或拖入应用开始深度扫描")
                        .font(.system(size: 16, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                    Text("MoleGUI 将按 Bundle ID、应用名与可执行文件名保守匹配 ~/Library、/Library 及安装回执，展示每项路径与大小，由你逐项勾选并经确认后移至废纸篓。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 400)

                    HStack(spacing: 16) {
                        featurePill(icon: "checkmark.shield.fill", text: "路径白名单防护", palette: palette)
                        featurePill(icon: "trash.fill", text: "废纸篓可恢复", palette: palette)
                        featurePill(icon: "lock.fill", text: "系统应用受保护", palette: palette)
                    }
                    .padding(.top, 4)
                }
                .padding(32)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private func inspectorAppHeader(app: InstalledApp, palette: MolePalette) -> some View {
        let icon = NSWorkspace.shared.icon(forFile: app.path)

        return HStack(alignment: .center, spacing: 14) {
            Image(nsImage: icon)
                .resizable()
                .frame(width: 48, height: 48)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(app.name)
                        .font(.system(size: 17, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .layoutPriority(1)

                    if let ver = app.version {
                        Text("v\(ver)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(palette.bgSubtleSurface))
                            .fixedSize()
                    }

                    badgePill(app.kind.displayName, color: palette.accentEnd)
                        .fixedSize()
                }

                Text(app.bundleIdentifier == "unknown" ? "无 Bundle ID" : app.bundleIdentifier)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(palette.accentCyan)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text(store.abbreviateHomePath(app.path))
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            HStack(spacing: 8) {
                Button {
                    TerminalHandoff.revealInFinder(path: app.path)
                } label: {
                    Image(systemName: "folder")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .help("在访达中显示")

                Button {
                    store.rescanInspectedApp()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12.5))
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .help("重新扫描关联文件")
                .disabled(store.isScanningRelated)
            }
        }
    }

    private func relatedGroupSection(group: RelatedFileGroup, app: InstalledApp, palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 7) {
                Image(systemName: group.category.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(palette.accentCyan)
                Text(group.category.displayName)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
                Text("(\(group.files.count))")
                    .font(.system(size: 11.5))
                    .monospacedDigit()
                    .foregroundStyle(palette.textMuted)
                Spacer()
                Text(ByteSizeParser.formatDecimal(group.totalBytes))
                    .font(.system(size: 12, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)
            }

            VStack(spacing: 5) {
                ForEach(group.files) { file in
                    relatedFileRow(file: file, app: app, palette: palette)
                }
            }
        }
    }

    private func relatedFileRow(file: RelatedFile, app: InstalledApp, palette: MolePalette) -> some View {
        let canToggle = app.canUninstall && file.isSelectable
        let isChecked = canToggle && store.selectedFileIDs.contains(file.id)

        return HStack(spacing: 10) {
            Button {
                store.toggleFileSelection(file)
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : (canToggle ? "square" : "lock.square"))
                    .font(.system(size: 16))
                    .foregroundStyle(
                        isChecked
                            ? (file.needsAdmin ? palette.review : palette.accentCyan)
                            : (file.needsAdmin ? palette.review.opacity(0.85) : (canToggle ? palette.textMuted : palette.review.opacity(0.6)))
                    )
            }
            .buttonStyle(.plain)
            .disabled(!canToggle)

            Image(systemName: file.isDirectory ? "folder.fill" : "doc.fill")
                .font(.system(size: 12.5))
                .foregroundStyle(file.isDirectory ? palette.accentEnd : palette.textSecondary)
                .frame(width: 16)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(file.name)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(canToggle ? palette.textPrimary : palette.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(file.matchReason.displayText)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(palette.textMuted)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(palette.bgCardElevated))

                    if file.needsAdmin {
                        HStack(spacing: 3) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 8.5, weight: .bold))
                            Text("需要管理员授权")
                                .font(.system(size: 10, weight: .bold))
                        }
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Capsule().fill(palette.review.opacity(0.16)))
                        .fixedSize()
                    }
                }

                Text(store.abbreviateHomePath(file.path))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 6)

            Text(file.sizeDisplay)
                .font(.system(size: 12, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textPrimary)
                .frame(minWidth: 58, alignment: .trailing)

            Button {
                TerminalHandoff.revealInFinder(path: file.path)
            } label: {
                Image(systemName: "folder")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)
            .help("在访达中定位")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isChecked ? palette.accentEnd.opacity(0.11) : palette.bgSubtleSurface.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isChecked ? palette.accentCyan.opacity(0.32) : palette.cardBorder.opacity(0.5), lineWidth: 1)
                )
        )
        .opacity(canToggle ? (file.needsAdmin && !isChecked ? 0.88 : 1.0) : 0.65)
        .contentShape(Rectangle())
        .onTapGesture {
            if canToggle {
                store.toggleFileSelection(file)
            }
        }
    }

    private func moleTerminalFallbackDisclosure(app: InstalledApp, palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeOut(duration: 0.18)) {
                    showMoleFallback.toggle()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: showMoleFallback ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .bold))
                    Text("备用方式：使用 Mole CLI 在终端中卸载")
                        .font(.system(size: 12, weight: .semibold))
                    Spacer()
                }
                .foregroundStyle(palette.textSecondary)
            }
            .buttonStyle(.plain)

            if showMoleFallback {
                VStack(alignment: .leading, spacing: 8) {
                    let cmd = store.terminalCommandForInspectedApp()
                    Text(cmd)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(Color(hex: 0xD6E0F5))
                        .textSelection(.enabled)
                        .padding(9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 9).fill(Color(hex: 0x09071A)))

                    HStack(spacing: 8) {
                        Button {
                            TerminalHandoff.copyAndOpenTerminal(command: cmd)
                            appState.showToast("已复制 Mole 卸载命令并打开终端，请手动确认执行")
                        } label: {
                            Label("在终端中卸载", systemImage: "terminal.fill")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .disabled(!app.canUninstall)

                        Button {
                            store.previewWithMoleDryRun()
                        } label: {
                            Label(store.isPreviewingMole ? "预览中…" : "Mole dry-run 对照", systemImage: "eye")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .disabled(store.isPreviewingMole)
                    }

                    if let preview = store.molePreview {
                        TerminalLogCard(
                            title: "mo uninstall --dry-run 原始输出",
                            logText: preview.rawLog,
                            isRunning: store.isPreviewingMole,
                            isExpanded: $showRawLog
                        )
                    }
                }
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                )
            }
        }
        .padding(.top, 4)
    }

    private func inspectorFooterBar(app: InstalledApp, palette: MolePalette) -> some View {
        HStack(alignment: .center, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("已勾选移至废纸篓（可恢复）")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(ByteSizeParser.formatDecimal(store.selectedTotalBytes))
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(store.selectedFiles.isEmpty ? palette.textMuted : palette.accentCyan)
                        .fixedSize()
                    Text("共 \(store.selectedFiles.count) 项")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.textSecondary)
                        .fixedSize()
                }
            }

            Spacer(minLength: 8)

            if app.kind == .application {
                Button {
                    let cmd = store.terminalCommandForInspectedApp()
                    TerminalHandoff.copyAndOpenTerminal(command: cmd)
                    appState.showToast("已复制卸载命令并打开终端（不会自动执行）")
                } label: {
                    Label("在终端中卸载", systemImage: "terminal")
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .fixedSize()
                .disabled(!app.canUninstall)
            }

            Button {
                if let req = store.buildTrashConfirmationRequest() {
                    appState.requestConfirmation(req) {
                        store.executeConfirmedTrashRemoval()
                    }
                }
            } label: {
                Label(
                    store.isTrashing ? "正在移至废纸篓…" : "移到废纸篓…",
                    systemImage: "trash.fill"
                )
            }
            .buttonStyle(DestructiveGradientButtonStyle())
            .fixedSize()
            .disabled(!store.canRequestTrashRemoval)
        }
    }

    // MARK: - Small UI Helpers

    private func trashResultBanner(result: TrashRemovalResult, palette: MolePalette) -> some View {
        let accent: Color = result.wasAdminCancelled || result.failedCount > 0 ? palette.review : palette.safe
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: result.wasAdminCancelled ? "info.circle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        result.wasAdminCancelled
                            ? "已移至废纸篓 \(result.trashedPaths.count) 项 · 管理员授权已取消（未自动重试）"
                            : "已将 \(result.trashedPaths.count) 项移至废纸篓，释放 \(ByteSizeParser.formatDecimal(result.freedBytes))"
                    )
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(accent)
                    Text("所有已移除项目均位于系统废纸篓中，可随时还原。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 0)
            }

            if !result.itemResults.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(result.itemResults.prefix(8)) { item in
                        let outcomeColor: Color = {
                            switch item.outcome {
                            case .trashed: return palette.safe
                            case .cancelled: return palette.review
                            case .skipped: return palette.textSecondary
                            case .failed: return palette.accentOrange
                            }
                        }()
                        HStack(spacing: 6) {
                            badgePill(item.outcome.statusBadge, color: outcomeColor)
                            Text(item.name)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(palette.textPrimary)
                                .lineLimit(1)
                            if let detail = item.outcome.detailText {
                                Text("· \(detail)")
                                    .font(.system(size: 11))
                                    .foregroundStyle(palette.textMuted)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                            }
                            Spacer()
                        }
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(accent.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(accent.opacity(0.32), lineWidth: 1)
                )
        )
    }

    private func statusBanner(icon: String, color: Color, title: String, detail: String) -> some View {
        let palette = MolePalette(colorScheme: colorScheme)
        return HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(color)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(color)
                Text(detail)
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(color.opacity(0.11))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(color.opacity(0.32), lineWidth: 1)
                )
        )
    }

    private func badgePill(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 10, weight: .bold))
            .foregroundStyle(color)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(Capsule().fill(color.opacity(0.15)))
    }

    private func featurePill(icon: String, text: String, palette: MolePalette) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11))
                .foregroundStyle(palette.accentCyan)
            Text(text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(palette.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Capsule().fill(palette.bgSubtleSurface))
    }

    // MARK: - Drag & Drop Handler

    private func handleFileProviders(_ providers: [NSItemProvider]) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        guard !fileProviders.isEmpty else { return false }

        Task {
            var urls: [URL] = []
            for provider in fileProviders {
                if let url = await loadFileURL(from: provider) {
                    urls.append(url)
                }
            }
            guard !urls.isEmpty else { return }
            if let feedback = await store.handleDroppedURLs(urls) {
                appState.showToast(feedback)
            }
        }
        return true
    }

    private func loadFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                if let data = item as? Data,
                   let url = URL(dataRepresentation: data, relativeTo: nil) {
                    continuation.resume(returning: url)
                } else if let url = item as? URL {
                    continuation.resume(returning: url)
                } else if let str = item as? String, let url = URL(string: str) {
                    continuation.resume(returning: url)
                } else {
                    continuation.resume(returning: nil)
                }
            }
        }
    }
}
