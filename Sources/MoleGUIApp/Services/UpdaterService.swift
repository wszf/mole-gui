import AppKit
import Foundation
import MoleCore
@preconcurrency import Sparkle

@MainActor
private final class MoleUpdaterDelegateProxy: NSObject, SPUUpdaterDelegate {
    #if DEBUG
    let feedURLOverride: String?
    let suppressScheduledBackgroundChecks: Bool
    #endif

    var onCheckCycleFinished: (@MainActor () -> Void)?
    var onCheckPhaseFinished: (@MainActor () -> Void)?
    var onWillRelaunch: (@MainActor () -> Void)?

    #if DEBUG
    init(feedURLOverride: String?, suppressScheduledBackgroundChecks: Bool) {
        self.feedURLOverride = feedURLOverride
        self.suppressScheduledBackgroundChecks = suppressScheduledBackgroundChecks
        super.init()
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURLOverride
    }

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        if suppressScheduledBackgroundChecks && updateCheck == .updatesInBackground {
            throw NSError(
                domain: "com.wszf.MoleGUI.Debug",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Automated debug run suppresses scheduled background update checks."]
            )
        }
    }
    #else
    override init() {
        super.init()
    }
    #endif

    func updater(_ updater: SPUUpdater, didFinishLoading appcast: SUAppcast) {
        onCheckPhaseFinished?()
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        onCheckPhaseFinished?()
    }

    func updaterDidNotFindUpdate(_ updater: SPUUpdater, error: any Error) {
        onCheckCycleFinished?()
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        onCheckCycleFinished?()
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        onCheckCycleFinished?()
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        onWillRelaunch?()
    }
}

/// Wraps Sparkle 2 `SPUStandardUpdaterController` for in-app auto-updates,
/// observing KVO state on the main actor with strict Swift 6 concurrency safety.
@MainActor
@Observable
final class UpdaterService {
    private let delegateProxy: MoleUpdaterDelegateProxy
    private let controller: SPUStandardUpdaterController

    private var canCheckObservation: NSKeyValueObservation?
    private var autoChecksObservation: NSKeyValueObservation?
    private var autoDownloadsObservation: NSKeyValueObservation?

    #if DEBUG
    private var debugLaunchCheckTask: Task<Void, Never>?
    #endif

    private(set) var canCheckForUpdates: Bool
    private(set) var isCheckingForUpdates: Bool = false
    private(set) var lastUpdateCheckDate: Date?

    private var _automaticallyChecksForUpdates: Bool
    private var _automaticallyDownloadsUpdates: Bool

    let currentVersion: String
    let buildNumber: String

    var onWillRelaunch: (@MainActor () -> Void)? {
        didSet {
            delegateProxy.onWillRelaunch = onWillRelaunch
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { _automaticallyChecksForUpdates }
        set {
            _automaticallyChecksForUpdates = newValue
            controller.updater.automaticallyChecksForUpdates = newValue
        }
    }

    var automaticallyDownloadsUpdates: Bool {
        get { _automaticallyDownloadsUpdates }
        set {
            _automaticallyDownloadsUpdates = newValue
            controller.updater.automaticallyDownloadsUpdates = newValue
        }
    }

    var isCheckButtonDisabled: Bool {
        !canCheckForUpdates || isCheckingForUpdates
    }

    var formattedVersion: String {
        UpdateSettingsFormatter.versionDisplay(shortVersion: currentVersion, buildNumber: buildNumber)
    }

    var formattedLastCheckDate: String {
        UpdateSettingsFormatter.lastCheckDisplay(date: lastUpdateCheckDate)
    }

    #if DEBUG
    var effectiveFeedURLString: String? {
        controller.updater.feedURL?.absoluteString
    }
    #endif

    init(launchOptions: LaunchOptions, bundle: Bundle = .main) {
        self.currentVersion = (bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "1.1.0"
        self.buildNumber = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? "1"

        #if DEBUG
        let proxy = MoleUpdaterDelegateProxy(
            feedURLOverride: launchOptions.updateFeedURLOverride,
            suppressScheduledBackgroundChecks: launchOptions.isAutomatedDebugRun
        )
        #else
        let proxy = MoleUpdaterDelegateProxy()
        #endif
        self.delegateProxy = proxy

        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: proxy,
            userDriverDelegate: nil
        )
        self.controller = controller

        let updater = controller.updater
        self.canCheckForUpdates = updater.canCheckForUpdates
        self._automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        self._automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        self.lastUpdateCheckDate = updater.lastUpdateCheckDate

        proxy.onCheckPhaseFinished = { [weak self] in
            guard let self else { return }
            self.isCheckingForUpdates = false
            self.refreshStatus()
        }
        proxy.onCheckCycleFinished = { [weak self] in
            guard let self else { return }
            self.isCheckingForUpdates = false
            self.refreshStatus()
        }

        canCheckObservation = updater.observe(\.canCheckForUpdates, options: [.new]) { [weak self] _, change in
            let value = change.newValue
            Task { @MainActor [weak self] in
                guard let self, let value else { return }
                self.canCheckForUpdates = value
                self.lastUpdateCheckDate = self.controller.updater.lastUpdateCheckDate
            }
        }
        autoChecksObservation = updater.observe(\.automaticallyChecksForUpdates, options: [.new]) { [weak self] _, change in
            let value = change.newValue
            Task { @MainActor [weak self] in
                guard let self, let value else { return }
                if self._automaticallyChecksForUpdates != value {
                    self._automaticallyChecksForUpdates = value
                }
            }
        }
        autoDownloadsObservation = updater.observe(\.automaticallyDownloadsUpdates, options: [.new]) { [weak self] _, change in
            let value = change.newValue
            Task { @MainActor [weak self] in
                guard let self, let value else { return }
                if self._automaticallyDownloadsUpdates != value {
                    self._automaticallyDownloadsUpdates = value
                }
            }
        }
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        NSApp.activate(ignoringOtherApps: true)
        isCheckingForUpdates = true
        controller.checkForUpdates(nil)
        refreshStatus()
    }

    #if DEBUG
    func checkForUpdatesInBackground() {
        controller.updater.checkForUpdatesInBackground()
        refreshStatus()
    }

    func scheduleDebugLaunchUpdateCheckIfNeeded(launchOptions: LaunchOptions) {
        guard launchOptions.checkForUpdatesOnLaunch || launchOptions.checkForUpdatesInBackgroundOnLaunch else {
            return
        }
        debugLaunchCheckTask?.cancel()
        let interactive = launchOptions.checkForUpdatesOnLaunch
        debugLaunchCheckTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self, !Task.isCancelled else { return }
            if interactive {
                self.checkForUpdates()
            } else {
                self.checkForUpdatesInBackground()
            }
        }
    }

    func cancelDebugLaunchUpdateCheck() {
        debugLaunchCheckTask?.cancel()
        debugLaunchCheckTask = nil
    }
    #endif

    func refreshStatus() {
        let updater = controller.updater
        canCheckForUpdates = updater.canCheckForUpdates
        if _automaticallyChecksForUpdates != updater.automaticallyChecksForUpdates {
            _automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        }
        if _automaticallyDownloadsUpdates != updater.automaticallyDownloadsUpdates {
            _automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        }
        lastUpdateCheckDate = updater.lastUpdateCheckDate
    }
}
