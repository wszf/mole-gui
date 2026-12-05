import Foundation

/// Protocol abstracting Finder/NSWorkspace Trash removal so unit tests can inject a mock
/// and never touch real files on the developer's Mac.
public protocol TrashRemoving: Sendable {
    func moveToTrash(items: [RelatedFile], allowlist: UninstallPathAllowlist) async -> TrashRemovalResult
}

/// Production Trash remover.
/// Enforces every safety invariant (allowlist, protection, non-admin writability, `/Volumes` refusal)
/// right before calling `FileManager.default.trashItem(at:resultingItemURL:)`.
/// Never uses `removeItem`, `rm`, or `sudo`.
public struct LiveTrashRemover: TrashRemoving {
    public init() {}

    public func moveToTrash(items: [RelatedFile], allowlist: UninstallPathAllowlist) async -> TrashRemovalResult {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue(
                label: "com.wszf.MoleGUI.UninstallTrashWorker.\(UUID().uuidString)",
                qos: .userInitiated
            )
            queue.async {
                let result = Self.moveToTrashSynchronously(items: items, allowlist: allowlist)
                continuation.resume(returning: result)
            }
        }
    }

    /// Runs FileManager Trash removal on the caller's background queue (never MainActor).
    public static func moveToTrashSynchronously(
        items: [RelatedFile],
        allowlist: UninstallPathAllowlist,
        shouldCancel: (@Sendable () -> Bool)? = nil,
        onItemStarted: (@Sendable (Int, RelatedFile) -> Void)? = nil,
        onItemFinished: (@Sendable (Int, RelatedFile) -> Void)? = nil
    ) -> TrashRemovalResult {
        let fm = FileManager()
        var trashed: [String] = []
        var trashedRecords: [TrashedItemRecord] = []
        var skipped: [TrashSkippedItem] = []
        var itemResults: [TrashItemResult] = []
        var freedBytes: Int64 = 0

        for (index, item) in items.enumerated() {
            if shouldCancel?() == true {
                break
            }
            onItemStarted?(index, item)

            if let refusal = Self.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: refusal))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .skipped(refusal), sizeBytes: item.sizeBytes))
                onItemFinished?(index, item)
                continue
            }

            guard fm.fileExists(atPath: item.path) else {
                let reason = "文件已不存在，无需移除"
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .skipped(reason), sizeBytes: item.sizeBytes))
                onItemFinished?(index, item)
                continue
            }

            do {
                var resultingURL: NSURL?
                try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: &resultingURL)
                trashed.append(item.path)
                trashedRecords.append(
                    TrashedItemRecord(
                        originalPath: item.path,
                        trashPath: resultingURL?.path,
                        name: item.name,
                        sizeBytes: item.sizeBytes,
                        category: item.category,
                        needsAdmin: item.needsAdmin
                    )
                )
                freedBytes += item.sizeBytes
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .trashed, sizeBytes: item.sizeBytes))
            } catch {
                let reason = "移至废纸篓失败：\(error.localizedDescription)"
                skipped.append(TrashSkippedItem(path: item.path, reason: reason))
                itemResults.append(TrashItemResult(path: item.path, name: item.name, needsAdmin: item.needsAdmin, outcome: .failed(reason), sizeBytes: item.sizeBytes))
            }
            onItemFinished?(index, item)
        }

        return TrashRemovalResult(
            trashedPaths: trashed,
            trashedRecords: trashedRecords,
            skipped: skipped,
            itemResults: itemResults,
            freedBytes: freedBytes,
            wasAdminCancelled: false,
            trashedAt: Date()
        )
    }

    /// Pure preflight validation shared by production and mock tests.
    public static func preflightRefusalReason(for item: RelatedFile, allowlist: UninstallPathAllowlist) -> String? {
        if item.isProtected {
            return item.protectionReason ?? "受保护项目，禁止移除"
        }
        if item.needsAdmin {
            return "需要管理员权限，当前阶段未自动提权，已跳过"
        }
        if PathSafety.isExternalVolume(item.path) {
            return "外接磁盘 /Volumes 严格只读，禁止移除"
        }
        if let reason = allowlist.validationFailureReason(for: item.path) {
            return reason
        }
        return nil
    }
}

// MARK: - Trash Undo / Restorer (Strictly uses recorded trash URLs; never scans ~/.Trash)

public protocol TrashRestoring: Sendable {
    func restore(records: [TrashedItemRecord], allowlist: UninstallPathAllowlist) async -> TrashRestoreResult
}

public struct LiveTrashRestorer: TrashRestoring {
    public init() {}

    public func restore(records: [TrashedItemRecord], allowlist: UninstallPathAllowlist) async -> TrashRestoreResult {
        let fm = FileManager.default
        var restoredPaths: [String] = []
        var itemResults: [TrashRestoreItemResult] = []

        for record in records {
            guard let trashPath = record.trashPath, !trashPath.isEmpty else {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: nil,
                        name: record.name,
                        outcome: .skipped("未记录废纸篓目标路径，无法自动撤销")
                    )
                )
                continue
            }

            // Re-validate destination originalPath against safety allowlist before moving anything back.
            if let denial = allowlist.validationFailureReason(for: record.originalPath) {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .skipped("目标路径未通过安全校验：\(denial)")
                    )
                )
                continue
            }

            guard fm.fileExists(atPath: trashPath) else {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .failed("废纸篓中已找不到该项目（可能已被清空或手动移出）")
                    )
                )
                continue
            }

            if fm.fileExists(atPath: record.originalPath) {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .failed("原路径已存在同名文件，未覆盖")
                    )
                )
                continue
            }

            let parentDir = (record.originalPath as NSString).deletingLastPathComponent
            do {
                if !fm.fileExists(atPath: parentDir) {
                    try fm.createDirectory(atPath: parentDir, withIntermediateDirectories: true)
                }
                try fm.moveItem(atPath: trashPath, toPath: record.originalPath)
                restoredPaths.append(record.originalPath)
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .restored
                    )
                )
            } catch {
                itemResults.append(
                    TrashRestoreItemResult(
                        originalPath: record.originalPath,
                        trashPath: trashPath,
                        name: record.name,
                        outcome: .failed("撤销还原失败：\(error.localizedDescription)")
                    )
                )
            }
        }

        return TrashRestoreResult(restoredPaths: restoredPaths, itemResults: itemResults)
    }
}

// MARK: - Post-Action & Missing-Bundle Pure Helpers (Unit-Testable in MoleCoreTests)

public enum UninstallPostActionHelper: Sendable {
    /// Verifies that an app or bundle still exists on disk (and is a directory for `.app` bundles).
    public static func isAppBundlePresent(_ app: InstalledApp) -> Bool {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: app.path, isDirectory: &isDir) else {
            return false
        }
        if app.kind == .application {
            return isDir.boolValue
        }
        return true
    }

    /// Filters out inventory items whose paths no longer exist on disk.
    public static func pruneMissingApps(_ apps: [InstalledApp]) -> [InstalledApp] {
        apps.filter { isAppBundlePresent($0) }
    }

    /// Selects the next item after `removedID` in the current filtered/sorted list,
    /// falling back to the previous item, or `nil` when the list becomes empty.
    public static func nextAppAfterRemoving(removedID: String, from orderedItems: [InstalledApp]) -> InstalledApp? {
        guard let idx = orderedItems.firstIndex(where: { $0.id == removedID }) else {
            return orderedItems.first { $0.id != removedID }
        }
        if idx + 1 < orderedItems.count {
            return orderedItems[idx + 1]
        }
        if idx > 0 {
            return orderedItems[idx - 1]
        }
        return nil
    }

    /// Evaluates a per-app refresh / inspect request safely:
    /// - If `app.path` is missing on disk, NEVER produces a live empty 0 B report;
    ///   instead preserves an existing post-trash result for that app or transitions to `.missingBundle`.
    /// - If `app.path` exists, performs a fresh disk scan with no stale cache.
    public static func evaluateRescan(
        for app: InstalledApp,
        previousPostTrash: UninstallPostTrashState?,
        scanner: RelatedFileScanning
    ) async -> UninstallRescanDecision {
        guard isAppBundlePresent(app) else {
            if let existing = previousPostTrash, existing.app.id == app.id {
                return .alreadyRemovedWithTrashResult(
                    UninstallPostTrashState(
                        id: existing.id,
                        app: existing.app,
                        result: existing.result,
                        bundleWasRemoved: true,
                        restoreResult: existing.restoreResult
                    )
                )
            }
            return .missingBundle(MissingAppNotice(app: app))
        }
        let freshReport = await scanner.scanRelatedFiles(for: app, includePrimaryBundle: true)
        return .activeReport(freshReport)
    }
}
