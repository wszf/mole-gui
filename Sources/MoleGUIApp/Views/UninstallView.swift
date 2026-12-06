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
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.moleForceReduceMotion) private var forceReduceMotion
    @Bindable var appState: AppState

    private var reduceMotion: Bool {
        systemReduceMotion || forceReduceMotion
    }

    @State private var searchText = ""
    @State private var sortMode: SortMode = .sizeDesc
    @State private var isDropTargeted = false
    @State private var showMoleFallback = false
    @State private var showRawLog = false

    private var store: UninstallStore { appState.uninstallStore }

    private var inspectorMode: UninstallInspectorMode {
        UninstallInspectorMode.resolve(
            showsProgressStage: store.showsTrashProgressStage && store.trashProgress != nil,
            showsFullPostTrashResultCard: store.showsFullPostTrashResultCard,
            postTrashStateID: store.postTrashState?.id,
            missingNoticeID: store.missingAppNotice?.id,
            inspectedAppID: store.inspectedApp?.id,
            scanDate: store.scanReport?.scannedAt
        )
    }

    private var inventoryScrollResetToken: String {
        "\(store.activeTab.rawValue)|\(sortMode.rawValue)|\(searchText)|\(store.inventoryScrollResetNonce)"
    }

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

                // Category tabs (Apps / Plugins / Widgets / Preference Panes)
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

                // Two-column layout: Left Searchable List + Right Related Files / Result Inspector
                HStack(alignment: .top, spacing: 14) {
                    leftInventoryColumn(palette: palette)
                        .frame(width: 328)
                        .frame(minHeight: 0, maxHeight: .infinity)

                    rightInspectorColumn(palette: palette)
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
                }
                .frame(minHeight: 0, maxHeight: .infinity)
            }
            .padding(.horizontal, 22)
            .padding(.top, 18)
            .padding(.bottom, 18)
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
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
                    MoleScrollContainer(resetID: inventoryScrollResetToken) {
                        LazyVStack(spacing: 6) {
                            ForEach(filteredItems) { item in
                                inventoryRow(item: item, palette: palette)
                            }
                        }
                        .padding(3)
                    }
                    .frame(minHeight: 0, maxHeight: .infinity)
                }
            }
            .frame(minHeight: 0, maxHeight: .infinity)
        }
    }

    private func inventoryRow(item: InstalledApp, palette: MolePalette) -> some View {
        let isActive = inspectorMode.highlightedInventoryAppID == item.id

        return HStack(spacing: 10) {
            safeAppIconView(for: item.path, size: 32, palette: palette)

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
            store.inspectApp(item, orderedVisibleItems: filteredItems)
        }
    }

    // MARK: - Right Column: Result Card / Missing-Bundle Card / Related Files Inspector

    private func rightInspectorColumn(palette: MolePalette) -> some View {
        let mode = inspectorMode
        // Pure in-content container: never attach `.toolbar`, `.navigationTitle`, or `.searchable`
        // to any inspector branch (empty, live, protected banner, running banner, post-trash result,
        // or missing-bundle card) so window chrome and `.hiddenTitleBar` safe area stay invariant.
        return GlassCard(padding: 0, cornerRadius: 18) {
            Group {
                if store.showsTrashProgressStage, let progress = store.trashProgress {
                    MoleScrollContainer(resetID: mode.scrollResetToken) {
                        OperationProgressStage(
                            title: "正在将「\(store.inspectedApp?.name ?? "所选应用")」移至废纸篓",
                            subtitle: "所有已选项目均仅移至系统废纸篓（可恢复），完成后支持一键撤销",
                            style: .trash,
                            progress: progress,
                            completion: store.trashCompletionTransition,
                            isCancelling: store.isCancellingTrash,
                            compact: true,
                            itemUnitLabel: "项",
                            onCancel: store.trashCompletionTransition == nil ? {
                                store.requestCancelTrash()
                            } : nil
                        )
                        .padding(16)
                    }
                    .id(mode.branchIdentity)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .scale(scale: 0.985)))
                } else if store.showsFullPostTrashResultCard, let post = store.postTrashState {
                    fullPostTrashResultCard(post: post, scrollResetID: mode.scrollResetToken, palette: palette)
                        .id(mode.branchIdentity)
                        .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: 6)))
                } else if let notice = store.missingAppNotice {
                    missingAppStateCard(notice: notice, scrollResetID: mode.scrollResetToken, palette: palette)
                        .id(mode.branchIdentity)
                } else if let app = store.inspectedApp {
                    liveAppInspector(app: app, scrollResetID: mode.scrollResetToken, palette: palette)
                        .id(mode.branchIdentity)
                } else {
                    emptyInspectorState(scrollResetID: mode.scrollResetToken, palette: palette)
                        .id(mode.branchIdentity)
                }
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading)
            .clipped()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.24), value: mode.branchIdentity)
        }
    }

    // MARK: - First-Class Post-Trash Result Card (Full Pane)

    private func fullPostTrashResultCard(
        post: UninstallPostTrashState,
        scrollResetID: String,
        palette: MolePalette
    ) -> some View {
        let result = post.result
        let accent: Color = result.hasPartialFailure ? palette.review : palette.safe

        return VStack(spacing: 0) {
            // Hero Result Header (always pinned at top of the right panel, never scrolled off-screen)
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: .top, spacing: 14) {
                    SquircleIcon(
                        symbol: result.hasPartialFailure ? "exclamationmark.triangle.fill" : "checkmark.seal.fill",
                        colors: result.hasPartialFailure
                            ? [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)]
                            : [Color(hex: 0x22B573), Color(hex: 0x3DD6F5)],
                        size: 46,
                        iconScale: 0.48
                    )

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(result.hasPartialFailure ? "部分移至废纸篓" : "已移至废纸篓")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(accent)
                            badgePill("可恢复", color: palette.accentCyan)
                        }

                        Text("已将 \(result.trashedPaths.count) 项移至废纸篓 · 预计释放 \(ByteSizeParser.formatDecimal(result.freedBytes))")
                            .font(.system(size: 18, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(2)
                            .layoutPriority(1)

                        Text("目标应用：\(post.app.name)（\(post.app.bundleIdentifier == "unknown" ? store.abbreviateHomePath(post.app.path) : post.app.bundleIdentifier)）· 已从左侧列表移除并同步刷新磁盘空间")
                            .font(.system(size: 11.5))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(2)
                            .layoutPriority(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Compact metrics strip so hero gives immediate summary at a glance
                HStack(spacing: 10) {
                    resultMetricChip(
                        icon: "trash.fill",
                        label: "移入废纸篓",
                        value: "\(result.trashedPaths.count) 项",
                        tint: accent,
                        palette: palette
                    )
                    resultMetricChip(
                        icon: "internaldrive",
                        label: "涉及体积",
                        value: ByteSizeParser.formatDecimal(result.freedBytes),
                        tint: palette.accentCyan,
                        palette: palette
                    )
                    resultMetricChip(
                        icon: "arrow.uturn.backward.circle",
                        label: "恢复保障",
                        value: result.canUndo ? "支持一键撤销" : "位于系统废纸篓",
                        tint: palette.accentEnd,
                        palette: palette
                    )
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 16)

            Divider().overlay(palette.cardBorder)

            // Body: Moved Items + Partial Failures + Next-Step Suggestions (scrolls independently, resets to top)
            MoleScrollContainer(resetID: scrollResetID) {
                VStack(alignment: .leading, spacing: 14) {
                    if let restore = post.restoreResult {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 8) {
                                Image(systemName: restore.isFullSuccess ? "arrow.uturn.backward.circle.fill" : "exclamationmark.circle.fill")
                                    .foregroundStyle(restore.isFullSuccess ? palette.safe : palette.review)
                                Text("撤销还原结果：已还原 \(restore.restoredPaths.count) 项，\(restore.failures.count) 项未还原")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(palette.textPrimary)
                            }
                            ForEach(restore.failures) { fail in
                                HStack(spacing: 6) {
                                    badgePill(fail.outcome.statusBadge, color: palette.accentOrange)
                                    Text(fail.name)
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(palette.textPrimary)
                                    if let reason = fail.outcome.detailText {
                                        Text("· \(reason)")
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                }
                            }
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

                    // Moved items list
                    VStack(alignment: .leading, spacing: 7) {
                        HStack {
                            Text("已移入废纸篓的项目（\(max(result.trashedRecords.count, result.trashedPaths.count)) 项）")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(palette.textPrimary)
                            Spacer()
                            Text("最近操作 · 可随时撤销")
                                .font(.system(size: 11))
                                .foregroundStyle(palette.textMuted)
                        }

                        if result.trashedRecords.isEmpty {
                            ForEach(result.trashedPaths, id: \.self) { path in
                                movedPathRow(
                                    categoryLabel: "已移至废纸篓",
                                    path: path,
                                    sizeDisplay: "--",
                                    palette: palette
                                )
                            }
                        } else {
                            ForEach(result.trashedRecords) { record in
                                movedPathRow(
                                    categoryLabel: record.category.displayName,
                                    path: record.originalPath,
                                    sizeDisplay: record.sizeDisplay,
                                    palette: palette
                                )
                            }
                        }
                    }

                    // Failures / skips / admin-cancelled items if any
                    let nonSuccessItems = result.itemResults.filter { $0.outcome != .trashed }
                    if !nonSuccessItems.isEmpty {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("未移入废纸篓的项目（\(nonSuccessItems.count) 项）")
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundStyle(palette.review)

                            ForEach(nonSuccessItems) { item in
                                HStack(spacing: 8) {
                                    badgePill(item.outcome.statusBadge, color: outcomeColor(item.outcome, palette: palette))
                                    VStack(alignment: .leading, spacing: 1.5) {
                                        Text(item.name)
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(palette.textPrimary)
                                        Text(item.outcome.detailText ?? store.abbreviateHomePath(item.path))
                                            .font(.system(size: 11))
                                            .foregroundStyle(palette.textSecondary)
                                            .lineLimit(2)
                                    }
                                    Spacer()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .fill(palette.review.opacity(0.08))
                                )
                            }
                        }
                    }

                    // Next-step guidance card so short item lists feel purposeful and complete (no dead void)
                    postTrashNextStepsCard(palette: palette)
                }
                .padding(16)
            }
            .frame(minHeight: 0, maxHeight: .infinity)

            Divider().overlay(palette.cardBorder)

            // Footer Actions: Reveal in Trash / Undo / Done (always pinned & visible without scrolling)
            HStack(spacing: 10) {
                Button {
                    if !store.revealLastTrashedInFinder() {
                        appState.showToast("废纸篓中未找到已记录的目标路径（可能已被清空或手动移出）")
                    }
                } label: {
                    Label("在废纸篓中显示", systemImage: "trash")
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .fixedSize()
                .disabled(!result.canRevealInTrash)

                Button {
                    Task {
                        let msg = await store.undoLastTrash()
                        appState.showToast(msg)
                    }
                } label: {
                    Label(store.isUndoingTrash ? "正在还原…" : "撤销", systemImage: "arrow.uturn.backward")
                }
                .buttonStyle(SecondaryGlassButtonStyle())
                .fixedSize()
                .disabled(!result.canUndo || store.isUndoingTrash)

                if !result.trashedPaths.isEmpty {
                    Button {
                        appState.requestEmptyTrashConfirmation()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash.slash")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("清空废纸篓…")
                                .font(.system(size: 12.5, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.accentOrange)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7.5)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.accentOrange.opacity(0.38), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(appState.isEmptyingTrash)
                }

                Spacer(minLength: 8)

                Button {
                    let nextName = store.pendingNextApp?.name
                    store.dismissPostActionAndSelectNext(orderedVisibleItems: filteredItems)
                    if let nextName {
                        appState.showToast("已完成卸载并切换至「\(nextName)」")
                    }
                } label: {
                    Label(store.pendingNextApp != nil ? "完成并查看下一款" : "完成", systemImage: "checkmark")
                }
                .buttonStyle(PrimaryGradientButtonStyle())
                .fixedSize()
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 13)
        }
    }

    private func resultMetricChip(
        icon: String,
        label: String,
        value: String,
        tint: Color,
        palette: MolePalette
    ) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(tint)
            VStack(alignment: .leading, spacing: 1) {
                Text(label)
                    .font(.system(size: 10))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
                Text(value)
                    .font(.system(size: 12, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(0.72))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 0.8)
                )
        )
    }

    private func postTrashNextStepsCard(palette: MolePalette) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(palette.accentCyan)
                Text("下一步建议")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                Text("清空系统废纸篓后正式释放磁盘空间")
                    .font(.system(size: 10.5))
                    .foregroundStyle(palette.textMuted)
                    .lineLimit(1)
            }

            if let nextApp = store.pendingNextApp, UninstallPostActionHelper.isAppBundlePresent(nextApp) {
                HStack(spacing: 10) {
                    safeAppIconView(for: nextApp.path, size: 30, palette: palette)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text("继续检查下一款：\(nextApp.name)")
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(palette.textPrimary)
                            .lineLimit(1)
                        Text("\(nextApp.sizeDisplay) · \(nextApp.bundleIdentifier == "unknown" ? store.abbreviateHomePath(nextApp.path) : nextApp.bundleIdentifier)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 8)
                    Button {
                        let nextName = nextApp.name
                        store.dismissPostActionAndSelectNext(orderedVisibleItems: filteredItems)
                        appState.showToast("已切换至「\(nextName)」")
                    } label: {
                        Label("查看下一款", systemImage: "arrow.right")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(palette.bgCard.opacity(0.65))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 0.8)
                        )
                )
            } else {
                Text("可从左侧列表选择其他项目、将 .app / 插件拖入上方扫描区，或切换「插件 / 小组件 / 偏好设置面板」继续清理。")
                    .font(.system(size: 11.5))
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(2)
            }
        }
        .padding(12)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(0.55))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 0.9)
                )
        )
    }

    // MARK: - First-Class Missing-Bundle / 「已移除」 Card (Reported Example App Bug Fix)

    private func missingAppStateCard(
        notice: MissingAppNotice,
        scrollResetID: String,
        palette: MolePalette
    ) -> some View {
        MoleScrollContainer(resetID: scrollResetID) {
            VStack(spacing: 14) {
                SquircleIcon(
                    symbol: "app.badge.checkmark.fill",
                    colors: [Color(hex: 0x5B5E8E), Color(hex: 0x3DD6F5)],
                    size: 52,
                    iconScale: 0.48
                )

                VStack(spacing: 6) {
                    badgePill("已移除", color: palette.accentCyan)

                    Text("「\(notice.app.name)」已不在原路径")
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.center)

                    Text("此应用已不在原路径（可能已在访达、系统废纸篓或其他工具中删除），已自动从应用列表中移除，所有卸载操作已禁用。")
                        .font(.system(size: 12.5))
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 420)
                }

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("原路径")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.textMuted)
                            .frame(width: 58, alignment: .leading)
                        Text(store.abbreviateHomePath(notice.app.path))
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    if notice.app.bundleIdentifier != "unknown" && !notice.app.bundleIdentifier.isEmpty {
                        HStack(spacing: 8) {
                            Text("Bundle ID")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(palette.textMuted)
                                .frame(width: 58, alignment: .leading)
                            Text(notice.app.bundleIdentifier)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                }
                .padding(12)
                .frame(maxWidth: 420, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(palette.bgSubtleSurface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(palette.cardBorder, lineWidth: 1)
                        )
                )

                HStack(spacing: 10) {
                    Button {
                        store.loadItems(for: store.activeTab, force: true)
                        store.dismissPostActionAndSelectNext(orderedVisibleItems: filteredItems)
                    } label: {
                        Label("刷新全部列表", systemImage: "arrow.clockwise")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()

                    Button {
                        store.dismissPostActionAndSelectNext(orderedVisibleItems: filteredItems)
                    } label: {
                        Label(store.pendingNextApp != nil ? "查看下一款应用" : "返回列表", systemImage: "arrow.right")
                    }
                    .buttonStyle(PrimaryGradientButtonStyle())
                    .fixedSize()
                }
                .padding(.top, 2)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(minHeight: 0, maxHeight: .infinity)
    }

    // MARK: - Live App Inspector

    private func liveAppInspector(
        app: InstalledApp,
        scrollResetID: String,
        palette: MolePalette
    ) -> some View {
        VStack(spacing: 0) {
            inspectorAppHeader(app: app, palette: palette)
                .padding(18)

            Divider().overlay(palette.cardBorder)

            // Status / Protection / Running / Partial Post-Trash Banners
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

                // Inline Result Card for partial failure or leftovers-only removal (remaining files still shown below)
                if let post = store.postTrashState {
                    partialTrashResultBanner(post: post, palette: palette)
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, (app.isSystemOrProtected || app.isRunning || store.postTrashState != nil) ? 12 : 0)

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
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text("共发现 \(report.relatedFiles.count) 项关联文件 · 总计 \(ByteSizeParser.formatDecimal(report.totalBytes))")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.textSecondary)
                            .lineLimit(1)
                            .truncationMode(.tail)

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

                    if report.adminOnlyCount > 0 {
                        HStack(spacing: 5) {
                            Image(systemName: "lock.fill")
                                .font(.system(size: 9.5, weight: .bold))
                            Text("含 \(report.adminOnlyCount) 项需管理员授权（默认未选，勾选后由系统弹窗授权）")
                                .font(.system(size: 10.5, weight: .semibold))
                                .lineLimit(1)
                                .truncationMode(.tail)
                        }
                        .foregroundStyle(palette.review)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Capsule().fill(palette.review.opacity(0.14)))
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 12)
                .padding(.bottom, 8)

                MoleScrollContainer(resetID: scrollResetID) {
                    VStack(alignment: .leading, spacing: 14) {
                        ForEach(report.groupedFiles) { group in
                            relatedGroupSection(group: group, app: app, palette: palette)
                        }

                        if app.kind == .application && store.canUseTerminalHandoff {
                            moleTerminalFallbackDisclosure(app: app, palette: palette)
                        }
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 16)
                }
                .frame(minHeight: 0, maxHeight: .infinity)
            }

            Divider().overlay(palette.cardBorder)

            inspectorFooterBar(app: app, palette: palette)
                .padding(.horizontal, 18)
                .padding(.vertical, 13)
        }
    }

    private func emptyInspectorState(scrollResetID: String, palette: MolePalette) -> some View {
        MoleScrollContainer(resetID: scrollResetID) {
            VStack(spacing: 14) {
                SquircleIcon(
                    symbol: "sparkles.rectangle.stack.fill",
                    colors: [Color(hex: 0x373AAA), Color(hex: 0x3DD6F5)],
                    size: 54,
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

                HStack(spacing: 12) {
                    featurePill(icon: "checkmark.shield.fill", text: "路径白名单防护", palette: palette)
                    featurePill(icon: "trash.fill", text: "废纸篓可恢复", palette: palette)
                    featurePill(icon: "lock.fill", text: "系统应用受保护", palette: palette)
                }
                .padding(.top, 4)
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity, alignment: .center)
        }
        .frame(minHeight: 0, maxHeight: .infinity)
    }

    private func inspectorAppHeader(app: InstalledApp, palette: MolePalette) -> some View {
        HStack(alignment: .center, spacing: 14) {
            safeAppIconView(for: app.path, size: 48, palette: palette)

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
                .disabled(!UninstallPostActionHelper.isAppBundlePresent(app))

                Button {
                    store.rescanInspectedApp(orderedVisibleItems: filteredItems)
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
                        .disabled(!store.canUseTerminalHandoff)

                        Button {
                            store.previewWithMoleDryRun()
                        } label: {
                            Label(store.isPreviewingMole ? "预览中…" : "Mole dry-run 对照", systemImage: "eye")
                        }
                        .buttonStyle(SecondaryGlassButtonStyle())
                        .disabled(store.isPreviewingMole || !store.canUseTerminalHandoff)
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
                .disabled(!store.canUseTerminalHandoff)
            }

            Button {
                if let req = store.buildTrashConfirmationRequest() {
                    let currentOrder = filteredItems
                    appState.requestConfirmation(req) {
                        store.executeConfirmedTrashRemoval(orderedVisibleItems: currentOrder)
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

    // MARK: - Inline Partial Result Banner (When Residual Items Remain Below)

    private func partialTrashResultBanner(post: UninstallPostTrashState, palette: MolePalette) -> some View {
        let result = post.result
        let accent: Color = result.hasPartialFailure ? palette.review : palette.safe

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: result.hasPartialFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        result.wasAdminCancelled
                            ? "已移至废纸篓 \(result.trashedPaths.count) 项（\(ByteSizeParser.formatDecimal(result.freedBytes))）· 管理员授权已取消（未自动重试）"
                            : "已将 \(result.trashedPaths.count) 项移至废纸篓，释放 \(ByteSizeParser.formatDecimal(result.freedBytes)) · 下方为剩余仍存在的项目"
                    )
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(accent)
                    Text("已移入废纸篓的项目可随时还原；下方保留尚未移除或失败的项目供继续处理。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 0)
            }

            if !result.itemResults.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(result.itemResults.prefix(6)) { item in
                        HStack(spacing: 6) {
                            badgePill(item.outcome.statusBadge, color: outcomeColor(item.outcome, palette: palette))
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
            }

            HStack(spacing: 8) {
                if result.canRevealInTrash {
                    Button {
                        if !store.revealLastTrashedInFinder() {
                            appState.showToast("废纸篓中未找到已记录的目标路径")
                        }
                    } label: {
                        Label("在废纸篓中显示", systemImage: "trash")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                }

                if result.canUndo {
                    Button {
                        Task {
                            let msg = await store.undoLastTrash()
                            appState.showToast(msg)
                        }
                    } label: {
                        Label(store.isUndoingTrash ? "正在还原…" : "撤销", systemImage: "arrow.uturn.backward")
                    }
                    .buttonStyle(SecondaryGlassButtonStyle())
                    .fixedSize()
                    .disabled(store.isUndoingTrash)
                }

                if !result.trashedPaths.isEmpty {
                    Button {
                        appState.requestEmptyTrashConfirmation()
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "trash.slash")
                                .font(.system(size: 11.5, weight: .semibold))
                            Text("清空废纸篓…")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(palette.accentOrange)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(palette.accentOrange.opacity(colorScheme == .dark ? 0.14 : 0.10))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                                        .strokeBorder(palette.accentOrange.opacity(0.38), lineWidth: 1)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize()
                    .disabled(appState.isEmptyingTrash)
                }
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

    // MARK: - Small UI Helpers

    @ViewBuilder
    private func safeAppIconView(for path: String, size: CGFloat, palette: MolePalette) -> some View {
        if FileManager.default.fileExists(atPath: path) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .frame(width: size, height: size)
        } else {
            SquircleIcon(
                symbol: "app.dashed",
                colors: [Color(hex: 0x575466), Color(hex: 0x848AC2)],
                size: size,
                iconScale: 0.48
            )
        }
    }

    private func movedPathRow(categoryLabel: String, path: String, sizeDisplay: String, palette: MolePalette) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 12))
                .foregroundStyle(palette.safe)
            badgePill(categoryLabel, color: palette.accentEnd)
            Text(store.abbreviateHomePath(path))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 6)
            Text(sizeDisplay)
                .font(.system(size: 11.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(palette.textSecondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(palette.bgSubtleSurface.opacity(0.75))
        )
    }

    private func outcomeColor(_ outcome: TrashItemOutcome, palette: MolePalette) -> Color {
        switch outcome {
        case .trashed: return palette.safe
        case .cancelled: return palette.review
        case .skipped: return palette.textSecondary
        case .failed: return palette.accentOrange
        }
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
                    .lineLimit(3)
                    .layoutPriority(1)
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
            .fixedSize()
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
