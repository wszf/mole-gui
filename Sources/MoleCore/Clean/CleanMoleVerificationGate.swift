import Foundation
import os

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
    /// Subset of `disagreedPaths` that had been classified `.safe` before Mole verification.
    /// Non-empty means Mole disagreed with a SAFE classification (diagnostic signal for rule tightening).
    public let safeDisagreedPaths: [String]

    public init(
        verifiedAt: Date,
        duration: TimeInterval,
        verifiedItemCount: Int,
        lockedItemCount: Int,
        moleOnlyItemCount: Int,
        molePrimaryPathSet: Set<String>,
        moleSnapshotPathSet: Set<String>,
        moleSkippedSlowRoots: Bool,
        disagreedPaths: [String],
        safeDisagreedPaths: [String] = []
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
        self.safeDisagreedPaths = safeDisagreedPaths
    }

    public var hasDisagreements: Bool {
        lockedItemCount > 0
    }

    public var hasSafeDisagreements: Bool {
        !safeDisagreedPaths.isEmpty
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

// MARK: - Authoritative Safety Gate (Safe-Before-Verify + Mole-Wins Reconciliation)

/// Enforces the tiered safe-before-verify & fail-closed Mole verification policy:
/// 1. Cached snapshots are strictly read-only previews and NEVER selectable or executable.
/// 2. While fast scan is in progress (`isScanning == true`), execution is disabled.
/// 3. Once fast scan completes, items matched by explicit SAFE Mole target rules
///    (`targetKind.trustLevel == .safe` and not blocked/protected/whitelisted/running) become
///    `.readyBeforeVerification` and are immediately selectable & executable per-item.
///    All FUZZY items (project caches, heuristic walks, ambiguous reverse-DNS names, unclassified)
///    stay `.pendingVerification` (locked, non-selectable, non-executable) until Mole lists them.
/// 4. Background `mo clean --dry-run` still runs as the authoritative verifier:
///    - Items listed by Mole become `.verified` (Fast ∩ Mole).
///    - Items NOT listed by Mole (INCLUDING SAFE items — Mole ALWAYS wins!) become `.unverifiedByMole`,
///      deselected and locked; any SAFE disagreement is recorded as a diagnostic.
///    - If background verification fails/cancels, all FUZZY/unclassified items lock as `.unverifiedByMole`.
/// 5. The full-selection permanent `mo clean` shortcut is permitted ONLY when verified AND
///    the selected primary path set equals Mole's `clean-list.txt` primary path set **exactly**.
public enum CleanMoleVerificationGate: Sendable {
    private static let diagnosticLogger = Logger(subsystem: "com.wszf.MoleGUI", category: "CleanVerificationGate")

    public static let readyBeforeVerificationNote =
        "已匹配 Mole 明确安全缓存/日志规则，可立即清理（后台 Mole 核验仍在同步复核）"
    public static let waitingForMoleNote =
        "启发式或项目目录项，等待后台 Mole 安全核验确认后才可勾选与清理"
    public static let staleCacheNote =
        "上次缓存预览快照，等待刷新完成后才可清理"
    public static let defaultDisagreementNote =
        "本次后台 Mole 干跑核验未列出此路径（可能受 Mole 保护规则或运行中应用限制），按安全策略已锁定为不可清理"
    public static let safeDisagreementNote =
        "原快速扫描判定为安全规则项，但本次后台 Mole 核验未列出此路径；按 Mole 权威优先策略已锁定为不可清理"
    public static let timeoutRootDisagreementNote =
        "Mole 后台核验因目录扫描超时跳过此根路径，按安全策略视为未经核验并锁定为不可清理"
    public static let verificationFailedNote =
        "后台 Mole 安全核验未完成，按安全策略暂锁定为不可清理，请点击重试核验"

    /// Applies explicit pre-verification trust classification to a fast-scan snapshot:
    /// - `.blocked` items stay blocked.
    /// - `.safe` items (`targetKind.trustLevel == .safe`) become `.readyBeforeVerification`.
    /// - `.fuzzy` items (including `.unclassified`) become `.pendingVerification` (locked until Mole lists them).
    public static func applyPreVerificationTrust(_ snapshot: CleanSnapshot) -> CleanSnapshot {
        snapshot.mappingItems { item in
            guard item.risk != .blocked else { return item }
            switch item.trustLevel {
            case .safe:
                return item.withVerification(
                    .readyBeforeVerification,
                    note: readyBeforeVerificationNote
                )
            case .fuzzy:
                return item.withVerification(
                    .pendingVerification,
                    note: waitingForMoleNote
                )
            }
        }
    }

    /// Marks every non-blocked primary item as `.pendingVerification` (used for stale cache previews so
    /// NO cached item is ever selectable or executable regardless of its `targetKind`).
    public static func markPendingVerification(_ snapshot: CleanSnapshot, note: String? = nil) -> CleanSnapshot {
        snapshot.mappingItems { item in
            guard item.risk != .blocked else { return item }
            return item.withVerification(
                .pendingVerification,
                note: note ?? staleCacheNote
            )
        }
    }

    /// Marks every non-blocked primary item as `.unverifiedByMole` (strict fail-closed lock).
    public static func markAllUnverified(_ snapshot: CleanSnapshot, reason: String) -> CleanSnapshot {
        snapshot.mappingItems { item in
            guard item.risk != .blocked else { return item }
            return item.withVerification(.unverifiedByMole, note: reason)
        }
    }

    /// Locks all FUZZY/unclassified items as `.unverifiedByMole` when background Mole verification fails or
    /// is cancelled, while keeping explicitly classified SAFE items as `.readyBeforeVerification`.
    public static func markFuzzyUnverified(_ snapshot: CleanSnapshot, reason: String) -> CleanSnapshot {
        snapshot.mappingItems { item in
            guard item.risk != .blocked else { return item }
            if item.trustLevel == .safe {
                return item.withVerification(.readyBeforeVerification, note: readyBeforeVerificationNote)
            }
            return item.withVerification(.unverifiedByMole, note: reason)
        }
    }

    /// Reconciles a fast-preview `CleanSnapshot` against an authoritative `mo clean --dry-run` snapshot.
    /// Mole ALWAYS wins on any disagreement: items absent from `moleSnapshot` (including SAFE items)
    /// become `.unverifiedByMole` and any SAFE disagreement is logged as a diagnostic.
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
            || (moleOutput.localizedCaseInsensitiveContains("skipped") && moleOutput.localizedCaseInsensitiveContains("root scan"))

        let molePrimaryPaths = moleSnapshot?.primaryPathSet ?? []
        let moleAllPaths = moleSnapshot?.snapshotPathSet ?? []

        var verifiedCount = 0
        var lockedCount = 0
        var disagreedPaths: [String] = []
        var safeDisagreedPaths: [String] = []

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
                if item.trustLevel == .safe {
                    safeDisagreedPaths.append(item.path)
                    note = safeDisagreementNote
                    diagnosticLogger.warning(
                        "SAFE classification disagreed with Mole dry-run: kind=\(item.targetKind.rawValue, privacy: .public) path=\(item.displayPath, privacy: .public)"
                    )
                } else if skippedSlowRoots && (item.targetKind == .projectCacheWalk || item.groupKey == "project:artifacts") {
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
            disagreedPaths: disagreedPaths,
            safeDisagreedPaths: safeDisagreedPaths
        )

        return (reconciled, summary)
    }

    /// Execution eligibility check using a live `CleanSelectionModel`:
    /// - NEVER executable while showing stale cache, scanning, or already executing.
    /// - Verifies that at least 1 currently selected item belongs to `executableSnapshotPathSet`
    ///   (i.e. selected SAFE `.readyBeforeVerification` pre-verification, or selected `.verified` post-verification).
    public static func canExecuteSelection(
        isShowingStaleCache: Bool,
        isScanning: Bool,
        isExecuting: Bool,
        verificationState: CleanMoleVerificationState,
        selectionModel: CleanSelectionModel?
    ) -> Bool {
        guard !isShowingStaleCache, !isScanning, !isExecuting, let model = selectionModel else {
            return false
        }
        let allowed = executableSnapshotPathSet(
            fastSnapshot: model.snapshot,
            verificationState: verificationState,
            isShowingStaleCache: isShowingStaleCache,
            isScanning: isScanning
        )
        guard !allowed.isEmpty else { return false }
        return model.selectedItems.contains { $0.isExecutable && allowed.contains($0.path) }
    }

    /// Execution eligibility check from precomputed `executableSelectedCount`:
    /// - NEVER executable while showing stale cache, scanning, or already executing.
    /// - After fast scan finishes (`.verifyingWithMole`, `.verified`, or `.verificationFailed`),
    ///   executable as soon as `executableSelectedCount > 0`.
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
        switch verificationState {
        case .verified, .verifyingWithMole, .verificationFailed:
            return true
        case .idle, .staleCache, .scanningFastPreview:
            return false
        }
    }

    /// Computes the allowed path set passed to `CleanSelectionExecutor` as `snapshotPaths`.
    /// - Stale cache or active fast scan: ALWAYS empty.
    /// - Before Mole verification (`.verifyingWithMole` / `.verificationFailed`): ONLY explicitly classified
    ///   SAFE items in `.readyBeforeVerification` state (never FUZZY/pending/unverified/blocked).
    /// - After Mole verification (`.verified`): ONLY items verified by BOTH the fresh snapshot AND the
    ///   latest completed Mole dry-run (`.verified`).
    public static func executableSnapshotPathSet(
        fastSnapshot: CleanSnapshot,
        verificationState: CleanMoleVerificationState,
        isShowingStaleCache: Bool = false,
        isScanning: Bool = false
    ) -> Set<String> {
        guard !isShowingStaleCache, !isScanning else {
            return []
        }
        var allowed = Set<String>()
        switch verificationState {
        case .verified:
            for item in fastSnapshot.allPrimaryItemsByID.values
            where item.isExecutable && item.verificationStatus == .verified {
                allowed.insert(item.path)
            }
        case .verifyingWithMole, .verificationFailed:
            for item in fastSnapshot.allPrimaryItemsByID.values
            where item.isExecutable
                && item.verificationStatus == .readyBeforeVerification
                && item.trustLevel == .safe {
                allowed.insert(item.path)
            }
        case .idle, .staleCache, .scanningFastPreview:
            return []
        }
        return allowed
    }

    /// The `"all selected + permanent -> run mo clean"` shortcut may ONLY be used when:
    /// 1. Not viewing stale cache and not in a synthetic fixture directory.
    /// 2. Background Mole verification succeeded (`.verified`).
    /// 3. Every primary item in the UI snapshot is selected (`isEntireSnapshotSelected`).
    /// 4. The selected primary path set equals Mole's authoritative `clean-list.txt` primary path set **EXACTLY**.
    ///    (If pre-verification, or if the fast scanner omitted even 1 item that Mole listed, we fall back
    ///     to per-item execution so `mo clean` never deletes an item the user wasn't shown.)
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
