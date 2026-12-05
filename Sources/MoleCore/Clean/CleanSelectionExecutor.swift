import AppKit
import Darwin
import Foundation

// MARK: - Running Apps Provider (Protocol-Injected for Tests)

public protocol RunningAppsProviding: Sendable {
    func runningBundleIdentifiers() -> Set<String>
}

public struct StaticRunningAppsProvider: RunningAppsProviding {
    private let bundleIDs: Set<String>

    public init(_ bundleIDs: Set<String> = []) {
        self.bundleIDs = Set(bundleIDs.map { $0.lowercased() })
    }

    public func runningBundleIdentifiers() -> Set<String> {
        bundleIDs
    }
}

public struct LiveRunningAppsProvider: RunningAppsProviding {
    public init() {}

    public func runningBundleIdentifiers() -> Set<String> {
        let ids = NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() }
        return Set(ids)
    }
}

// MARK: - Execution Progress & Result Models

public struct CleanExecutionProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let currentPath: String
    public let currentDisplayName: String

    public init(completed: Int, total: Int, currentPath: String, currentDisplayName: String) {
        self.completed = completed
        self.total = max(0, total)
        self.currentPath = currentPath
        self.currentDisplayName = currentDisplayName
    }

    public var fraction: Double {
        guard total > 0 else { return 0 }
        return min(1.0, max(0.0, Double(completed) / Double(total)))
    }
}

public struct CleanSkippedEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let displayPath: String
    public let reason: String

    public init(path: String, displayPath: String? = nil, reason: String) {
        self.path = path
        self.displayPath = displayPath ?? path
        self.reason = reason
    }
}

public struct CleanFailedEntry: Identifiable, Sendable, Equatable, Hashable {
    public var id: String { path }
    public let path: String
    public let displayPath: String
    public let error: String

    public init(path: String, displayPath: String? = nil, error: String) {
        self.path = path
        self.displayPath = displayPath ?? path
        self.error = error
    }
}

public struct CleanSelectionResult: Sendable, Equatable {
    public let movedCount: Int
    public let movedBytes: Int64
    public let skipped: [CleanSkippedEntry]
    public let failed: [CleanFailedEntry]
    public let mode: CleanExecutionMode
    public let trashRecords: [TrashedItemRecord]
    public let processedPaths: Set<String>
    public let wasCancelled: Bool
    public let usedFullMoleCleanShortcut: Bool
    public let completedAt: Date

    public init(
        movedCount: Int,
        movedBytes: Int64,
        skipped: [CleanSkippedEntry] = [],
        failed: [CleanFailedEntry] = [],
        mode: CleanExecutionMode,
        trashRecords: [TrashedItemRecord] = [],
        processedPaths: Set<String> = [],
        wasCancelled: Bool = false,
        usedFullMoleCleanShortcut: Bool = false,
        completedAt: Date = Date()
    ) {
        self.movedCount = max(0, movedCount)
        self.movedBytes = max(0, movedBytes)
        self.skipped = skipped
        self.failed = failed
        self.mode = mode
        self.trashRecords = trashRecords
        self.processedPaths = processedPaths
        self.wasCancelled = wasCancelled
        self.usedFullMoleCleanShortcut = usedFullMoleCleanShortcut
        self.completedAt = completedAt
    }

    public var movedBytesText: String {
        ByteSizeParser.formatDecimal(movedBytes)
    }

    public var trashURLs: [URL] {
        trashRecords.compactMap(\.trashURL)
    }

    public var canRevealInTrash: Bool {
        mode == .moveToTrash && !trashURLs.isEmpty
    }

    public var canUndo: Bool {
        mode == .moveToTrash && !trashURLs.isEmpty
    }

    public var hasWarningsOrFailures: Bool {
        !skipped.isEmpty || !failed.isEmpty || wasCancelled
    }
}

// MARK: - Executor Protocol & Live Implementation

public protocol CleanSelectionExecuting: Sendable {
    func execute(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        onProgress: (@Sendable (CleanExecutionProgress) -> Void)?
    ) async -> CleanSelectionResult
}

/// Production selective cleaner.
/// - Re-validates EVERY path at execution time (path rules + parent symlink escape + snapshot membership).
/// - Skips paths belonging to currently running apps (`~/Library/Caches/<bundle>`, `~/Library/Containers/<bundle>`).
/// - Never invokes shell `rm -rf` and never manually recurses outside the single selected path.
/// - Handles leaf symlinks safely (`trashItem` / `removeItem` operates on the symlink entry itself, never following it).
/// - Processes large batches (5000+ paths) off the main thread with cancellable throttled progress.
public struct LiveCleanSelectionExecutor: CleanSelectionExecuting {
    public init() {}

    public func execute(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        onProgress: (@Sendable (CleanExecutionProgress) -> Void)?
    ) async -> CleanSelectionResult {
        await Task.detached(priority: .userInitiated) {
            Self.runBatchSynchronously(
                items: items,
                mode: mode,
                snapshotPaths: snapshotPaths,
                validator: validator,
                runningApps: runningApps,
                onProgress: onProgress
            )
        }.value
    }

    private static func runBatchSynchronously(
        items: [CleanPathItem],
        mode: CleanExecutionMode,
        snapshotPaths: Set<String>,
        validator: CleanPathValidator,
        runningApps: RunningAppsProviding,
        onProgress: (@Sendable (CleanExecutionProgress) -> Void)?
    ) -> CleanSelectionResult {
        let fm = FileManager.default
        let runningBundleIDs = Set(runningApps.runningBundleIdentifiers().map { $0.lowercased() })

        // Deduplicate by path and filter out any selected children already covered by a selected ancestor in this batch.
        let deduplicated = pruneAncestorCovered(items: items)
        let total = deduplicated.count

        var movedCount = 0
        var movedBytes: Int64 = 0
        var skipped: [CleanSkippedEntry] = []
        var failed: [CleanFailedEntry] = []
        var trashRecords: [TrashedItemRecord] = []
        var processedPaths = Set<String>()
        var wasCancelled = false

        let progressStep = total > 200 ? max(10, total / 100) : 1

        for (index, item) in deduplicated.enumerated() {
            if Task.isCancelled {
                wasCancelled = true
                break
            }

            if index == 0 || index == total - 1 || (index % progressStep == 0) {
                onProgress?(
                    CleanExecutionProgress(
                        completed: index,
                        total: total,
                        currentPath: item.displayPath,
                        currentDisplayName: item.name
                    )
                )
            }

            // 1. Re-validate path structure, parent symlink escape, whitelist, and snapshot membership.
            if let denial = validator.validateForExecution(path: item.path, snapshotPaths: snapshotPaths) {
                skipped.append(CleanSkippedEntry(path: item.path, displayPath: item.displayPath, reason: denial))
                continue
            }

            // 2. Skip if owning app is currently running (best-effort mirror of Mole's running-app protection).
            if let runningBundle = matchingRunningBundleID(
                for: item.path,
                homeDirectory: validator.homeDirectory,
                runningBundleIDs: runningBundleIDs
            ) {
                skipped.append(
                    CleanSkippedEntry(
                        path: item.path,
                        displayPath: item.displayPath,
                        reason: "应用正在运行（\(runningBundle)），已安全跳过"
                    )
                )
                continue
            }

            // 3. Check existence via lstat (does NOT follow leaf symlinks).
            var st = stat()
            if lstat(item.path, &st) != 0 {
                if errno == ENOENT {
                    // Vanished files count as already cleaned (success).
                    movedCount += 1
                    movedBytes += item.sizeBytes ?? 0
                    processedPaths.insert(item.path)
                } else {
                    let msg = String(cString: strerror(errno))
                    failed.append(CleanFailedEntry(path: item.path, displayPath: item.displayPath, error: "读取状态失败：\(msg)"))
                }
                continue
            }

            // 4. Perform single-path moveToTrash or permanent removeItem (never follows leaf symlinks).
            let targetURL = URL(fileURLWithPath: item.path)
            do {
                switch mode {
                case .moveToTrash:
                    var resultingURL: NSURL?
                    try fm.trashItem(at: targetURL, resultingItemURL: &resultingURL)
                    movedCount += 1
                    movedBytes += item.sizeBytes ?? 0
                    processedPaths.insert(item.path)
                    trashRecords.append(
                        TrashedItemRecord(
                            originalPath: item.path,
                            trashPath: resultingURL?.path,
                            name: item.name,
                            sizeBytes: item.sizeBytes ?? 0,
                            category: .caches,
                            needsAdmin: false
                        )
                    )
                case .permanentDelete:
                    try fm.removeItem(at: targetURL)
                    movedCount += 1
                    movedBytes += item.sizeBytes ?? 0
                    processedPaths.insert(item.path)
                }
            } catch let nsError as NSError where nsError.domain == NSCocoaErrorDomain && nsError.code == NSFileNoSuchFileError {
                // File vanished concurrently → treat as success.
                movedCount += 1
                movedBytes += item.sizeBytes ?? 0
                processedPaths.insert(item.path)
            } catch {
                failed.append(
                    CleanFailedEntry(
                        path: item.path,
                        displayPath: item.displayPath,
                        error: error.localizedDescription
                    )
                )
            }
        }

        if total > 0 && !wasCancelled {
            onProgress?(
                CleanExecutionProgress(
                    completed: total,
                    total: total,
                    currentPath: "",
                    currentDisplayName: "已完成"
                )
            )
        }

        return CleanSelectionResult(
            movedCount: movedCount,
            movedBytes: movedBytes,
            skipped: skipped,
            failed: failed,
            mode: mode,
            trashRecords: trashRecords,
            processedPaths: processedPaths,
            wasCancelled: wasCancelled,
            usedFullMoleCleanShortcut: false,
            completedAt: Date()
        )
    }

    /// Extracts bundle identifier if path is under `~/Library/Caches/<bundle>` or `~/Library/Containers/<bundle>/...`
    /// and matches an entry in `runningBundleIDs`.
    public static func matchingRunningBundleID(
        for path: String,
        homeDirectory: String,
        runningBundleIDs: Set<String>
    ) -> String? {
        guard !runningBundleIDs.isEmpty else { return nil }
        guard path.hasPrefix(homeDirectory + "/") else { return nil }
        let rel = String(path.dropFirst(homeDirectory.count + 1))
        let comps = rel.split(separator: "/").map(String.init)
        guard comps.count >= 3, comps[0] == "Library" else { return nil }
        if comps[1] == "Caches" || comps[1] == "Containers" {
            let candidate = comps[2].lowercased()
            if runningBundleIDs.contains(candidate) {
                return comps[2]
            }
        }
        return nil
    }

    private static func pruneAncestorCovered(items: [CleanPathItem]) -> [CleanPathItem] {
        var seen = Set<String>()
        var unique: [CleanPathItem] = []
        for item in items where !seen.contains(item.path) {
            seen.insert(item.path)
            unique.append(item)
        }
        // Sort shallower paths first so ancestors are registered before descendants.
        let sortedByDepth = unique.sorted { a, b in
            let da = a.path.split(separator: "/").count
            let db = b.path.split(separator: "/").count
            if da != db { return da < db }
            return a.path < b.path
        }
        var keptPaths = Set<String>()
        var result: [CleanPathItem] = []
        for item in sortedByDepth {
            var covered = false
            var parent = (item.path as NSString).deletingLastPathComponent
            while parent.count > 1 {
                if keptPaths.contains(parent) {
                    covered = true
                    break
                }
                let next = (parent as NSString).deletingLastPathComponent
                if next == parent { break }
                parent = next
            }
            if !covered {
                keptPaths.insert(item.path)
                result.append(item)
            }
        }
        return result
    }
}

// MARK: - Trash Restorer for Selective Cleanup

/// Restores items moved to Trash by `LiveCleanSelectionExecutor`, strictly validating destinations
/// against `CleanPathValidator` and never scanning `~/.Trash` or overwriting existing files.
public struct CleanTrashRestorer: Sendable {
    public init() {}

    public func restore(
        records: [TrashedItemRecord],
        validator: CleanPathValidator
    ) async -> TrashRestoreResult {
        await Task.detached(priority: .userInitiated) {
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
                            outcome: .skipped("未记录废纸篓路径，无法自动放回")
                        )
                    )
                    continue
                }

                if let denial = validator.validationFailureReason(for: record.originalPath) {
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

                var st = stat()
                guard lstat(trashPath, &st) == 0 else {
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

                var origStat = stat()
                if lstat(record.originalPath, &origStat) == 0 {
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
                            outcome: .failed("放回失败：\(error.localizedDescription)")
                        )
                    )
                }
            }

            return TrashRestoreResult(restoredPaths: restoredPaths, itemResults: itemResults)
        }.value
    }
}
