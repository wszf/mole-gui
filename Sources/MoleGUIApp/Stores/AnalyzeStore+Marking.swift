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

    // MARK: - Execute Move to Trash (MUST only be called from ConfirmationSheetView confirm action)

    func executeConfirmedMoveToTrash() {
        let itemsToTrash = markSession.items
        guard !itemsToTrash.isEmpty, !isRemoving else { return }

        showingReviewSheet = false
        cancelRemovalTasks()
        isRemoving = true
        isCancellingRemoval = false
        errorMessage = nil
        removalResult = nil
        restoreResult = nil
        completionTransition = nil

        let totalBytes = itemsToTrash.reduce(Int64(0)) { $0 + max(0, $1.sizeBytes) }
        let validator = self.pathValidator
        let executor = self.trashExecutor

        let itemDelayMS: Int = {
            #if DEBUG
            return max(0, debugItemDelayMilliseconds)
            #else
            return 0
            #endif
        }()

        let first = itemsToTrash.first
        removalProgress = CleanExecutionProgress(
            completed: 0,
            total: itemsToTrash.count,
            processedBytes: 0,
            totalBytes: totalBytes,
            currentPath: first?.displayPath(homeDirectory: validator.homeDirectory) ?? "",
            currentDisplayName: first?.name ?? "",
            currentItemBytes: first?.sizeBytes,
            currentSection: "磁盘分析",
            phaseLabel: "正在移至废纸篓（可恢复）",
            elapsed: 0,
            currentItemStartedAt: Date(),
            isHeartbeat: false,
            isIndeterminate: false,
            recentCompletedPaths: []
        )

        let handle = executor.startMoveToTrash(
            items: itemsToTrash,
            validator: validator,
            itemDelayMilliseconds: itemDelayMS,
            heartbeatIntervalMilliseconds: 200
        )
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
            let finalTotal = store.removalProgress?.total ?? itemsToTrash.count
            let finalTotalBytes = store.removalProgress?.totalBytes ?? totalBytes
            let finalElapsed = store.removalProgress?.elapsed ?? 0
            let finalRecent = store.removalProgress?.recentCompletedPaths ?? []

            store.removalProgress = CleanExecutionProgress(
                completed: result.wasCancelled ? result.movedCount : finalTotal,
                total: finalTotal,
                processedBytes: result.movedBytes,
                totalBytes: finalTotalBytes,
                currentPath: "",
                currentDisplayName: result.wasCancelled ? "已安全停止" : "已完成",
                currentSection: "磁盘分析",
                phaseLabel: result.wasCancelled ? "已取消 · 已移入 \(result.movedCount) 项" : "已移至废纸篓",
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
                    style: .trash,
                    title: result.wasCancelled ? "已取消 · 已移入 \(result.movedCount) 项" : "已移入废纸篓",
                    subtitle: "已处理 \(result.movedCount) 项 · 可随时从废纸篓撤销还原"
                )
                try? await Task.sleep(for: .milliseconds(750))
            }

            store.completionTransition = nil
            store.removalProgress = nil
            store.isRemoving = false
            store.isCancellingRemoval = false
            store.removalResult = result

            // Remove successfully processed items from session marks
            if !result.processedPaths.isEmpty {
                store.markSession.removeProcessed(paths: result.processedPaths)
                store.invalidateCache(for: Array(result.processedPaths))
                store.scan(path: store.currentPath, forceRefresh: true)
                store.onEnvironmentMutated?()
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
            scan(path: currentPath, forceRefresh: true)
            onEnvironmentMutated?()
        }
        return restored
    }

    func invalidateCache(for affectedPaths: [String]) {
        let keysToDrop = AnalyzeMarkSession.affectedCacheKeys(
            for: affectedPaths,
            existingCacheKeys: Set(cache.keys)
        )
        for key in keysToDrop {
            cache.removeValue(forKey: key)
        }
    }
}
