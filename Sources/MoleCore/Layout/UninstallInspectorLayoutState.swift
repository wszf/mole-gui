import Foundation

/// Pure state/layout derivation for the Uninstall inspector column and its scroll-reset tokens.
/// Keeps selection highlighting, inspector branch identity, and scroll-to-top resets consistent
/// across idle, scanning, live, progress, post-trash result, missing-bundle, and undo transitions.
public enum UninstallInspectorMode: Equatable, Hashable, Sendable {
    case progress(appID: String)
    case postTrashResult(stateID: UUID)
    case missingApp(noticeID: UUID)
    case liveApp(appID: String, scanStamp: TimeInterval)
    case empty

    /// Stable view identity for SwiftUI branch transitions so a previous branch's `NSScrollView`
    /// never carries its stale vertical scroll offset into a newly entered mode.
    public var branchIdentity: String {
        switch self {
        case .progress(let appID):
            return "progress:\(appID)"
        case .postTrashResult(let stateID):
            return "result:\(stateID.uuidString)"
        case .missingApp(let noticeID):
            return "removed:\(noticeID.uuidString)"
        case .liveApp(let appID, _):
            return "live:\(appID)"
        case .empty:
            return "empty"
        }
    }

    /// Scroll-reset token passed to `MoleScrollContainer(resetID:)` so the active inner scroll view
    /// resets to the top whenever the inspected app, scan result, or post-action state changes.
    public var scrollResetToken: String {
        switch self {
        case .progress(let appID):
            return "progress:\(appID)"
        case .postTrashResult(let stateID):
            return "result:\(stateID.uuidString)"
        case .missingApp(let noticeID):
            return "removed:\(noticeID.uuidString)"
        case .liveApp(let appID, let scanStamp):
            return "live:\(appID):\(Int64((scanStamp * 1000).rounded()))"
        case .empty:
            return "empty"
        }
    }

    /// Returns the app ID that should be highlighted in the left inventory list, or `nil` when
    /// showing a post-trash result card, missing-bundle notice, or idle empty state.
    public var highlightedInventoryAppID: String? {
        switch self {
        case .progress(let appID):
            return appID
        case .liveApp(let appID, _):
            return appID
        case .postTrashResult, .missingApp, .empty:
            return nil
        }
    }

    public static func resolve(
        showsProgressStage: Bool,
        showsFullPostTrashResultCard: Bool,
        postTrashStateID: UUID?,
        missingNoticeID: UUID?,
        inspectedAppID: String?,
        scanDate: Date?
    ) -> UninstallInspectorMode {
        if showsProgressStage {
            return .progress(appID: inspectedAppID ?? "active")
        }
        if showsFullPostTrashResultCard, let postTrashStateID {
            return .postTrashResult(stateID: postTrashStateID)
        }
        if let missingNoticeID {
            return .missingApp(noticeID: missingNoticeID)
        }
        if let inspectedAppID {
            return .liveApp(appID: inspectedAppID, scanStamp: scanDate?.timeIntervalSince1970 ?? 0)
        }
        return .empty
    }
}

/// Pure scroll-reset token builder for Clean & Purge result/progress transitions.
public enum OperationPageScrollToken: Sendable {
    public static func clean(
        showsProgress: Bool,
        selectionResultID: String?,
        executionResultID: String?,
        isScanning: Bool,
        snapshotDate: Date?
    ) -> String {
        if showsProgress { return "clean:progress" }
        if let selectionResultID { return "clean:selection-result:\(selectionResultID)" }
        if let executionResultID { return "clean:exec-result:\(executionResultID)" }
        // Keep preview & streaming on a stable token so streamed categories and background
        // Mole verification updates never jank or reset the user's scroll position.
        return "clean:preview"
    }

    public static func purge(
        showsProgress: Bool,
        executionResultID: String?,
        isScanning: Bool,
        reportItemCount: Int
    ) -> String {
        if showsProgress { return "purge:progress" }
        if let executionResultID { return "purge:exec-result:\(executionResultID)" }
        if isScanning { return "purge:scanning" }
        return "purge:preview:\(reportItemCount)"
    }

    public static func analyze(
        showsProgress: Bool,
        removalResultID: UUID?,
        currentPath: String?
    ) -> String {
        if showsProgress { return "analyze:progress" }
        if let removalResultID { return "analyze:result:\(removalResultID.uuidString)" }
        return "analyze:browse:\(currentPath ?? "__overview__")"
    }
}
