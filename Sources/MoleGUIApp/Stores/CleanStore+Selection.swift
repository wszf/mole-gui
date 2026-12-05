import Foundation
import MoleCore

// MARK: - Filtered View Projections

struct FilteredCleanGroup: Identifiable {
    let group: CleanSnapshotGroup
    let visibleItems: [CleanPathItem]
    let totalMatchingItems: Int

    var id: String { group.id }
}

struct FilteredCleanSection: Identifiable {
    let section: CleanSnapshotSection
    let groups: [FilteredCleanGroup]

    var id: String { section.id }
}

// MARK: - CleanStore Per-Item Selection & Execution Extension (p7)

extension CleanStore {
    static let defaultGroupPageSize = 200

    var hasPerItemSelection: Bool {
        snapshot != nil && selectionModel != nil
    }

    var effectiveSelectedCount: Int {
        selectionModel?.selectedCount ?? 0
    }

    var effectiveSelectedBytes: Int64 {
        selectionModel?.selectedBytes ?? 0
    }

    var effectiveSelectedHasUnmeasured: Bool {
        selectionModel?.selectedHasUnmeasured ?? false
    }

    var effectiveUnselectedCount: Int {
        selectionModel?.unselectedSelectableCount ?? 0
    }

    var effectiveSelectedCautionCount: Int {
        selectionModel?.selectedCautionCount ?? 0
    }

    var allSectionsExpanded: Bool {
        guard let snapshot, !snapshot.sections.isEmpty else { return false }
        return snapshot.sections.allSatisfy { expandedSectionIDs.contains($0.id) }
    }

    func applyLoadedSnapshot(_ loaded: CleanSnapshot?) {
        self.snapshot = loaded
        if let loaded {
            self.selectionModel = CleanSelectionModel(snapshot: loaded)
            self.expandedSectionIDs = []
            self.expandedGroupIDs = []
            self.visibleLimitByGroup = [:]
        } else {
            self.selectionModel = nil
            self.expandedSectionIDs = []
            self.expandedGroupIDs = []
            self.visibleLimitByGroup = [:]
        }
    }

    // MARK: - Selection Mutations

    func toggleItemSelection(_ itemID: String) {
        selectionModel?.toggleItem(itemID)
    }

    func toggleGroupSelection(_ groupID: String) {
        selectionModel?.toggleGroup(groupID)
    }

    func toggleSectionSelection(_ sectionID: String) {
        selectionModel?.toggleSection(sectionID)
    }

    func toggleGlobalSelection() {
        selectionModel?.toggleAll()
    }

    func selectSafeDefaults() {
        selectionModel?.selectSafeDefaults()
    }

    // MARK: - Expansion & Paging

    func toggleSectionExpanded(_ sectionID: String) {
        if expandedSectionIDs.contains(sectionID) {
            expandedSectionIDs.remove(sectionID)
        } else {
            expandedSectionIDs.insert(sectionID)
        }
    }

    func toggleGroupExpanded(_ groupID: String) {
        if expandedGroupIDs.contains(groupID) {
            expandedGroupIDs.remove(groupID)
        } else {
            expandedGroupIDs.insert(groupID)
        }
    }

    func toggleExpandCollapseAll() {
        guard let snapshot else { return }
        if allSectionsExpanded {
            expandedSectionIDs.removeAll()
            expandedGroupIDs.removeAll()
        } else {
            expandedSectionIDs = Set(snapshot.sections.map(\.id))
        }
    }

    func visibleLimit(forGroup groupID: String) -> Int {
        visibleLimitByGroup[groupID] ?? Self.defaultGroupPageSize
    }

    func showMoreItems(forGroup groupID: String, step: Int = CleanStore.defaultGroupPageSize) {
        visibleLimitByGroup[groupID] = visibleLimit(forGroup: groupID) + step
    }

    // MARK: - Filtering & Sorting

    func filteredSections() -> [FilteredCleanSection] {
        guard let snapshot, let model = selectionModel else { return [] }
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let isSearching = !query.isEmpty

        var result: [FilteredCleanSection] = []
        for section in snapshot.sections {
            let sectionMatchesQuery = isSearching && (
                section.localizedTitle.lowercased().contains(query)
                    || section.title.lowercased().contains(query)
            )

            var filteredGroups: [FilteredCleanGroup] = []
            for group in section.groups {
                let groupMatchesQuery = isSearching && (
                    group.title.lowercased().contains(query)
                        || (group.subtitle?.lowercased().contains(query) ?? false)
                        || (group.reconciledCategoryTitle?.lowercased().contains(query) ?? false)
                )

                var matchingItems: [CleanPathItem] = []
                for item in group.items {
                    if showSelectedOnly && !model.isSelected(itemID: item.id) {
                        continue
                    }
                    if isSearching && !sectionMatchesQuery && !groupMatchesQuery {
                        let hit = item.name.lowercased().contains(query)
                            || item.displayPath.lowercased().contains(query)
                            || item.path.lowercased().contains(query)
                        if !hit { continue }
                    }
                    matchingItems.append(item)
                }

                guard !matchingItems.isEmpty else { continue }

                switch sortOrder {
                case .sizeDescending:
                    matchingItems.sort { a, b in
                        let sa = a.sizeBytes ?? -1
                        let sb = b.sizeBytes ?? -1
                        if sa != sb { return sa > sb }
                        return a.displayPath.localizedCaseInsensitiveCompare(b.displayPath) == .orderedAscending
                    }
                case .nameAscending:
                    matchingItems.sort { a, b in
                        a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
                    }
                }

                let limit = visibleLimit(forGroup: group.id)
                let visible = matchingItems.count > limit ? Array(matchingItems.prefix(limit)) : matchingItems
                filteredGroups.append(
                    FilteredCleanGroup(
                        group: group,
                        visibleItems: visible,
                        totalMatchingItems: matchingItems.count
                    )
                )
            }

            guard !filteredGroups.isEmpty else { continue }

            switch sortOrder {
            case .sizeDescending:
                filteredGroups.sort { a, b in
                    if a.group.totalMeasuredBytes != b.group.totalMeasuredBytes {
                        return a.group.totalMeasuredBytes > b.group.totalMeasuredBytes
                    }
                    return a.group.title.localizedCaseInsensitiveCompare(b.group.title) == .orderedAscending
                }
            case .nameAscending:
                filteredGroups.sort { a, b in
                    a.group.title.localizedCaseInsensitiveCompare(b.group.title) == .orderedAscending
                }
            }

            result.append(FilteredCleanSection(section: section, groups: filteredGroups))
        }

        return result
    }

    // MARK: - Confirmation Sheet Request (Per-Item Selection)

    func buildSelectionConfirmationRequest() -> DestructiveConfirmationRequest? {
        guard let model = selectionModel, model.selectedCount > 0 else {
            return buildConfirmationRequest()
        }

        let selectedCount = model.selectedCount
        let unselectedCount = model.unselectedSelectableCount
        let sizeText = ByteSizeParser.formatDecimal(model.selectedBytes, includePlus: model.selectedHasUnmeasured)

        let sectionLines = model.sectionBreakdownForConfirmation().map { sec in
            let secSize = ByteSizeParser.formatDecimal(sec.selectedBytes, includePlus: sec.hasUnmeasured)
            return "\(sec.localizedTitle) · 已选 \(sec.selectedCount) 项 · \(secSize)"
        }

        let largestLines = model.largestSelectedItems(limit: 8).map { item in
            let riskTag = item.risk == .caution ? " [谨慎]" : ""
            return "\(item.displayPath) · \(item.sizeText)\(riskTag)"
        }

        let useFullMoleShortcutForPermanent = model.isEntireSnapshotSelected && activeFixtureHomeDirectory == nil

        let trashCommandDisplay = "移至废纸篓（FileManager.trashItem · 已选 \(selectedCount) 项，保留未选 \(unselectedCount) 项）"
        let trashWarning = "默认移至系统废纸篓（可恢复），清空废纸篓后才会真正释放磁盘空间；正在运行的应用缓存与受保护路径会自动跳过。"

        let permanentCommandDisplay: String
        let permanentWarning: String
        if useFullMoleShortcutForPermanent {
            permanentCommandDisplay = "mo clean（已全选本次扫描全部项，将调用 Mole 原生清理并应用内置安全保护）"
            permanentWarning = "永久删除不可恢复（不进废纸篓）。因已全选本次扫描全部项目，确认后将调用原生 mo clean 执行清理。"
        } else {
            permanentCommandDisplay = "逐项永久删除（FileManager.removeItem · 已选 \(selectedCount) 项，保留未选 \(unselectedCount) 项）"
            permanentWarning = "永久删除不可恢复（不进废纸篓），不会调用 rm -rf，仅删除已勾选的 \(selectedCount) 项并逐项复核安全规则。"
        }

        return DestructiveConfirmationRequest(
            title: "确认清理所选项目？",
            subtitle: "已选 \(selectedCount) 项（约 \(sizeText)），未选 \(unselectedCount) 项将保留",
            commandDisplay: trashCommandDisplay,
            arguments: useFullMoleShortcutForPermanent ? ["clean"] : [],
            estimatedBytes: model.selectedBytes,
            estimatedDisplay: sizeText,
            categories: sectionLines,
            deletionBehavior: .trash,
            confirmButtonLabel: "移至废纸篓 \(sizeText)",
            warningNote: trashWarning,
            adminAuthorizedCount: 0,
            largestItemsPreview: largestLines,
            cautionItemCount: model.selectedCautionCount,
            allowPermanentModeToggle: true,
            permanentModeConfirmLabel: "永久删除 \(sizeText)",
            permanentModeCommandDisplay: permanentCommandDisplay,
            permanentModeWarningNote: permanentWarning
        )
    }

    // MARK: - Selective Execution (MUST only be called from ConfirmationSheetView confirm action)

    func executeConfirmedSelection(
        mode: CleanExecutionMode,
        freeSpaceBefore: Int64?,
        onComplete: @escaping @MainActor () -> Void
    ) {
        guard let model = selectionModel, let currentSnapshot = snapshot, model.selectedCount > 0 else {
            return
        }

        // Full selection shortcut: if ALL snapshot items are selected AND user explicitly opted into permanent delete,
        // delegate to native `mo clean` (Mole's built-in safety logic) unless running in a synthetic fixture directory.
        if mode == .permanentDelete && model.isEntireSnapshotSelected && activeFixtureHomeDirectory == nil {
            executeConfirmedClean(freeSpaceBefore: freeSpaceBefore, onComplete: onComplete)
            return
        }

        cancel()
        isExecuting = true
        errorMessage = nil
        executionResult = nil
        selectionResult = nil
        restoreResult = nil

        let itemsToClean = model.selectedItems
        let snapshotPaths = currentSnapshot.snapshotPathSet
        let homeDir = activeFixtureHomeDirectory ?? NSHomeDirectory()
        let wlURL = CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: homeDir)
        let wlPatterns = CleanPathValidator.loadWhitelistPatterns(from: wlURL)
        let varPrefix: String? = activeFixtureHomeDirectory == nil ? CleanPathValidator.detectDarwinUserCacheDir() : nil
        let validator = CleanPathValidator(
            homeDirectory: homeDir,
            userCacheVarFolderPrefix: varPrefix,
            whitelistPatterns: wlPatterns
        )
        let runningApps: RunningAppsProviding = activeFixtureHomeDirectory == nil
            ? LiveRunningAppsProvider()
            : StaticRunningAppsProvider([])
        let executor = self.selectionExecutor

        liveLog = "# 逐项清理（\(mode.displayName)）· 共 \(itemsToClean.count) 项\n"
        executionProgress = CleanExecutionProgress(
            completed: 0,
            total: itemsToClean.count,
            currentPath: itemsToClean.first?.displayPath ?? "",
            currentDisplayName: itemsToClean.first?.name ?? ""
        )

        activeTask = Task { [weak self] in
            let result = await executor.execute(
                items: itemsToClean,
                mode: mode,
                snapshotPaths: snapshotPaths,
                validator: validator,
                runningApps: runningApps
            ) { [weak self] progress in
                Task { @MainActor [weak self] in
                    self?.executionProgress = progress
                }
            }

            guard let store = self else { return }
            store.isExecuting = false
            store.executionProgress = nil
            store.selectionResult = result

            // Append summary to terminal log card
            store.liveLog += "✓ 完成：已处理 \(result.movedCount) 项（\(result.movedBytesText)），跳过 \(result.skipped.count) 项，失败 \(result.failed.count) 项\n"
            for skip in result.skipped.prefix(20) {
                store.liveLog += "◎ 跳过：\(skip.displayPath)（\(skip.reason)）\n"
            }
            for fail in result.failed.prefix(20) {
                store.liveLog += "✗ 失败：\(fail.displayPath)（\(fail.error)）\n"
            }

            // Immediately remove processed items from snapshot & selection state
            if !result.processedPaths.isEmpty {
                store.selectionModel?.removeProcessed(paths: result.processedPaths)
                store.snapshot = store.selectionModel?.snapshot
            }

            onComplete()

            // Trigger a fresh background `mo clean --dry-run` rescan on real macOS so the list reflects disk reality
            if store.activeFixtureHomeDirectory == nil && !result.wasCancelled {
                store.startBackgroundDryRunRescan()
            }
        }
    }

    func startBackgroundDryRunRescan() {
        backgroundRescanTask?.cancel()
        isBackgroundRescanning = true
        let scanStartedAt = Date()
        let args = useDebugFlag ? ["clean", "--dry-run", "--debug"] : ["clean", "--dry-run"]
        let runner = self.runner

        backgroundRescanTask = Task { [weak self] in
            do {
                let res = try await runner.run(arguments: args)
                guard !Task.isCancelled else { return }
                let parsed = CleanDryRunTextParser.parse(res.combinedOutput)
                let loadedSnapshot = await Task.detached(priority: .utility) {
                    CleanSnapshotLoader.loadSnapshotIfFresh(after: scanStartedAt, report: parsed)
                }.value
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    guard let store = self else { return }
                    store.report = parsed
                    store.applyLoadedSnapshot(loadedSnapshot)
                    store.lastScanDate = Date()
                    store.isBackgroundRescanning = false
                }
            } catch {
                await MainActor.run {
                    self?.isBackgroundRescanning = false
                }
            }
        }
    }

    // MARK: - Undo from Trash

    func restoreLastTrashedSelection(onComplete: @escaping @MainActor () -> Void) {
        guard let result = selectionResult, result.canUndo, !isRestoring else { return }
        isRestoring = true
        let records = result.trashRecords
        let homeDir = activeFixtureHomeDirectory ?? NSHomeDirectory()
        let wlURL = CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: homeDir)
        let wlPatterns = CleanPathValidator.loadWhitelistPatterns(from: wlURL)
        let varPrefix: String? = activeFixtureHomeDirectory == nil ? CleanPathValidator.detectDarwinUserCacheDir() : nil
        let validator = CleanPathValidator(
            homeDirectory: homeDir,
            userCacheVarFolderPrefix: varPrefix,
            whitelistPatterns: wlPatterns
        )

        Task { [weak self] in
            let restorer = CleanTrashRestorer()
            let res = await restorer.restore(records: records, validator: validator)
            await MainActor.run {
                guard let store = self else { return }
                store.restoreResult = res
                store.isRestoring = false
                store.liveLog += "↩ 撤销还原：成功放回 \(res.restoredPaths.count) 项，失败/跳过 \(res.failures.count) 项\n"
                onComplete()
                if store.activeFixtureHomeDirectory == nil {
                    store.startBackgroundDryRunRescan()
                }
            }
        }
    }

    // MARK: - DEBUG Preview & Isolated Fixture Helpers

    #if DEBUG
    func applyDebugExpandAndPartialSelection(expand: Bool, partialSelection: Bool) {
        guard let snapshot, var model = selectionModel else { return }
        if expand, let firstSection = snapshot.sections.first {
            expandedSectionIDs.insert(firstSection.id)
            if let firstGroup = firstSection.groups.first {
                expandedGroupIDs.insert(firstGroup.id)
            }
        }
        if partialSelection, let firstSection = snapshot.sections.first, let firstGroup = firstSection.groups.first {
            // Deselect the 2nd selectable item (if available) so group, section & global show tri-state partial!
            let selectable = firstGroup.selectableItems
            if selectable.count >= 2 {
                model.setItem(selectable[0].id, selected: true)
                model.setItem(selectable[1].id, selected: false)
                if selectable.count >= 3 {
                    model.setItem(selectable[2].id, selected: false)
                }
            } else if let only = selectable.first {
                model.setItem(only.id, selected: false)
            }
            self.selectionModel = model
        }
    }

    /// Loads a synthetic `clean-list.txt` inside a validated `~/Scratch/` fixture directory.
    /// Never runs real `mo clean` or touches real home files.
    func loadSyntheticFixtureSnapshot(directory: String) -> Bool {
        guard let validatedDir = DebugHookConfig.validatedExtraWatchDirectory(directory) else {
            return false
        }
        cancel()
        let listURL = CleanSnapshotLoader.defaultCleanListURL(homeDirectory: validatedDir)
        let wlURL = CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: validatedDir)
        guard let loaded = CleanSnapshotLoader.loadSnapshotIfFresh(
            after: Date.distantPast,
            fileURL: listURL,
            whitelistURL: wlURL,
            homeDirectory: validatedDir,
            userCacheVarFolderPrefix: nil,
            appNameResolver: StaticAppBundleNameResolver()
        ) else {
            return false
        }

        self.activeFixtureHomeDirectory = validatedDir
        self.report = CleanPreviewReport(
            sections: loaded.sections.map { sec in
                CleanSection(
                    title: sec.title,
                    items: sec.groups.map { grp in
                        CleanCategoryItem(
                            section: sec.title,
                            name: grp.title,
                            itemCount: grp.items.count,
                            sizeBytes: grp.totalMeasuredBytes,
                            sizeText: ByteSizeParser.formatDecimal(grp.totalMeasuredBytes)
                        )
                    }
                )
            },
            rawLog: "# DEBUG Fixture Snapshot: \(validatedDir)\n"
        )
        self.applyLoadedSnapshot(loaded)
        self.lastScanDate = Date()
        self.isScanning = false
        self.liveLog = "# DEBUG Fixture Snapshot loaded from \(validatedDir)\n"
        return true
    }
    #endif
}
