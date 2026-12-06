import Foundation
import Observation

/// Observable state managing Full Disk Access detection, per-build banner dismissal,
/// and post-update reauthorization hints.
@MainActor
@Observable
public final class FullDiskAccessState {
    public static let lastGrantedBuildKey = "MoleGUI.fda.lastGrantedBuild"
    public static let dismissedBuildKey = "MoleGUI.fda.dismissedBuild"

    public private(set) var status: FullDiskAccessStatus = .unknown
    public private(set) var lastGrantedBuild: String?
    public private(set) var dismissedBuild: String?
    public private(set) var lastCheckedAt: Date?
    public let currentBuild: String

    private let checker: any FullDiskAccessChecking
    private let userDefaults: UserDefaults
    private let persistChanges: Bool
    private var hasCompletedInitialCheck = false
    private var forcedStatusOverride: FullDiskAccessStatus?

    public init(
        checker: any FullDiskAccessChecking = FullDiskAccessChecker(),
        userDefaults: UserDefaults = .standard,
        currentBuild: String = FullDiskAccessState.defaultCurrentBuild(),
        persistChanges: Bool = true,
        forcedStatus: FullDiskAccessStatus? = nil,
        forcedLastGrantedBuild: String? = nil
    ) {
        self.checker = checker
        self.userDefaults = userDefaults
        self.currentBuild = Self.normalizedBuild(currentBuild)
        self.persistChanges = persistChanges && forcedStatus == nil && forcedLastGrantedBuild == nil
        self.forcedStatusOverride = forcedStatus

        if let forcedLast = Self.cleanedOptionalBuild(forcedLastGrantedBuild) {
            self.lastGrantedBuild = forcedLast
        } else if forcedStatus != nil {
            self.lastGrantedBuild = nil
        } else {
            self.lastGrantedBuild = Self.cleanedOptionalBuild(userDefaults.string(forKey: Self.lastGrantedBuildKey))
        }
        self.dismissedBuild = forcedStatus != nil
            ? nil
            : Self.cleanedOptionalBuild(userDefaults.string(forKey: Self.dismissedBuildKey))

        refresh()
    }

    public static func defaultCurrentBuild(bundle: Bundle = .main) -> String {
        let raw = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return normalizedBuild(raw)
    }

    /// True when the app is currently not granted FDA, yet was previously granted on some build
    /// (commonly happens after an app update/rebuild changes the code signature).
    public var needsReauthorizationHint: Bool {
        status != .granted && !(lastGrantedBuild?.isEmpty ?? true)
    }

    /// True only when FDA is confirmed `.denied` and the user has not dismissed the banner for `currentBuild`.
    /// When `.unknown` (all probe candidates missing), treated as non-prompting.
    public var shouldShowOverviewBanner: Bool {
        status == .denied && dismissedBuild != currentBuild
    }

    /// Re-runs the read-only FDA check and updates persisted build markers.
    @discardableResult
    public func refresh() -> FullDiskAccessStatus {
        let newStatus = forcedStatusOverride ?? checker.status()
        let previousStatus = hasCompletedInitialCheck ? status : nil
        hasCompletedInitialCheck = true
        status = newStatus
        lastCheckedAt = Date()

        if newStatus == .granted {
            lastGrantedBuild = currentBuild
            dismissedBuild = nil
            if persistChanges {
                userDefaults.set(currentBuild, forKey: Self.lastGrantedBuildKey)
                userDefaults.removeObject(forKey: Self.dismissedBuildKey)
            }
        } else if let previousStatus, previousStatus != newStatus, newStatus == .denied {
            // Status flipped to denied (e.g. granted -> denied or unknown -> denied): re-show banner.
            dismissedBuild = nil
            if persistChanges {
                userDefaults.removeObject(forKey: Self.dismissedBuildKey)
            }
        }

        return newStatus
    }

    /// Dismisses the Overview FDA banner for `currentBuild` (「稍后」).
    /// Banner will automatically re-show on a newer build or if FDA status flips.
    public func dismissBanner() {
        dismissedBuild = currentBuild
        if persistChanges {
            userDefaults.set(currentBuild, forKey: Self.dismissedBuildKey)
        }
    }

    #if DEBUG
    /// DEBUG-only state override for automated screenshots and layout audits.
    /// Does not persist to `UserDefaults`.
    public func applyDebugState(
        status: FullDiskAccessStatus,
        lastGrantedBuild: String? = nil,
        dismissedBuild: String? = nil
    ) {
        self.forcedStatusOverride = status
        self.status = status
        self.lastGrantedBuild = Self.cleanedOptionalBuild(lastGrantedBuild)
        self.dismissedBuild = Self.cleanedOptionalBuild(dismissedBuild)
        self.lastCheckedAt = Date()
        self.hasCompletedInitialCheck = true
    }
    #endif

    private static func normalizedBuild(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? "0" : trimmed
    }

    private static func cleanedOptionalBuild(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
