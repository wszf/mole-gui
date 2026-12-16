import Foundation

/// Reads and snapshots `~/.config/mole/clean-list.txt` immediately after a `mo clean --dry-run` exits.
/// Verifies the file's modification timestamp is newer than the scan start time so stale global files
/// from another process or earlier scan are never mistakenly presented.
public enum CleanSnapshotLoader {
    public static func defaultCleanListURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent(".config/mole/clean-list.txt")
    }

    public static func defaultWhitelistURL(homeDirectory: String = NSHomeDirectory()) -> URL {
        URL(fileURLWithPath: homeDirectory)
            .appendingPathComponent(".config/mole/whitelist")
    }

    /// Loads and parses `clean-list.txt` if it exists and its mtime is >= `scanStartedAt - mtimeToleranceSeconds`.
    /// Returns `nil` when the file is missing, unreadable, or stale (signalling the caller to fall back).
    public static func loadSnapshotIfFresh(
        after scanStartedAt: Date,
        mtimeToleranceSeconds: TimeInterval = 2.0,
        fileURL: URL? = nil,
        whitelistURL: URL? = nil,
        homeDirectory: String = NSHomeDirectory(),
        rootPrefix: String = "",
        userCacheVarFolderPrefix: String? = CleanPathValidator.detectDarwinUserCacheDir(),
        report: CleanPreviewReport? = nil,
        appNameResolver: AppBundleNameResolving? = nil
    ) -> CleanSnapshot? {
        let targetURL = fileURL ?? defaultCleanListURL(homeDirectory: homeDirectory)
        let wlURL = whitelistURL ?? defaultWhitelistURL(homeDirectory: homeDirectory)

        let fm = FileManager.default
        guard fm.fileExists(atPath: targetURL.path),
              let attrs = try? fm.attributesOfItem(atPath: targetURL.path),
              let mtime = attrs[.modificationDate] as? Date
        else {
            return nil
        }

        let minimumAcceptableMtime = scanStartedAt.addingTimeInterval(-abs(mtimeToleranceSeconds))
        guard mtime >= minimumAcceptableMtime else {
            return nil
        }

        guard let rawContent = try? String(contentsOf: targetURL, encoding: .utf8),
              !rawContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            return nil
        }

        let whitelistPatterns = CleanPathValidator.loadWhitelistPatterns(from: wlURL)
        let validator = CleanPathValidator(
            homeDirectory: homeDirectory,
            rootPrefix: rootPrefix,
            userCacheVarFolderPrefix: userCacheVarFolderPrefix,
            whitelistPatterns: whitelistPatterns
        )
        let resolver = appNameResolver ?? CachedAppBundleNameResolver.shared.snapshotForScan()

        let snapshot = CleanListParser.parse(
            rawContent,
            homeDirectory: homeDirectory,
            validator: validator,
            report: report,
            appNameResolver: resolver,
            scannedAt: Date(),
            sourceFileMtime: mtime
        )

        return snapshot.isEmpty ? nil : snapshot
    }
}
