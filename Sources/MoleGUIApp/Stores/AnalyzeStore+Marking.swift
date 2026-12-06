import AppKit
import Foundation
import MoleCore

// MARK: - AnalyzeStore Marking, Review, Move-to-Trash & Undo Extension (Stage p12)

extension AnalyzeStore {
    var markedCount: Int {
        markSession.count
    }

    var markedItems: [MarkedDiskItem] {
        markSession.items
    }

    var markedTotalBytes: Int64 {
        markSession.totalBytes
    }

    var markedTotalDisplay: String {
        markSession.totalDisplay
    }

    /// Current root path for mark refusal checks: either explicit `currentPath` or `snapshot?.path`
    /// when analyzing a concrete directory (machine overview uses `nil`).
    var effectiveCurrentRootPath: String? {
        if let currentPath {
            return currentPath
        }
        if let snapshot, !snapshot.overview, !snapshot.path.isEmpty {
            return snapshot.path
        }
        return nil
    }

    func markState(for entry: AnalyzeEntry) -> AnalyzeMarkState {
        guard !entry.isAggregate, !entry.path.isEmpty else { return .unmarked }
        return markSession.markState(for: entry.path)
    }

    func refusalReason(for entry: AnalyzeEntry) -> String? {
        if case .coveredByAncestor(let ancestorPath) = markState(for: entry) {
            let ancestorName = URL(fileURLWithPath: ancestorPath).lastPathComponent
            return "上级目录「\(ancestorName)」已标记删除，已包含该项目"
        }
        return markSession.refusalReason(
            for: entry,
            currentRootPath: effectiveCurrentRootPath,
            validator: pathValidator
        )
    }

    @discardableResult
    func toggleMark(for entry: AnalyzeEntry) -> AnalyzeMarkToggleOutcome {
        guard !isRemoving else {
            return .refused(reason: "正在移至废纸篓，请等待当前操作完成")
        }
        return markSession.toggle(
            entry: entry,
            currentRootPath: effectiveCurrentRootPath,
            validator: pathValidator
        )
    }

    func unmark(path: String) {
        markSession.unmark(path: path)
        if markSession.isEmpty {
            showingReviewSheet = false
        }
    }

    func clearAllMarks() {
        markSession.clearAll()
        showingReviewSheet = false
    }

    func dismissRemovalResult() {
        removalResult = nil
        restoreResult = nil
        trashEmptiedSinceLastRemoval = false
    }

    func markTrashEmptied() {
        if let res = removalResult, !res.isPermanentDelete {
            trashEmptiedSinceLastRemoval = true
        }
    }

    func invalidateAllCacheAndRefreshIfNeeded() {
        cache.removeAll()
        activeIndexSession?.invalidateCache()
        if snapshot != nil && !isScanning && !isRemoving {
            if currentPath != nil && activeIndexDatabaseURL != nil {
                incrementalUpdateCurrentIndex()
            } else {
                scan(path: currentPath, forceRefresh: true)
            }
        }
    }

    // MARK: - Confirmation Sheet Request

    func buildMoveToTrashConfirmationRequest() -> DestructiveConfirmationRequest? {
        let items = markSession.items
        guard !items.isEmpty else { return nil }

        let totalText = markSession.totalDisplay
        let dirCount = items.filter(\.isDir).count
        let fileCount = items.count - dirCount

        var summaryLines: [String] = []
        if dirCount > 0 {
            let dirBytes = items.filter(\.isDir).reduce(Int64(0)) { $0 + $1.sizeBytes }
            summaryLines.append("文件夹 · \(dirCount) 项 · \(ByteSizeParser.formatDecimal(dirBytes))")
        }
        if fileCount > 0 {
            let fileBytes = items.filter { !$0.isDir }.reduce(Int64(0)) { $0 + $1.sizeBytes }
            summaryLines.append("文件 · \(fileCount) 项 · \(ByteSizeParser.formatDecimal(fileBytes))")
        }

        let largestLines = items.prefix(8).map { item in
            "\(item.displayPath(homeDirectory: pathValidator.homeDirectory)) · \(item.sizeDisplay)"
        }

        return DestructiveConfirmationRequest(
            title: "确认移至废纸篓？",
            subtitle: "将把磁盘分析中标记的 \(items.count) 项（约 \(totalText)）移入系统废纸篓",
            commandDisplay: "移至废纸篓（FileManager.trashItem · 共 \(items.count) 项，可从废纸篓恢复）",
            arguments: [],
            estimatedBytes: markSession.totalBytes,
            estimatedDisplay: totalText,
            categories: summaryLines,
            deletionBehavior: .trash,
            confirmButtonLabel: "移至废纸篓 \(totalText)",
            warningNote: "所选项目将移入系统废纸篓（可随时撤销放回），清空废纸篓后才会真正释放磁盘空间；不会触碰外接磁盘 /Volumes 或系统保护路径。",
            adminAuthorizedCount: 0,
            largestItemsPreview: largestLines,
            cautionItemCount: 0,
            allowPermanentModeToggle: false
        )
    }

    // MARK: - Execute Move to Trash / Permanent Delete (MUST only be called from confirmed sheet actions)

    func executeConfirmedMoveToTrash() {
        executeConfirmedRemoval(mode: .moveToTrash)
    }

    func executeConfirmedPermanentDelete() {
        executeConfirmedRemoval(mode: .permanentDelete)
    }

    private func executeConfirmedRemoval(mode: AnalyzeRemovalMode) {
        let itemsToRemove = markSession.items
        guard !itemsToRemove.isEmpty, !isRemoving else { return }

        showingReviewSheet = false
        showingPermanentDeleteSheet = false
        cancelRemovalTasks()
        activeRemovalMode = mode
        trashEmptiedSinceLastRemoval = false
        isRemoving = true
        isCancellingRemoval = false
        errorMessage = nil
        removalResult = nil
        restoreResult = nil
        completionTransition = nil

        let totalBytes = itemsToRemove.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        let validator = self.pathValidator
        let isPermanent = (mode == .permanentDelete)

        let itemDelayMS: Int = {
            #if DEBUG
            return max(0, debugItemDelayMilliseconds)
            #else
            return 0
            #endif
        }()

        let first = itemsToRemove.first
        removalProgress = CleanExecutionProgress(
            completed: 0,
            total: itemsToRemove.count,
            processedBytes: 0,
            totalBytes: totalBytes,
            currentPath: first?.displayPath(homeDirectory: validator.homeDirectory) ?? "",
            currentDisplayName: first?.name ?? "",
            currentItemBytes: first?.sizeBytes,
            currentSection: "磁盘分析",
            phaseLabel: isPermanent ? "正在永久删除（不可恢复）" : "正在移至废纸篓（可恢复）",
            elapsed: 0,
            currentItemStartedAt: Date(),
            isHeartbeat: false,
            isIndeterminate: false,
            recentCompletedPaths: []
        )

        let handle: AnalyzeRemovalHandle
        switch mode {
        case .moveToTrash:
            handle = trashExecutor.startMoveToTrash(
                items: itemsToRemove,
                validator: validator,
                itemDelayMilliseconds: itemDelayMS,
                heartbeatIntervalMilliseconds: 200
            )
        case .permanentDelete:
            handle = permanentDeleteExecutor.startPermanentDelete(
                items: itemsToRemove,
                validator: validator,
                itemDelayMilliseconds: itemDelayMS,
                heartbeatIntervalMilliseconds: 200
            )
        }
        activeRemovalHandle = handle

        // Single MainActor consumer task — never nests per-item Tasks.
        removalProgressTask = Task { [weak self] in
            var lastAppliedAt = Date.distantPast
            var pending: CleanExecutionProgress?
            var hasAppliedFirst = false

            for await progress in handle.progressStream {
                guard let store = self else { break }
                let now = Date()
                let isMilestone = !hasAppliedFirst || progress.isHeartbeat || progress.completed == progress.total
                if isMilestone || now.timeIntervalSince(lastAppliedAt) >= 0.04 {
                    store.removalProgress = progress
                    lastAppliedAt = now
                    hasAppliedFirst = true
                    pending = nil
                } else {
                    pending = progress
                }
            }
            if let store = self, let pending {
                store.removalProgress = pending
            }
        }

        removalTask = Task { [weak self] in
            let result = await handle.resultTask.value
            guard let store = self else { return }
            await store.removalProgressTask?.value
            store.removalProgressTask = nil
            store.activeRemovalHandle = nil

            let prevBytes = store.removalProgress?.processedBytes ?? 0
            let finalTotal = store.removalProgress?.total ?? itemsToRemove.count
            let finalTotalBytes = store.removalProgress?.totalBytes ?? totalBytes
            let finalElapsed = store.removalProgress?.elapsed ?? 0
            let finalRecent = store.removalProgress?.recentCompletedPaths ?? []

            let donePhaseLabel: String
            let doneTitle: String
            let doneSubtitle: String
            if isPermanent {
                donePhaseLabel = result.wasCancelled ? "已取消 · 已永久删除 \(result.movedCount) 项" : "永久删除完成"
                doneTitle = result.wasCancelled ? "已取消 · 已删除 \(result.movedCount) 项" : "已永久删除"
                doneSubtitle = "已释放 \(result.movedBytesText) · 永久删除，不可撤销"
            } else {
                donePhaseLabel = result.wasCancelled ? "已取消 · 已移入 \(result.movedCount) 项" : "已移至废纸篓"
                doneTitle = result.wasCancelled ? "已取消 · 已移入 \(result.movedCount) 项" : "已移入废纸篓"
                doneSubtitle = "已处理 \(result.movedCount) 项 · 可随时从废纸篓撤销还原"
            }

            store.removalProgress = CleanExecutionProgress(
                completed: result.wasCancelled ? result.movedCount : finalTotal,
                total: finalTotal,
                processedBytes: result.movedBytes,
                totalBytes: finalTotalBytes,
                currentPath: "",
                currentDisplayName: result.wasCancelled ? "已安全停止" : "已完成",
                currentSection: "磁盘分析",
                phaseLabel: donePhaseLabel,
                elapsed: finalElapsed,
                isHeartbeat: false,
                isIndeterminate: false,
                recentCompletedPaths: finalRecent
            )

            if !store.shouldSkipCompletionMotion {
                store.completionTransition = OperationCompletionSummary(
                    targetBytes: result.movedBytes,
                    startBytes: min(prevBytes, result.movedBytes),
                    itemCount: result.movedCount,
                    wasCancelled: result.wasCancelled,
                    hasFailures: !result.failed.isEmpty,
                    style: isPermanent ? .permanent : .trash,
                    title: doneTitle,
                    subtitle: doneSubtitle
                )
                try? await Task.sleep(for: .milliseconds(750))
            }

            store.completionTransition = nil
            store.removalProgress = nil
            store.isRemoving = false
            store.isCancellingRemoval = false
            store.removalResult = result

            // Remove successfully processed items from session marks & patch persistent SQLite indexes
            if !result.processedPaths.isEmpty {
                let processed = Array(result.processedPaths)
                store.markSession.removeProcessed(paths: result.processedPaths)
                store.invalidateCache(for: processed)
                await store.patchIndexesAfterRemoval(paths: processed)
                store.onEnvironmentMutated?()
                store.onIndexStorageChanged?()
            }
        }
    }

    func requestCancelRemoval() {
        guard isRemoving else {
            cancelRemovalTasks()
            return
        }
        guard !isCancellingRemoval else { return }
        isCancellingRemoval = true
        activeRemovalHandle?.cancel()
    }

    // MARK: - Reveal in Trash & Undo Restore

    func revealLastTrashedInTrash() {
        guard let result = removalResult, result.canRevealInTrash else { return }
        NSWorkspace.shared.activateFileViewerSelecting(result.trashURLs)
    }

    @discardableResult
    func undoLastRemoval() async -> TrashRestoreResult? {
        guard let result = removalResult, result.canUndo, !isRestoring else { return nil }
        isRestoring = true
        let records = result.trashRecords
        let restorer = self.trashRestorer
        let validator = self.pathValidator

        let restored = await restorer.restore(records: records, validator: validator)
        self.restoreResult = restored
        self.isRestoring = false

        if !restored.restoredPaths.isEmpty {
            invalidateCache(for: restored.restoredPaths)
            await patchIndexesAfterRestore(paths: restored.restoredPaths)
            onEnvironmentMutated?()
            onIndexStorageChanged?()
        }
        return restored
    }

    func patchIndexesAfterRemoval(paths affectedPaths: [String]) async {
        let manager = self.indexManager
        let scanner = self.indexedScanner
        let activeDBURL = self.activeIndexDatabaseURL
        let currentDisplayPath = self.currentPath
        let wasCached = self.isViewingCachedIndex

        if activeDBURL != nil {
            activeIndexSession?.close()
            activeIndexSession = nil
        }

        let updatedActiveDB = await Task.detached(priority: .userInitiated) { () -> URL? in
            let covering = manager.indexesCovering(paths: affectedPaths)
            for entry in covering {
                let policy: DiskIndexCompactionPolicy = entry.isWholeVolume ? .wholeVolume : .standard
                _ = try? scanner.applyRemovedPaths(
                    affectedPaths,
                    databaseURL: entry.databaseURL,
                    compactionPolicy: policy
                )
            }
            return activeDBURL
        }.value

        if let currentDisplayPath, let updatedActiveDB,
           openAndProjectIndex(databaseURL: updatedActiveDB, displayPath: currentDisplayPath, markAsCached: wasCached) {
            selectedEntry = nil
            return
        }
        scan(path: currentDisplayPath, forceRefresh: true)
    }

    func patchIndexesAfterRestore(paths restoredPaths: [String]) async {
        let manager = self.indexManager
        let scanner = self.indexedScanner
        let activeDBURL = self.activeIndexDatabaseURL
        let currentDisplayPath = self.currentPath
        let wasCached = self.isViewingCachedIndex

        if activeDBURL != nil {
            activeIndexSession?.close()
            activeIndexSession = nil
        }

        let updatedActiveDB = await Task.detached(priority: .userInitiated) { () -> URL? in
            let covering = manager.indexesCovering(paths: restoredPaths)
            for entry in covering {
                let policy: DiskIndexCompactionPolicy = entry.isWholeVolume ? .wholeVolume : .standard
                _ = try? scanner.applyRestoredPaths(
                    restoredPaths,
                    databaseURL: entry.databaseURL,
                    compactionPolicy: policy
                )
            }
            return activeDBURL
        }.value

        if let currentDisplayPath, let updatedActiveDB,
           openAndProjectIndex(databaseURL: updatedActiveDB, displayPath: currentDisplayPath, markAsCached: wasCached) {
            selectedEntry = nil
            return
        }
        scan(path: currentDisplayPath, forceRefresh: true)
    }

    func invalidateCache(for affectedPaths: [String]) {
        let keysToDrop = AnalyzeMarkSession.affectedCacheKeys(
            for: affectedPaths,
            existingCacheKeys: Set(cache.keys)
        )
        for key in keysToDrop {
            cache.removeValue(forKey: key)
        }
        activeIndexSession?.invalidateCache()
    }
}
