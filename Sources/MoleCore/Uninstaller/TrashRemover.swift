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
        let fm = FileManager.default
        var trashed: [String] = []
        var skipped: [TrashSkippedItem] = []
        var freedBytes: Int64 = 0

        for item in items {
            if let refusal = Self.preflightRefusalReason(for: item, allowlist: allowlist) {
                skipped.append(TrashSkippedItem(path: item.path, reason: refusal))
                continue
            }

            guard fm.fileExists(atPath: item.path) else {
                skipped.append(TrashSkippedItem(path: item.path, reason: "文件已不存在，无需移除"))
                continue
            }

            do {
                try fm.trashItem(at: URL(fileURLWithPath: item.path), resultingItemURL: nil)
                trashed.append(item.path)
                freedBytes += item.sizeBytes
            } catch {
                skipped.append(TrashSkippedItem(path: item.path, reason: "移至废纸篓失败：\(error.localizedDescription)"))
            }
        }

        return TrashRemovalResult(
            trashedPaths: trashed,
            skipped: skipped,
            freedBytes: freedBytes,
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
