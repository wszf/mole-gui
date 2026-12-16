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

    /// Tiered safe-before-verify & fail-closed execution gate:
    /// - Never executable while showing stale cache, scanning, executing, or with 0 executable selected items.
    /// - After fast scan finishes (before Mole verification): executable as soon as >=1 SAFE item is selected.
    /// - After Mole verification: executable for `Fast ∩ Mole` selected items (Mole wins on any disagreement).
    var canExecuteSelection: Bool {
        CleanMoleVerificationGate.canExecuteSelection(
            isShowingStaleCache: isShowingStaleCache,
            isScanning: isScanning,
            isExecuting: isExecuting,
            verificationState: verificationState,
            selectionModel: selectionModel
        )
    }

    /// Full-selection permanent `mo clean` shortcut is permitted ONLY when verified AND the selection
    /// equals Mole's authoritative verified `clean-list.txt` primary paths **exactly**.
    var canUseFullMoleCleanShortcut: Bool {
        guard let model = selectionModel else { return false }
        return CleanMoleVerificationGate.canUseFullMoleCleanShortcut(
            selectionModel: model,
            verificationState: verificationState,
            isShowingStaleCache: isShowingStaleCache,
            isFixtureMode: activeFixtureHomeDirectory != nil
        )
    }

    var effectiveUnverifiedCount: Int {
        snapshot?.totalUnverifiedCount ?? 0
    }

    var effectivePendingVerificationCount: Int {
        snapshot?.totalPendingVerificationCount ?? 0
    }

    var effectivePendingVerificationBytes: Int64 {
        snapshot?.totalPendingVerificationBytes ?? 0
    }

    var effectiveReadyBeforeVerificationCount: Int {
        snapshot?.totalReadyBeforeVerificationCount ?? 0
    }

    var effectiveReadyBeforeVerificationBytes: Int64 {
        snapshot?.totalReadyBeforeVerificationBytes ?? 0
    }

    var effectiveExecutableCount: Int {
        snapshot?.totalExecutableCount ?? 0
    }

    var effectiveExecutableBytes: Int64 {
        snapshot?.totalExecutableMeasuredBytes ?? 0
    }

    var effectiveExecutableSelectedCount: Int {
        selectionModel?.executableSelectedCount ?? 0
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
        guard canExecuteSelection else {
            return nil
        }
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

        let useFullMoleShortcutForPermanent = canUseFullMoleCleanShortcut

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
        guard canExecuteSelection,
              let model = selectionModel,
              let currentSnapshot = snapshot,
              model.selectedCount > 0
        else {
            return
        }

        // Full selection shortcut: ONLY when ALL snapshot items are selected, user explicitly opted into
        // permanent delete, AND the selected set equals Mole's authoritative verified clean-list.txt EXACTLY.
        if mode == .permanentDelete && canUseFullMoleCleanShortcut {
            executeConfirmedClean(freeSpaceBefore: freeSpaceBefore, onComplete: onComplete)
            return
        }

        // Authoritative execution path set:
        // - Pre-verification: strictly SAFE `.readyBeforeVerification` paths (never FUZZY/pending/stale).
        // - Post-verification: strictly the Mole-verified intersection (`Fast ∩ Mole`).
        let authoritativeSnapshotPaths: Set<String>
        if activeFixtureHomeDirectory != nil {
            authoritativeSnapshotPaths = currentSnapshot.snapshotPathSet
        } else {
            authoritativeSnapshotPaths = CleanMoleVerificationGate.executableSnapshotPathSet(
                fastSnapshot: currentSnapshot,
                verificationState: verificationState,
                isShowingStaleCache: isShowingStaleCache,
                isScanning: isScanning
            )
        }
        guard !authoritativeSnapshotPaths.isEmpty else {
            return
        }

        let itemsToClean = model.selectedItems.filter { item in
            if activeFixtureHomeDirectory != nil {
                return item.isSelectable
            }
            return item.isExecutable && authoritativeSnapshotPaths.contains(item.path)
        }
        guard !itemsToClean.isEmpty else {
            return
        }

        cancel()
        isExecuting = true
        isExecutingFullMoleClean = false
        isCancellingExecution = false
        executionMode = mode
        errorMessage = nil
        executionResult = nil
        selectionResult = nil
        restoreResult = nil
        completionTransition = nil

        let totalEstimatedBytes = itemsToClean.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes ?? 0) }
        let snapshotPaths = authoritativeSnapshotPaths
        let homeDir = activeFixtureHomeDirectory ?? NSHomeDirectory()
        let wlURL = CleanSnapshotLoader.defaultWhitelistURL(homeDirectory: homeDir)
        let wlPatterns = CleanPathValidator.loadWhitelistPatterns(from: wlURL)
        let varPrefix: String? = activeFixtureHomeDirectory == nil ? CleanPathValidator.detectDarwinUserCacheDir() : nil
        let validator = CleanPathValidator(
            homeDirectory: homeDir,
            userCacheVarFolderPrefix: varPrefix,
            whitelistPatterns: wlPatterns
        )
        // Re-check live running apps right before EACH delete inside `LiveCleanSelectionExecutor`.
        let runningApps: RunningAppsProviding = activeFixtureHomeDirectory == nil
            ? LiveRunningAppsProvider()
            : StaticRunningAppsProvider([])
        let executor = self.selectionExecutor

        let itemDelayMS: Int = {
            #if DEBUG
            return activeFixtureHomeDirectory != nil ? max(0, debugItemDelayMilliseconds) : 0
            #else
            return 0
            #endif
        }()

        liveLog = "# 逐项清理（\(mode.displayName)）· 共 \(itemsToClean.count) 项（预计 \(ByteSizeParser.formatDecimal(totalEstimatedBytes))）\n"
        let phaseLabel = mode == .moveToTrash ? "正在移至废纸篓（可恢复）" : "正在永久删除（不可撤销）"
        executionProgress = CleanExecutionProgress(
            completed: 0,
            total: itemsToClean.count,
            processedBytes: 0,
            totalBytes: totalEstimatedBytes,
            currentPath: itemsToClean.first?.displayPath ?? "",
            currentDisplayName: itemsToClean.first?.name ?? "",
            currentItemBytes: itemsToClean.first?.sizeBytes,
            currentSection: itemsToClean.first.map { MoleMessageLocalizer.localizeSectionTitle($0.section) },
            phaseLabel: phaseLabel,
            elapsed: 0,
            currentItemStartedAt: Date(),
            isHeartbeat: false,
            isIndeterminate: false,
            recentCompletedPaths: []
        )

        let handle = executor.startExecution(
            items: itemsToClean,
            mode: mode,
            snapshotPaths: snapshotPaths,
            validator: validator,
            runningApps: runningApps,
            itemDelayMilliseconds: itemDelayMS,
            heartbeatIntervalMilliseconds: 200
        )
        activeExecutionHandle = handle

        // Single MainActor consumer task — never nests unbounded Tasks per item.
        progressConsumerTask = Task { [weak self] in
            var lastAppliedAt = Date.distantPast
            var pending: CleanExecutionProgress?
            var hasAppliedFirst = false

            for await progress in handle.progressStream {
                guard let store = self else { break }
                let now = Date()
                let isMilestone = !hasAppliedFirst || progress.isHeartbeat || progress.completed == progress.total
                if isMilestone || now.timeIntervalSince(lastAppliedAt) >= 0.04 {
                    store.executionProgress = progress
                    lastAppliedAt = now
                    hasAppliedFirst = true
                    pending = nil
                } else {
                    pending = progress
                }
            }
            if let store = self, let pending {
                store.executionProgress = pending
            }
        }

        activeTask = Task { [weak self] in
            let result = await handle.resultTask.value
            guard let store = self else { return }
            await store.progressConsumerTask?.value
            store.progressConsumerTask = nil
            store.activeExecutionHandle = nil

            let prevBytes = store.executionProgress?.processedBytes ?? 0
            let finalTotal = store.executionProgress?.total ?? itemsToClean.count
            let finalTotalBytes = store.executionProgress?.totalBytes ?? totalEstimatedBytes
            let finalElapsed = store.executionProgress?.elapsed ?? 0
            let finalRecent = store.executionProgress?.recentCompletedPaths ?? []

            store.executionProgress = CleanExecutionProgress(
                completed: result.wasCancelled ? result.movedCount : finalTotal,
                total: finalTotal,
                processedBytes: result.movedBytes,
                totalBytes: finalTotalBytes,
                currentPath: "",
                currentDisplayName: result.wasCancelled ? "已安全停止" : "已完成",
                phaseLabel: result.wasCancelled ? "已取消 · 已处理 \(result.movedCount) 项" : "处理完成",
                elapsed: finalElapsed,
                isHeartbeat: false,
                isIndeterminate: false,
                recentCompletedPaths: finalRecent
            )

            // Play short animated completion motion (ring -> 100%, checkmark, count-up) unless Reduce Motion is enabled.
            if !store.shouldSkipCompletionMotion {
                let style: OperationDeletionStyle = result.mode == .moveToTrash ? .trash : .permanent
                let headline: String = {
                    if result.wasCancelled {
                        return "已取消 · 已处理 \(result.movedCount) 项"
                    }
                    return result.mode == .moveToTrash ? "已移入废纸篓" : "清理完成"
                }()
                let sub: String = {
                    if result.mode == .moveToTrash {
                        return "已处理 \(result.movedCount) 项 · 可随时从废纸篓撤销还原"
                    }
                    return "永久删除 · 已释放 \(result.movedBytesText)"
                }()
                store.completionTransition = OperationCompletionSummary(
                    targetBytes: result.movedBytes,
                    startBytes: min(prevBytes, result.movedBytes),
                    itemCount: result.movedCount,
                    wasCancelled: result.wasCancelled,
                    hasFailures: !result.failed.isEmpty,
                    style: style,
                    title: headline,
                    subtitle: sub
                )
                try? await Task.sleep(for: .milliseconds(750))
            }

            store.completionTransition = nil
            store.isExecuting = false
            store.isCancellingExecution = false
            store.executionProgress = nil
            store.selectionResult = result

            // Append summary to terminal log card
            let statusWord = result.wasCancelled ? "已取消" : "完成"
            store.liveLog += "✓ \(statusWord)：已处理 \(result.movedCount) 项（\(result.movedBytesText)），跳过 \(result.skipped.count) 项，失败 \(result.failed.count) 项\n"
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
        backgroundRescanTask = nil
        startFastBackgroundRescan()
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
        self.isShowingStaleCache = false
        self.staleCacheScannedAt = nil
        self.verificationState = .verified(
            CleanMoleVerificationSummary(
                verifiedAt: Date(),
                duration: 0,
                verifiedItemCount: loaded.totalSelectableCount,
                lockedItemCount: 0,
                moleOnlyItemCount: 0,
                molePrimaryPathSet: loaded.primaryPathSet,
                moleSnapshotPathSet: loaded.snapshotPathSet,
                moleSkippedSlowRoots: false,
                disagreedPaths: []
            )
        )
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

    /// DEBUG-only mocked `mo clean` streaming log hook (never launches `mo clean` or deletes any file).
    func loadDebugMockMoleCleanMidProgress() {
        cancel()
        report = nil
        snapshot = nil
        selectionModel = nil
        isExecuting = true
        isExecutingFullMoleClean = true
        isCancellingExecution = false
        executionMode = .permanentDelete
        errorMessage = nil
        executionResult = nil
        selectionResult = nil
        completionTransition = nil

        let mockStream = """
        $ mo clean
        ⚙ Apple Silicon | Free space: 184.20GB
        ➤ User essentials
          ✓ User app cache · 76 items, 1.42GB
          ✓ User app logs · 123 items, 618.4MB
        ➤ Browsers
          ✓ Safari & WebKit caches · 42 items, 486.2MB
        ➤ Developer tools
          ✓ Xcode DerivedData · 18 items, 6.85GB
          ✓ SwiftPM & Homebrew downloads · 34 items, 1.14GB
        """
        liveLog = mockStream
        executionProgress = CleanDryRunTextParser.parseLiveExecutionProgress(
            mockStream,
            estimatedTotalBytes: 14_800_000_000,
            estimatedTotalCategories: 8,
            elapsed: 19.0
        )
    }

    /// DEBUG-only helper to re-enter the stale-cache visual state from the persisted cache file
    /// (simulating warm app relaunch while background refresh is running).
    func applyDebugStaleCacheFromDisk(simulatingBackgroundRefresh: Bool = true) -> Bool {
        cancel()
        snapshot = nil
        selectionModel = nil
        report = nil
        isShowingStaleCache = false
        staleCacheScannedAt = nil
        verificationState = .idle
        let loaded = loadCachedSnapshotIfAvailable()
        if loaded && simulatingBackgroundRefresh {
            isScanning = true
            completedSectionCount = 1
        }
        return loaded
    }

    /// Expands the first section & group containing Mole-unverified locked items (for DEBUG audit screenshots).
    func expandFirstSectionWithUnverifiedItems() {
        guard let snapshot else { return }
        if let sec = snapshot.sections.first(where: { $0.unverifiedCount > 0 }) {
            expandedSectionIDs = [sec.id]
            if let grp = sec.groups.first(where: { $0.unverifiedCount > 0 }) {
                expandedGroupIDs = [grp.id]
            }
        }
    }

    /// Expands a group/section so BOTH 「可立即清理」 and 「等待 Mole 核验」 item badges are visible
    /// near the top of the viewport for p24 audit screenshots.
    func expandMixedReadyAndPendingGroup() {
        guard let snapshot else { return }
        // 1. Prefer a single group where BOTH ready and pending items appear within its top 6 items (sorted by size desc).
        for sec in snapshot.sections {
            for grp in sec.groups where grp.readyBeforeVerificationCount > 0 && grp.pendingVerificationCount > 0 {
                let topSix = grp.items.sorted { ($0.sizeBytes ?? -1) > ($1.sizeBytes ?? -1) }.prefix(6)
                let hasReady = topSix.contains { $0.verificationStatus == .readyBeforeVerification }
                let hasPending = topSix.contains { $0.verificationStatus == .pendingVerification }
                if hasReady && hasPending {
                    expandedSectionIDs = [sec.id]
                    expandedGroupIDs = [grp.id]
                    return
                }
            }
        }
        // 2. Otherwise pick a section with both a compact ready group (<= 3 items) and a waiting group
        //    so expanding both displays both item badge kinds together in the viewport.
        for sec in snapshot.sections where sec.readyBeforeVerificationCount > 0 && sec.pendingVerificationCount > 0 {
            let sortedGroups = sec.groups.sorted { $0.totalMeasuredBytes > $1.totalMeasuredBytes }
            if let firstGrp = sortedGroups.first,
               sortedGroups.count >= 2,
               let otherGrp = sortedGroups.dropFirst().first(where: { grp in
                   (firstGrp.readyBeforeVerificationCount > 0 && grp.pendingVerificationCount > 0)
                       || (firstGrp.pendingVerificationCount > 0 && grp.readyBeforeVerificationCount > 0)
               }),
               firstGrp.items.count <= 4
            {
                expandedSectionIDs = [sec.id]
                expandedGroupIDs = [firstGrp.id, otherGrp.id]
                return
            }
        }
        // 3. Fallback: pick a mixed group and sort by name so both ready and pending items appear cleanly.
        for sec in snapshot.sections {
            if let mixedGroup = sec.groups.first(where: { $0.readyBeforeVerificationCount > 0 && $0.pendingVerificationCount > 0 }) {
                expandedSectionIDs = [sec.id]
                expandedGroupIDs = [mixedGroup.id]
                return
            }
        }
    }
    #endif
}
