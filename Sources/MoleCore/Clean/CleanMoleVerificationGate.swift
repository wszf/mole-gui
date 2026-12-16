import Foundation

// MARK: - Authoritative Background Mole Verification State & Summary

public struct CleanMoleVerificationSummary: Sendable, Equatable {
    public let verifiedAt: Date
    public let duration: TimeInterval
    public let verifiedItemCount: Int
    public let lockedItemCount: Int
    public let moleOnlyItemCount: Int
    public let molePrimaryPathSet: Set<String>
    public let moleSnapshotPathSet: Set<String>
    public let moleSkippedSlowRoots: Bool
    public let disagreedPaths: [String]

    public init(
        verifiedAt: Date,
        duration: TimeInterval,
        verifiedItemCount: Int,
        lockedItemCount: Int,
        moleOnlyItemCount: Int,
        molePrimaryPathSet: Set<String>,
        moleSnapshotPathSet: Set<String>,
        moleSkippedSlowRoots: Bool,
        disagreedPaths: [String]
    ) {
        self.verifiedAt = verifiedAt
        self.duration = duration
        self.verifiedItemCount = verifiedItemCount
        self.lockedItemCount = lockedItemCount
        self.moleOnlyItemCount = moleOnlyItemCount
        self.molePrimaryPathSet = molePrimaryPathSet
        self.moleSnapshotPathSet = moleSnapshotPathSet
        self.moleSkippedSlowRoots = moleSkippedSlowRoots
        self.disagreedPaths = disagreedPaths
    }

    public var hasDisagreements: Bool {
        lockedItemCount > 0
    }
}

public enum CleanMoleVerificationState: Sendable, Equatable {
    case idle
    case staleCache(scannedAt: Date)
    case scanningFastPreview
    case verifyingWithMole(startedAt: Date)
    case verified(CleanMoleVerificationSummary)
    case verificationFailed(reason: String)

    public var isVerified: Bool {
        if case .verified = self { return true }
        return false
    }

    public var isVerifying: Bool {
        if case .verifyingWithMole = self { return true }
        return false
    }

    public var summary: CleanMoleVerificationSummary? {
        if case .verified(let s) = self { return s }
        return nil
    }
}

// MARK: - Authoritative Safety Gate

/// Enforces the fail-closed authoritative Mole verification policy:
/// 1. Cached snapshots are strictly read-only previews and NEVER executable.
/// 2. Fresh fast-scanner previews appear immediately (streaming) in `.pendingVerification` state
///    while bundled `mo clean --dry-run` runs in the background as the authoritative verifier.
/// 3. Any item NOT present in the latest completed Mole `clean-list.txt` (including project-cache
///    roots that hit Mole's 6s timeout) is marked `.unverifiedByMole`, deselected, disabled in UI,
///    and excluded from `executableSnapshotPathSet`.
/// 4. If background Mole verification fails or times out, all items remain non-executable until
///    a fresh verification succeeds.
/// 5. The full-selection permanent `mo clean` shortcut is permitted ONLY when the user's selection
///    equals Mole's verified `clean-list.txt` primary path set **exactly** (preventing `mo clean`
///    from deleting extra items that `FastCleanScanner` intentionally excluded).
public enum CleanMoleVerificationGate: Sendable {
    public static let defaultDisagreementNote =
        "本次后台 Mole 干跑核验未列出此路径（可能受 Mole 保护规则或运行中应用限制），按安全策略已锁定为不可清理"
    public static let timeoutRootDisagreementNote =
        "Mole 后台核验因目录扫描超时跳过此根路径，按安全策略视为未经核验并锁定为不可清理"
    public static let verificationFailedNote =
        "后台 Mole 安全核验未完成，按安全策略暂锁定为不可清理，请点击重试核验"

    /// Marks every non-blocked primary item in a fast-preview snapshot as `.pendingVerification`.
    public static func markPendingVerification(_ snapshot: CleanSnapshot) -> CleanSnapshot {
        snapshot.mappingItems { item in
            guard item.risk != .blocked else { return item }
            return item.withVerification(
                .pendingVerification,
                note: "等待后台 Mole 安全核验确认"
            )
        }
    }

    /// Marks every non-blocked primary item as `.unverifiedByMole` (fail-closed when verification fails/times out).
    public static func markAllUnverified(_ snapshot: CleanSnapshot, reason: String) -> CleanSnapshot {
        snapshot.mappingItems { item in
            guard item.risk != .blocked else { return item }
            return item.withVerification(.unverifiedByMole, note: reason)
        }
    }

    /// Reconciles a fast-preview `CleanSnapshot` against an authoritative `mo clean --dry-run` snapshot.
    /// Mole ALWAYS wins on any disagreement: items absent from `moleSnapshot` become `.unverifiedByMole`.
    public static func reconcile(
        fastSnapshot: CleanSnapshot,
        moleSnapshot: CleanSnapshot?,
        moleOutput: String,
        homeDirectory: String,
        duration: TimeInterval,
        verifiedAt: Date = Date()
    ) -> (snapshot: CleanSnapshot, summary: CleanMoleVerificationSummary) {
        let normHome = CleanPathValidator.standardizeAbsolute(homeDirectory) ?? homeDirectory
        let resolvedHome = CleanPathValidator.canonicalizeExistingPath(normHome)

        let skippedSlowRoots = moleOutput.localizedCaseInsensitiveContains("slow/incomplete root scans")
            || moleOutput.localizedCaseInsensitiveContains("skipped") && moleOutput.localizedCaseInsensitiveContains("root scan")

        let molePrimaryPaths = moleSnapshot?.primaryPathSet ?? []
        let moleAllPaths = moleSnapshot?.snapshotPathSet ?? []

        var verifiedCount = 0
        var lockedCount = 0
        var disagreedPaths: [String] = []

        let reconciled = fastSnapshot.mappingItems { item in
            guard item.risk != .blocked else {
                return item
            }
            if isPathConfirmedByMole(
                item.path,
                moleAllPaths: moleAllPaths,
                molePrimaryPaths: molePrimaryPaths,
                homeDirectory: normHome,
                resolvedHomeDirectory: resolvedHome
            ) {
                verifiedCount += 1
                return item.withVerification(.verified, note: nil)
            } else {
                lockedCount += 1
                disagreedPaths.append(item.path)
                let note: String
                if skippedSlowRoots && item.groupKey == "project:artifacts" {
                    note = timeoutRootDisagreementNote
                } else {
                    note = defaultDisagreementNote
                }
                return item.withVerification(.unverifiedByMole, note: note)
            }
        }

        let moleOnlyCount = molePrimaryPaths.subtracting(fastSnapshot.primaryPathSet).count

        let summary = CleanMoleVerificationSummary(
            verifiedAt: verifiedAt,
            duration: max(0, duration),
            verifiedItemCount: verifiedCount,
            lockedItemCount: lockedCount,
            moleOnlyItemCount: moleOnlyCount,
            molePrimaryPathSet: molePrimaryPaths,
            moleSnapshotPathSet: moleAllPaths,
            moleSkippedSlowRoots: skippedSlowRoots,
            disagreedPaths: disagreedPaths
        )

        return (reconciled, summary)
    }

    /// Strict fail-closed execution eligibility check.
    public static func canExecuteSelection(
        isShowingStaleCache: Bool,
        isScanning: Bool,
        isExecuting: Bool,
        verificationState: CleanMoleVerificationState,
        selectedCount: Int
    ) -> Bool {
        guard !isShowingStaleCache, !isScanning, !isExecuting, selectedCount > 0 else {
            return false
        }
        return verificationState.isVerified
    }

    /// Computes the authoritative path set passed to `CleanSelectionExecutor` as `snapshotPaths`.
    /// Only items verified by BOTH the fresh snapshot AND the latest completed Mole dry-run are included.
    public static func executableSnapshotPathSet(
        fastSnapshot: CleanSnapshot,
        verificationState: CleanMoleVerificationState
    ) -> Set<String> {
        guard case .verified = verificationState else {
            return []
        }
        var allowed = Set<String>()
        for item in fastSnapshot.allPrimaryItemsByID.values where item.isExecutable {
            allowed.insert(item.path)
        }
        return allowed
    }

    /// The `"all selected + permanent -> run mo clean"` shortcut may ONLY be used when:
    /// 1. Not viewing stale cache and not in a synthetic fixture directory.
    /// 2. Background Mole verification succeeded (`.verified`).
    /// 3. Every primary item in the UI snapshot is selected (`isEntireSnapshotSelected`).
    /// 4. The selected primary path set equals Mole's authoritative `clean-list.txt` primary path set **EXACTLY**.
    ///    (If the fast scanner omitted even 1 item that Mole listed, we fall back to per-item execution
    ///     so `mo clean` never deletes an item the user wasn't shown.)
    public static func canUseFullMoleCleanShortcut(
        selectionModel: CleanSelectionModel,
        verificationState: CleanMoleVerificationState,
        isShowingStaleCache: Bool,
        isFixtureMode: Bool
    ) -> Bool {
        guard !isShowingStaleCache,
              !isFixtureMode,
              case .verified(let summary) = verificationState,
              selectionModel.isEntireSnapshotSelected,
              !summary.molePrimaryPathSet.isEmpty
        else {
            return false
        }
        let selectedPaths = Set(selectionModel.selectedItems.map(\.path))
        return selectedPaths == summary.molePrimaryPathSet
    }

    // MARK: - Internal Matching

    private static func isPathConfirmedByMole(
        _ rawPath: String,
        moleAllPaths: Set<String>,
        molePrimaryPaths: Set<String>,
        homeDirectory: String,
        resolvedHomeDirectory: String
    ) -> Bool {
        guard let norm = CleanPathValidator.standardizeAbsolute(rawPath) else {
            return false
        }
        if moleAllPaths.contains(norm) {
            return true
        }
        // Check if an ancestor directory is listed by Mole (never allow `/` or home itself).
        var current = (norm as NSString).deletingLastPathComponent
        while current.count > 1 && current != homeDirectory && current != resolvedHomeDirectory {
            if molePrimaryPaths.contains(current) {
                return true
            }
            let next = (current as NSString).deletingLastPathComponent
            if next == current { break }
            current = next
        }
        return false
    }
}
