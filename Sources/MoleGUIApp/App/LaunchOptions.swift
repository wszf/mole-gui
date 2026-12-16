import Foundation
import MoleCore
import SwiftUI

enum NavigationPage: String, CaseIterable, Identifiable, Hashable {
    case overview
    case clean
    case uninstall
    case analyze
    case purge
    case installer
    case optimize
    case status
    case history
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "概览"
        case .clean: return "清理"
        case .uninstall: return "卸载应用"
        case .analyze: return "磁盘分析"
        case .purge: return "项目清理"
        case .installer: return "安装包"
        case .optimize: return "系统优化"
        case .status: return "系统状态"
        case .history: return "历史记录"
        case .settings: return "设置"
        }
    }

    var symbol: String {
        switch self {
        case .overview: return "gauge.with.dots.needle.33percent"
        case .clean: return "sparkles"
        case .uninstall: return "square.stack.3d.up.slash"
        case .analyze: return "square.grid.2x2.fill"
        case .purge: return "hammer.fill"
        case .installer: return "shippingbox.fill"
        case .optimize: return "bolt.shield.fill"
        case .status: return "waveform.path.ecg"
        case .history: return "clock.arrow.circlepath"
        case .settings: return "gearshape.fill"
        }
    }

    var iconGradient: [Color] {
        switch self {
        case .overview: return [Color(hex: 0x373AAA), Color(hex: 0x6C63FF)]
        case .clean: return [Color(hex: 0x2B7BFF), Color(hex: 0x3DD6F5)]
        case .uninstall: return [Color(hex: 0xE24C35), Color(hex: 0xFF8A4C)]
        case .analyze: return [Color(hex: 0x7A49F8), Color(hex: 0xC855D8)]
        case .purge: return [Color(hex: 0xEB7C24), Color(hex: 0xFFB020)]
        case .installer: return [Color(hex: 0x16A394), Color(hex: 0x3DD6F5)]
        case .optimize: return [Color(hex: 0x22B573), Color(hex: 0x38D9A9)]
        case .status: return [Color(hex: 0x3D62F5), Color(hex: 0x56CCF2)]
        case .history: return [Color(hex: 0x5B5E8E), Color(hex: 0x848AC2)]
        case .settings: return [Color(hex: 0x575466), Color(hex: 0x848AC2)]
        }
    }

    static var mainSidebarPages: [NavigationPage] {
        [.overview, .clean, .uninstall, .analyze, .purge, .installer, .optimize, .status, .history]
    }
}

struct LaunchOptions: Sendable {
    let initialPage: NavigationPage?
    let forcedAppearance: AppAppearance?
    let showConfirmSheet: Bool
    let screenshotPath: String?
    let screenshotDelay: Double
    let confirmTimeoutSeconds: TimeInterval
    let inspectAppTarget: String?
    let uninstallTab: UninstallTab?
    let smartDeleteForceOn: Bool
    let smartDeleteExtraWatchDir: String?
    let debugAutoConfirmDummy: Bool
    let smartDeletePanelSnapshotPath: String?
    let showAdminConfirmFixture: Bool
    let showCleanResultFixture: Bool
    let showRemovedAppFixture: Bool
    let autoTrashDummyUninstall: Bool
    let autoUndoAfterDummyTrash: Bool
    let expandClean: Bool
    let partialCleanSelection: Bool
    let cleanFixtureDir: String?
    let cleanAutoConfirmFixture: Bool
    let cleanBatchScreenshotDir: String?
    let cleanProgressDelayMS: Int
    let cleanProgressBatchDir: String?
    let showMockMoleCleanProgress: Bool
    let forceReduceMotion: Bool
    let p10LayoutAuditDir: String?
    let p11TrafficAuditDir: String?
    let p12AnalyzeAuditDir: String?
    let p12AnalyzeFixtureDir: String?
    let p13AuditDir: String?
    let p13FixtureDir: String?
    let p14AuditDir: String?
    let p14FixtureDir: String?
    let p15AuditDir: String?
    let p15FixtureDir: String?
    let p16AuditDir: String?
    let p16FixtureDir: String?
    let p17AuditDir: String?
    let p17FixtureDir: String?
    let p17IndexDir: String?
    let p20AuditDir: String?
    let p21AuditDir: String?
    let p23AuditDir: String?
    let p24AuditDir: String?
    let fdaProbe: Bool
    let fdaForcedStatus: FullDiskAccessStatus?
    let fdaForcedLastGrantedBuild: String?
    let updateFeedURLOverride: String?
    let checkForUpdatesOnLaunch: Bool
    let checkForUpdatesInBackgroundOnLaunch: Bool
    let snapshotWidth: Double
    let snapshotHeight: Double

    static func parse(arguments: [String] = ProcessInfo.processInfo.arguments) -> LaunchOptions {
        #if DEBUG
        var page: NavigationPage?
        var appearance: AppAppearance?
        var showConfirm = false
        var screenshotPath: String?
        var screenshotDelay: Double = 4.0
        let confirmTimeout = DebugHookConfig.parseConfirmTimeout(arguments: arguments)
        var inspectAppTarget: String?
        var uninstallTab: UninstallTab?
        var smartDeleteForceOn = false
        var smartDeleteExtraWatchDir: String?
        var debugAutoConfirmDummy = false
        var smartDeletePanelSnapshotPath: String?
        var showAdminConfirmFixture = false
        var showCleanResultFixture = false
        var showRemovedAppFixture = false
        var autoTrashDummyUninstall = false
        var autoUndoAfterDummyTrash = false
        var expandClean = false
        var partialCleanSelection = false
        var cleanFixtureDir: String?
        var cleanAutoConfirmFixture = false
        var cleanBatchScreenshotDir: String?
        let cleanProgressDelayMS = DebugHookConfig.parseCleanProgressDelayMS(arguments: arguments)
        var cleanProgressBatchDir: String?
        var showMockMoleCleanProgress = false
        var forceReduceMotion = false
        var p10LayoutAuditDir: String?
        var p11TrafficAuditDir: String?
        var p12AnalyzeAuditDir: String?
        var p12AnalyzeFixtureDir: String?
        var p13AuditDir: String?
        var p13FixtureDir: String?
        var p14AuditDir: String?
        var p14FixtureDir: String?
        var p15AuditDir: String?
        var p15FixtureDir: String?
        var p16AuditDir: String?
        var p16FixtureDir: String?
        var p17AuditDir: String?
        var p17FixtureDir: String?
        var p17IndexDir: String?
        var p20AuditDir: String?
        var p21AuditDir: String?
        var p23AuditDir: String?
        var p24AuditDir: String?
        let fdaDebugHooks = DebugHookConfig.parseFDADebugHooks(arguments: arguments, isDebugBuild: true)
        let updateDebugHooks = DebugHookConfig.parseUpdateDebugHooks(arguments: arguments, isDebugBuild: true)
        var snapshotWidth: Double = 1180
        var snapshotHeight: Double = 760

        var idx = 0
        while idx < arguments.count {
            let arg = arguments[idx]
            if (arg == "-MoleGUIPage" || arg == "--page"), idx + 1 < arguments.count {
                page = NavigationPage(rawValue: arguments[idx + 1].lowercased())
                idx += 2
                continue
            }
            if arg == "-MoleGUIAppearance", idx + 1 < arguments.count {
                appearance = AppAppearance(rawValue: arguments[idx + 1].lowercased())
                idx += 2
                continue
            }
            if arg == "-MoleGUIShowConfirm" {
                showConfirm = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIScreenshotPath", idx + 1 < arguments.count {
                screenshotPath = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIScreenshotDelay", idx + 1 < arguments.count {
                screenshotDelay = Double(arguments[idx + 1]) ?? 4.0
                idx += 2
                continue
            }
            if arg == "-MoleGUIConfirmTimeout", idx + 1 < arguments.count {
                idx += 2
                continue
            }
            if arg == "-MoleGUIInspectApp", idx + 1 < arguments.count {
                inspectAppTarget = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIUninstallTab", idx + 1 < arguments.count {
                let raw = arguments[idx + 1].lowercased()
                switch raw {
                case "applications", "apps": uninstallTab = .applications
                case "plugins": uninstallTab = .plugins
                case "widgets": uninstallTab = .widgets
                case "preferencepanes", "prefpanes": uninstallTab = .preferencePanes
                default: break
                }
                idx += 2
                continue
            }
            if arg == "-MoleGUISmartDeleteForceOn" {
                smartDeleteForceOn = true
                idx += 1
                continue
            }
            if arg == "-MoleGUISmartDeleteExtraWatchDir", idx + 1 < arguments.count {
                smartDeleteExtraWatchDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUIDebugAutoConfirmDummy" {
                debugAutoConfirmDummy = true
                idx += 1
                continue
            }
            if arg == "-MoleGUISmartDeletePanelSnapshotPath", idx + 1 < arguments.count {
                smartDeletePanelSnapshotPath = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIShowAdminConfirmFixture" {
                showAdminConfirmFixture = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIShowCleanResultFixture" {
                showCleanResultFixture = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIShowRemovedAppFixture" {
                showRemovedAppFixture = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIAutoTrashDummyUninstall" {
                autoTrashDummyUninstall = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIAutoUndoAfterDummyTrash" {
                autoUndoAfterDummyTrash = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIExpandClean" {
                expandClean = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIPartialSelection" {
                partialCleanSelection = true
                idx += 1
                continue
            }
            if arg == "-MoleGUICleanFixtureDir", idx + 1 < arguments.count {
                cleanFixtureDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUICleanAutoConfirmFixture" {
                cleanAutoConfirmFixture = true
                idx += 1
                continue
            }
            if arg == "-MoleGUICleanBatchScreenshotDir", idx + 1 < arguments.count {
                cleanBatchScreenshotDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUICleanProgressDelayMS", idx + 1 < arguments.count {
                idx += 2
                continue
            }
            if arg == "-MoleGUICleanProgressBatchDir", idx + 1 < arguments.count {
                cleanProgressBatchDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIShowMockMoleCleanProgress" {
                showMockMoleCleanProgress = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIForceReduceMotion" {
                forceReduceMotion = true
                idx += 1
                continue
            }
            if arg == "-MoleGUIP10LayoutAuditDir", idx + 1 < arguments.count {
                p10LayoutAuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP11TrafficAuditDir", idx + 1 < arguments.count {
                p11TrafficAuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP12AuditDir", idx + 1 < arguments.count {
                p12AnalyzeAuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP12FixtureDir", idx + 1 < arguments.count {
                p12AnalyzeFixtureDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUIP13AuditDir", idx + 1 < arguments.count {
                p13AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP13FixtureDir", idx + 1 < arguments.count {
                p13FixtureDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUIP14AuditDir", idx + 1 < arguments.count {
                p14AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP14FixtureDir", idx + 1 < arguments.count {
                p14FixtureDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUIP15AuditDir", idx + 1 < arguments.count {
                p15AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP15FixtureDir", idx + 1 < arguments.count {
                p15FixtureDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUIP16AuditDir", idx + 1 < arguments.count {
                p16AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP16FixtureDir", idx + 1 < arguments.count {
                p16FixtureDir = DebugHookConfig.validatedExtraWatchDirectory(arguments[idx + 1])
                idx += 2
                continue
            }
            if arg == "-MoleGUIP17AuditDir", idx + 1 < arguments.count {
                p17AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP17FixtureDir", idx + 1 < arguments.count {
                p17FixtureDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP17IndexDir", idx + 1 < arguments.count {
                p17IndexDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP20AuditDir", idx + 1 < arguments.count {
                p20AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP21AuditDir", idx + 1 < arguments.count {
                p21AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP23AuditDir", idx + 1 < arguments.count {
                p23AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUIP24AuditDir", idx + 1 < arguments.count {
                p24AuditDir = arguments[idx + 1]
                idx += 2
                continue
            }
            if arg == "-MoleGUISnapshotSize", idx + 2 < arguments.count {
                if let w = Double(arguments[idx + 1]), let h = Double(arguments[idx + 2]), w >= 800, h >= 500 {
                    snapshotWidth = w
                    snapshotHeight = h
                }
                idx += 3
                continue
            }
            idx += 1
        }
        return LaunchOptions(
            initialPage: page,
            forcedAppearance: appearance,
            showConfirmSheet: showConfirm,
            screenshotPath: screenshotPath,
            screenshotDelay: screenshotDelay,
            confirmTimeoutSeconds: confirmTimeout,
            inspectAppTarget: inspectAppTarget,
            uninstallTab: uninstallTab,
            smartDeleteForceOn: smartDeleteForceOn,
            smartDeleteExtraWatchDir: smartDeleteExtraWatchDir,
            debugAutoConfirmDummy: debugAutoConfirmDummy,
            smartDeletePanelSnapshotPath: smartDeletePanelSnapshotPath,
            showAdminConfirmFixture: showAdminConfirmFixture,
            showCleanResultFixture: showCleanResultFixture,
            showRemovedAppFixture: showRemovedAppFixture,
            autoTrashDummyUninstall: autoTrashDummyUninstall,
            autoUndoAfterDummyTrash: autoUndoAfterDummyTrash,
            expandClean: expandClean,
            partialCleanSelection: partialCleanSelection,
            cleanFixtureDir: cleanFixtureDir,
            cleanAutoConfirmFixture: cleanAutoConfirmFixture,
            cleanBatchScreenshotDir: cleanBatchScreenshotDir,
            cleanProgressDelayMS: cleanProgressDelayMS,
            cleanProgressBatchDir: cleanProgressBatchDir,
            showMockMoleCleanProgress: showMockMoleCleanProgress,
            forceReduceMotion: forceReduceMotion,
            p10LayoutAuditDir: p10LayoutAuditDir,
            p11TrafficAuditDir: p11TrafficAuditDir,
            p12AnalyzeAuditDir: p12AnalyzeAuditDir,
            p12AnalyzeFixtureDir: p12AnalyzeFixtureDir,
            p13AuditDir: p13AuditDir,
            p13FixtureDir: p13FixtureDir,
            p14AuditDir: p14AuditDir,
            p14FixtureDir: p14FixtureDir,
            p15AuditDir: p15AuditDir,
            p15FixtureDir: p15FixtureDir,
            p16AuditDir: p16AuditDir,
            p16FixtureDir: p16FixtureDir,
            p17AuditDir: p17AuditDir,
            p17FixtureDir: p17FixtureDir,
            p17IndexDir: p17IndexDir,
            p20AuditDir: p20AuditDir,
            p21AuditDir: p21AuditDir,
            p23AuditDir: p23AuditDir,
            p24AuditDir: p24AuditDir,
            fdaProbe: fdaDebugHooks.runProbe,
            fdaForcedStatus: fdaDebugHooks.forcedStatus,
            fdaForcedLastGrantedBuild: fdaDebugHooks.forcedLastGrantedBuild,
            updateFeedURLOverride: updateDebugHooks.feedURLOverride,
            checkForUpdatesOnLaunch: updateDebugHooks.checkForUpdatesOnLaunch,
            checkForUpdatesInBackgroundOnLaunch: updateDebugHooks.checkForUpdatesInBackgroundOnLaunch,
            snapshotWidth: snapshotWidth,
            snapshotHeight: snapshotHeight
        )
        #else
        return LaunchOptions(
            initialPage: nil,
            forcedAppearance: nil,
            showConfirmSheet: false,
            screenshotPath: nil,
            screenshotDelay: 4.0,
            confirmTimeoutSeconds: DebugHookConfig.defaultConfirmTimeoutSeconds,
            inspectAppTarget: nil,
            uninstallTab: nil,
            smartDeleteForceOn: false,
            smartDeleteExtraWatchDir: nil,
            debugAutoConfirmDummy: false,
            smartDeletePanelSnapshotPath: nil,
            showAdminConfirmFixture: false,
            showCleanResultFixture: false,
            showRemovedAppFixture: false,
            autoTrashDummyUninstall: false,
            autoUndoAfterDummyTrash: false,
            expandClean: false,
            partialCleanSelection: false,
            cleanFixtureDir: nil,
            cleanAutoConfirmFixture: false,
            cleanBatchScreenshotDir: nil,
            cleanProgressDelayMS: 0,
            cleanProgressBatchDir: nil,
            showMockMoleCleanProgress: false,
            forceReduceMotion: false,
            p10LayoutAuditDir: nil,
            p11TrafficAuditDir: nil,
            p12AnalyzeAuditDir: nil,
            p12AnalyzeFixtureDir: nil,
            p13AuditDir: nil,
            p13FixtureDir: nil,
            p14AuditDir: nil,
            p14FixtureDir: nil,
            p15AuditDir: nil,
            p15FixtureDir: nil,
            p16AuditDir: nil,
            p16FixtureDir: nil,
            p17AuditDir: nil,
            p17FixtureDir: nil,
            p17IndexDir: nil,
            p20AuditDir: nil,
            p21AuditDir: nil,
            p23AuditDir: nil,
            p24AuditDir: nil,
            fdaProbe: false,
            fdaForcedStatus: nil,
            fdaForcedLastGrantedBuild: nil,
            updateFeedURLOverride: nil,
            checkForUpdatesOnLaunch: false,
            checkForUpdatesInBackgroundOnLaunch: false,
            snapshotWidth: 1180,
            snapshotHeight: 760
        )
        #endif
    }

    var isAutomatedDebugRun: Bool {
        #if DEBUG
        return screenshotPath != nil
            || smartDeletePanelSnapshotPath != nil
            || showConfirmSheet
            || showAdminConfirmFixture
            || showCleanResultFixture
            || showRemovedAppFixture
            || autoTrashDummyUninstall
            || smartDeleteForceOn
            || debugAutoConfirmDummy
            || cleanFixtureDir != nil
            || cleanAutoConfirmFixture
            || cleanBatchScreenshotDir != nil
            || cleanProgressBatchDir != nil
            || showMockMoleCleanProgress
            || p10LayoutAuditDir != nil
            || p11TrafficAuditDir != nil
            || p12AnalyzeAuditDir != nil
            || p13AuditDir != nil
            || p14AuditDir != nil
            || p15AuditDir != nil
            || p16AuditDir != nil
            || p17AuditDir != nil
            || p20AuditDir != nil
            || p21AuditDir != nil
            || p23AuditDir != nil
            || p24AuditDir != nil
            || fdaProbe
            || fdaForcedStatus != nil
            || fdaForcedLastGrantedBuild != nil
        #else
        return false
        #endif
    }
}
