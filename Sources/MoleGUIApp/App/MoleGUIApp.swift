import AppKit
import ApplicationServices
import MoleCore
import SwiftUI

final class MoleAppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (@MainActor () -> Void)?
    var onOpenURLs: (@MainActor ([URL]) -> Void)?
    var shouldStayAliveWhenWindowsClosed: (@MainActor () -> Bool)?
    var onDidFinishLaunching: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        MoleProcessRegistry.shared.installTerminationHandlers()
        MainActor.assumeIsolated {
            onDidFinishLaunching?()
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            onOpenURLs?(urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        MainActor.assumeIsolated {
            !(shouldStayAliveWhenWindowsClosed?() ?? false)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            onTerminate?()
        }
        MoleProcessRegistry.shared.terminateAllSynchronously()
    }
}

private struct CheckForUpdatesCommandView: View {
    let updaterService: UpdaterService

    var body: some View {
        Button("检查更新…") {
            updaterService.checkForUpdates()
        }
        .disabled(!updaterService.canCheckForUpdates)
    }
}

@main
struct MoleGUIApp: App {
    @NSApplicationDelegateAdaptor(MoleAppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("Mole 清理") {
            MainWindowView(appState: appState)
                .preferredColorScheme(appState.appearance.colorScheme)
                .environment(\.moleForceReduceMotion, appState.launchOptions.forceReduceMotion)
                .frame(minWidth: 1000, minHeight: 660)
                .task {
                    await startAppLifecycleIfNeeded()
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(after: .appInfo) {
                CheckForUpdatesCommandView(updaterService: appState.updaterService)
            }
            CommandGroup(replacing: .newItem) {}
        }

        MenuBarExtra(
            "MoleGUI SmartDelete",
            systemImage: "sparkles",
            isInserted: .constant(appState.smartDeleteEnabled && !appState.launchOptions.isAutomatedDebugRun)
        ) {
            Text(appState.smartDeleteWatchMode.isActive ? "SmartDelete 已开启" : "SmartDelete 启动中…")
            if appState.smartDeleteTrashAccessDenied {
                Text("模式：应用目录快照监听（无 FDA 降级）")
            }
            Divider()
            Button("打开 MoleGUI") {
                NSApp.activate(ignoringOtherApps: true)
                if let win = NSApp.windows.first(where: { !($0 is NSPanel) }) {
                    win.makeKeyAndOrderFront(nil)
                } else {
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            Button("暂停监听") {
                appState.smartDeleteEnabled = false
            }
            Divider()
            Button("退出") {
                appState.cancelAllTasks()
                NSApp.terminate(nil)
            }
        }
    }

    init() {
        CleanScanTimingLogger.shared.record(event: "app_launch")
        // Clamp any restored sidebar width before the window is materialized.
        SidebarColumnMetrics.sanitizePersistedFrames()
        #if DEBUG
        let state = _appState.wrappedValue
        if state.launchOptions.cleanProgressBatchDir != nil
            || state.launchOptions.cleanBatchScreenshotDir != nil
            || state.launchOptions.p10LayoutAuditDir != nil
            || state.launchOptions.p11TrafficAuditDir != nil
            || state.launchOptions.p12AnalyzeAuditDir != nil
            || state.launchOptions.p13AuditDir != nil
            || state.launchOptions.p14AuditDir != nil
            || state.launchOptions.p15AuditDir != nil
            || state.launchOptions.p16AuditDir != nil
            || state.launchOptions.p17AuditDir != nil
            || state.launchOptions.p20AuditDir != nil
            || state.launchOptions.p21AuditDir != nil
            || state.launchOptions.p23AuditDir != nil
            || state.launchOptions.p24AuditDir != nil
            || state.launchOptions.fdaProbe
            || state.launchOptions.screenshotPath != nil {
            let delegate = _appDelegate.wrappedValue
            delegate.onDidFinishLaunching = {
                Task { @MainActor in
                    await runDebugBootstrapAndSnapshots(appState: state, appDelegate: delegate)
                }
            }
        }
        #endif
    }

    @MainActor
    private func startAppLifecycleIfNeeded() async {
        await runDebugBootstrapAndSnapshots(appState: appState, appDelegate: appDelegate)
    }
}

@MainActor
private var didStartMoleGUILifecycle = false

@MainActor
private func runDebugBootstrapAndSnapshots(appState: AppState, appDelegate: MoleAppDelegate) async {
    guard !didStartMoleGUILifecycle else { return }
    didStartMoleGUILifecycle = true

    appDelegate.onTerminate = { [weak appState] in
        appState?.cancelAllTasks()
    }
    appDelegate.onOpenURLs = { [weak appState] urls in
        appState?.handleExternalDroppedURLs(urls)
    }
    appDelegate.shouldStayAliveWhenWindowsClosed = { [weak appState] in
        appState?.smartDeleteEnabled ?? false
    }

    #if DEBUG
    if appState.launchOptions.fdaProbe {
        await runDebugFDAProbeAndExit(appState: appState)
        return
    }
    #endif

    await appState.bootstrap()

    #if DEBUG
    if let p24Dir = appState.launchOptions.p24AuditDir {
        await runP24SafeBeforeVerifyAudit(toDirectory: p24Dir, appState: appState)
    } else if let p23Dir = appState.launchOptions.p23AuditDir {
        await runP23FastScannerAudit(toDirectory: p23Dir, appState: appState)
    } else if let p21Dir = appState.launchOptions.p21AuditDir {
        await runP21FullDiskAccessAudit(toDirectory: p21Dir, appState: appState)
    } else if let p20Dir = appState.launchOptions.p20AuditDir {
        await runP20BundledOnlyAudit(toDirectory: p20Dir, appState: appState)
    } else if let p17Dir = appState.launchOptions.p17AuditDir,
       let fixtureDir = appState.launchOptions.p17FixtureDir,
       let indexDir = appState.launchOptions.p17IndexDir {
        await runP17DiskIndexAudit(
            toDirectory: p17Dir,
            fixtureDir: fixtureDir,
            indexDir: indexDir,
            appState: appState
        )
    } else if let p16Dir = appState.launchOptions.p16AuditDir,
       let fixtureDir = appState.launchOptions.p16FixtureDir {
        await runP16ClassificationAudit(toDirectory: p16Dir, fixtureDir: fixtureDir, appState: appState)
    } else if let p15Dir = appState.launchOptions.p15AuditDir,
       let fixtureDir = appState.launchOptions.p15FixtureDir {
        await runP15NavigationPolishAudit(toDirectory: p15Dir, fixtureDir: fixtureDir, appState: appState)
    } else if let p14Dir = appState.launchOptions.p14AuditDir,
       let fixtureDir = appState.launchOptions.p14FixtureDir {
        await runP14NativeScannerAudit(toDirectory: p14Dir, fixtureDir: fixtureDir, appState: appState)
    } else if let p13Dir = appState.launchOptions.p13AuditDir,
       let fixtureDir = appState.launchOptions.p13FixtureDir {
        await runP13DestructiveConfirmAudit(toDirectory: p13Dir, fixtureDir: fixtureDir, appState: appState)
    } else if let p12Dir = appState.launchOptions.p12AnalyzeAuditDir,
       let fixtureDir = appState.launchOptions.p12AnalyzeFixtureDir {
        await runP12AnalyzeMarkAudit(toDirectory: p12Dir, fixtureDir: fixtureDir, appState: appState)
    } else if let p11Dir = appState.launchOptions.p11TrafficAuditDir {
        await runP11TrafficLightsAudit(toDirectory: p11Dir, appState: appState)
    } else if let p10Dir = appState.launchOptions.p10LayoutAuditDir {
        await runP10LiveLayoutAudit(toDirectory: p10Dir, appState: appState)
    } else if let p8Dir = appState.launchOptions.cleanProgressBatchDir {
        await captureCleanProgressBatchSnapshots(toDirectory: p8Dir, appState: appState)
    } else if let batchDir = appState.launchOptions.cleanBatchScreenshotDir {
        await captureCleanSelectBatchSnapshots(toDirectory: batchDir, appState: appState)
    } else if let outputPath = appState.launchOptions.screenshotPath {
        await captureDebugWindowSnapshot(
            to: outputPath,
            delay: appState.launchOptions.screenshotDelay,
            appState: appState
        )
    }
    #endif
}

#if DEBUG
@MainActor
private func dumpLiveWindowGeometry(label: String, window: NSWindow?) -> String {
    var lines: [String] = ["=== \(label) ==="]
    guard let window else {
        lines.append("NO WINDOW")
        return lines.joined(separator: "\n")
    }
    lines.append("window.frame=\(NSStringFromRect(window.frame)) contentLayoutRect=\(NSStringFromRect(window.contentLayoutRect)) styleMask=\(window.styleMask.rawValue) titleVis=\(window.titleVisibility.rawValue) toolbarVis=\(window.toolbar?.isVisible ?? false)")
    if let content = window.contentView {
        lines.append("contentView.frame=\(NSStringFromRect(content.frame)) bounds=\(NSStringFromRect(content.bounds)) safeArea=\(content.safeAreaInsets) additionalSafeArea=\(content.additionalSafeAreaInsets) isFlipped=\(content.isFlipped)")
        func walk(_ v: NSView, depth: Int) {
            let cls = String(describing: type(of: v))
            let indent = String(repeating: "  ", count: min(depth, 10))
            let interesting = v is NSSplitView || v is NSScrollView || v is NSClipView || cls.contains("Hosting") || cls.contains("Split") || cls.contains("Scroll") || depth <= 4
            if interesting {
                var extra = ""
                if let sv = v as? NSScrollView {
                    let docFrame = sv.documentView?.frame ?? .zero
                    extra = " docVis=\(NSStringFromRect(sv.documentVisibleRect)) docFrame=\(NSStringFromRect(docFrame)) contentInsets=\(sv.contentInsets) scrollerInsets=\(sv.scrollerInsets)"
                } else if let cv = v as? NSClipView {
                    extra = " bounds=\(NSStringFromRect(cv.bounds)) docRect=\(NSStringFromRect(cv.documentRect)) docVis=\(NSStringFromRect(cv.documentVisibleRect))"
                }
                lines.append("\(indent)\(cls) frame=\(NSStringFromRect(v.frame)) safe=\(v.safeAreaInsets) flipped=\(v.isFlipped)\(extra)")
            }
            for child in v.subviews {
                walk(child, depth: depth + 1)
            }
        }
        walk(content, depth: 0)
    }
    return lines.joined(separator: "\n")
}

@MainActor
private func checkLiveWindowInvariants(label: String, window: NSWindow?) -> [String] {
    var violations: [String] = []
    guard let window, let content = window.contentView else {
        return ["[\(label)] Missing NSWindow or contentView"]
    }
    if !window.styleMask.contains(.titled) {
        violations.append("[\(label)] styleMask missing .titled")
    }
    if !window.styleMask.contains(.closable) {
        violations.append("[\(label)] styleMask missing .closable")
    }
    if !window.styleMask.contains(.miniaturizable) {
        violations.append("[\(label)] styleMask missing .miniaturizable")
    }
    if !window.styleMask.contains(.resizable) {
        violations.append("[\(label)] styleMask missing .resizable")
    }
    if window.titleVisibility != .hidden {
        violations.append("[\(label)] titleVisibility != .hidden (\(window.titleVisibility.rawValue))")
    }
    if !window.titlebarAppearsTransparent {
        violations.append("[\(label)] titlebarAppearsTransparent == false")
    }
    if window.toolbar?.isVisible == true {
        violations.append("[\(label)] toolbar.isVisible == true")
    }

    // Stage p11: live traffic-light visibility, geometry, and non-occlusion hit-test invariants
    let themeFrame = content.superview
    let titlebarMinY = window.contentLayoutRect.maxY
    let titlebarHeight = window.frame.height - titlebarMinY
    if titlebarHeight < 20 {
        violations.append("[\(label)] Titlebar height too small: \(titlebarHeight) (frame.h=\(window.frame.height), contentLayoutRect.maxY=\(titlebarMinY))")
    }
    let standardButtons: [(String, NSWindow.ButtonType)] = [
        ("close", .closeButton),
        ("miniaturize", .miniaturizeButton),
        ("zoom", .zoomButton),
    ]
    for (btnName, btnType) in standardButtons {
        guard let btn = window.standardWindowButton(btnType) else {
            violations.append("[\(label)] standardWindowButton(\(btnName)) is nil")
            continue
        }
        if btn.isHidden {
            violations.append("[\(label)] \(btnName) button isHidden == true")
        }
        if btn.isHiddenOrHasHiddenAncestor {
            violations.append("[\(label)] \(btnName) button isHiddenOrHasHiddenAncestor == true")
        }
        if btn.alphaValue <= 0.9 {
            violations.append("[\(label)] \(btnName) button alphaValue == \(btn.alphaValue)")
        }
        var ancestor = btn.superview
        while let view = ancestor, view !== themeFrame {
            if view.isHidden {
                violations.append("[\(label)] \(btnName) ancestor \(type(of: view)) isHidden == true")
            }
            if view.alphaValue <= 0.9 {
                violations.append("[\(label)] \(btnName) ancestor \(type(of: view)) alphaValue == \(view.alphaValue)")
            }
            ancestor = view.superview
        }
        if !btn.isEnabled && !(btnType == .closeButton && !window.sheets.isEmpty) {
            violations.append("[\(label)] \(btnName) button isEnabled == false")
        }
        let winRect = btn.convert(btn.bounds, to: nil)
        if winRect.width < 10 || winRect.height < 10 {
            violations.append("[\(label)] \(btnName) button degenerate size: \(NSStringFromRect(winRect))")
        }
        if winRect.minX < 0 || winRect.maxX > 120 {
            violations.append("[\(label)] \(btnName) button x outside top-left region: \(NSStringFromRect(winRect))")
        }
        if winRect.minY < titlebarMinY - 2.0 || winRect.maxY > window.frame.height + 1.0 {
            violations.append("[\(label)] \(btnName) button y outside titlebar strip [\(titlebarMinY), \(window.frame.height)]: \(NSStringFromRect(winRect))")
        }
        if let tf = themeFrame {
            let centerInWin = NSPoint(x: winRect.midX, y: winRect.midY)
            let centerInTF = tf.convert(centerInWin, from: nil)
            let hit = tf.hitTest(centerInTF)
            let hitReachesButton = hit.map { $0 === btn || $0.isDescendant(of: btn) } ?? false
            if !hitReachesButton {
                let hitDesc = hit.map { String(describing: type(of: $0)) } ?? "nil"
                violations.append("[\(label)] \(btnName) button occluded at center \(NSStringFromPoint(centerInWin)): themeFrame.hitTest returned \(hitDesc)")
            }
        } else {
            violations.append("[\(label)] Missing NSThemeFrame (contentView.superview == nil)")
        }
    }

    let expectedHeight = content.frame.height
    func walk(_ view: NSView) {
        let cls = String(describing: type(of: view))
        if cls.contains("NavigationSplitRepresentable") {
            if abs(view.frame.origin.y) > 0.5 {
                violations.append("[\(label)] NavigationSplitRepresentable y shifted: \(view.frame.origin.y)")
            }
            if abs(view.frame.height - expectedHeight) > 0.5 {
                violations.append("[\(label)] NavigationSplitRepresentable height mismatch: \(view.frame.height) vs \(expectedHeight)")
            }
        }
        if let split = view as? NSSplitView, split.subviews.count >= 2 {
            let sidebar = split.arrangedSubviews.first ?? split.subviews[0]
            if sidebar.frame.width < CGFloat(SidebarColumnMetrics.minWidth) - 1.0
                || sidebar.frame.width > CGFloat(SidebarColumnMetrics.maxWidth) + 1.0 {
                violations.append("[\(label)] Sidebar width out of bounds: \(sidebar.frame.width)")
            }
        }
        for child in view.subviews {
            walk(child)
        }
    }
    walk(content)
    return violations
}

@MainActor
private func scrollLiveInspectorDownForTest(in window: NSWindow?) {
    guard let content = window?.contentView else { return }
    var largestRightScroll: NSScrollView?
    func walk(_ view: NSView) {
        if let sv = view as? NSScrollView, sv.frame.width >= 420 {
            largestRightScroll = sv
        }
        for child in view.subviews { walk(child) }
    }
    walk(content)
    if let sv = largestRightScroll, let doc = sv.documentView {
        let maxY = max(0, doc.frame.height - sv.contentView.bounds.height)
        if maxY > 10 {
            sv.contentView.scroll(to: NSPoint(x: 0, y: min(160, maxY)))
            sv.reflectScrolledClipView(sv.contentView)
        }
    }
}

@MainActor
private func rightPanelScrollOriginsY(in window: NSWindow?) -> [CGFloat] {
    guard let content = window?.contentView else { return [] }
    var origins: [CGFloat] = []
    func walk(_ view: NSView) {
        if let sv = view as? NSScrollView, sv.frame.width >= 420 {
            origins.append(sv.documentVisibleRect.origin.y)
        }
        for child in view.subviews { walk(child) }
    }
    walk(content)
    return origins
}

@MainActor
private func runP10LiveLayoutAudit(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)
    var reportSections: [String] = []
    var allViolations: [String] = []

    // Wait for the real NSWindow to appear
    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
    }

    func record(_ label: String) {
        reportSections.append(dumpLiveWindowGeometry(label: label, window: window))
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
    }

    // Wait for uninstall list to load
    let listDeadline = Date().addingTimeInterval(15.0)
    while appState.uninstallStore.isLoading && Date() < listDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    try? await Task.sleep(for: .milliseconds(350))

    // 1. Idle state (1180x760)
    record("1_IDLE_1180x760")
    renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_idle_dark.png").path)

    // 2. Select Dummy P10 fixture
    if let target = appState.launchOptions.inspectAppTarget, target.hasPrefix("/") {
        _ = await appState.uninstallStore.handleDroppedURLs([URL(fileURLWithPath: target)])
        let scanDeadline = Date().addingTimeInterval(15.0)
        while (appState.uninstallStore.isScanningRelated || appState.uninstallStore.scanReport == nil) && Date() < scanDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(350))
        record("2_SELECTED_1180x760")
        renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_selected_dark.png").path)

        // Scroll right inspector down before trashing to prove scroll resets on state transition
        scrollLiveInspectorDownForTest(in: window)
        try? await Task.sleep(for: .milliseconds(120))

        // 3. Sheet open -> close -> dummy trash -> progress stage -> result card
        if let req = appState.uninstallStore.buildTrashConfirmationRequest() {
            let paths = appState.uninstallStore.selectedFiles.map(\.path)
            if DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: paths) {
                appState.requestConfirmation(req) {}
                try? await Task.sleep(for: .milliseconds(350))
                record("3_SHEET_OPEN_1180x760")

                appState.pendingConfirmation = nil
                appState.uninstallStore.executeConfirmedTrashRemoval()
                try? await Task.sleep(for: .milliseconds(250))
                record("4_PROGRESS_STAGE_1180x760")

                let trashDeadline = Date().addingTimeInterval(15.0)
                while (appState.uninstallStore.isTrashing || appState.uninstallStore.postTrashState == nil) && Date() < trashDeadline {
                    try? await Task.sleep(for: .milliseconds(100))
                }
                try? await Task.sleep(for: .milliseconds(450))
                record("5_POST_TRASH_RESULT_1180x760")
                let resultOrigins = rightPanelScrollOriginsY(in: window)
                if resultOrigins.contains(where: { abs($0) > 1.0 }) {
                    allViolations.append("[5_POST_TRASH_RESULT] Right panel scroll not at top: \(resultOrigins)")
                }

                renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_result_dark.png").path)
                renderDebugSnapshot(appState: appState, colorScheme: .light, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_result_light.png").path)

                // Check shorter window size (1100x640) on post-trash result card
                if let window {
                    window.setContentSize(NSSize(width: 1100, height: 640))
                    try? await Task.sleep(for: .milliseconds(300))
                    record("5B_POST_TRASH_RESULT_1100x640")
                }
                renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1100, height: 640, to: shotsDir.appendingPathComponent("p10_uninstall_result_short_dark.png").path)
                if let window {
                    window.setContentSize(NSSize(width: 1180, height: 760))
                    try? await Task.sleep(for: .milliseconds(250))
                }

                // Record exact resulting Trash URLs for guaranteed safe cleanup
                if let records = appState.uninstallStore.postTrashState?.result.trashedRecords {
                    let pathsText = records.compactMap(\.trashPath).joined(separator: "\n")
                    try? pathsText.write(to: dirURL.appendingPathComponent(".trashed-paths.txt"), atomically: true, encoding: .utf8)
                }

                // 6. Undo (restores only dummy fixture) -> verify restored selection & layout
                _ = await appState.uninstallStore.undoLastTrash()
                let undoScanDeadline = Date().addingTimeInterval(15.0)
                while (appState.uninstallStore.isScanningRelated || appState.uninstallStore.scanReport == nil) && Date() < undoScanDeadline {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                try? await Task.sleep(for: .milliseconds(350))
                record("6_AFTER_UNDO_1180x760")
                renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_undo_dark.png").path)
            }
        }
    }

    // 7. Missing-bundle 「已移除」 state (nonexistent dummy path)
    let missingPath = (NSHomeDirectory() as NSString).appendingPathComponent("Scratch/molegui-p10-fixture/Dummy P10 Missing.app")
    let ghostApp = InstalledApp(
        name: "Dummy P10",
        bundleIdentifier: "com.wszf.dummy.molegui-p10",
        path: missingPath,
        sizeBytes: 36_000,
        source: "拖拽导入"
    )
    appState.uninstallStore.inspectedApp = ghostApp
    appState.uninstallStore.rescanInspectedApp()
    let removedDeadline = Date().addingTimeInterval(8.0)
    while appState.uninstallStore.missingAppNotice == nil && Date() < removedDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(300))
    record("7_REMOVED_STATE_1180x760")
    renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_removed_dark.png").path)

    // 8. Protected plugin (NPClientBinding, read-only) at both 1180x760 and 1100x640
    appState.uninstallStore.activeTab = .plugins
    appState.uninstallStore.loadItems(for: .plugins, force: true)
    let pluginListDeadline = Date().addingTimeInterval(12.0)
    while appState.uninstallStore.isLoading && Date() < pluginListDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    if let protectedItem = appState.uninstallStore.currentTabItems.first(where: { $0.name.localizedCaseInsensitiveContains("NPClientBinding") })
        ?? appState.uninstallStore.currentTabItems.first(where: { $0.isSystemOrProtected }) {
        appState.uninstallStore.inspectApp(protectedItem)
        let pScanDeadline = Date().addingTimeInterval(12.0)
        while (appState.uninstallStore.isScanningRelated || appState.uninstallStore.scanReport == nil) && Date() < pScanDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(350))
        record("8_PROTECTED_PLUGIN_1180x760")
        renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_uninstall_protected_dark.png").path)

        if let window {
            window.setContentSize(NSSize(width: 1100, height: 640))
            try? await Task.sleep(for: .milliseconds(250))
            record("8B_PROTECTED_PLUGIN_1100x640")
            window.setContentSize(NSSize(width: 1180, height: 760))
        }
    }

    // 9. Clean synthetic result state (zero real mo clean!)
    appState.selectedPage = .clean
    try? await Task.sleep(for: .milliseconds(150))
    appState.cleanStore.cancel()
    appState.presentSyntheticCleanResultFixtureForDebug()
    try? await Task.sleep(for: .milliseconds(350))
    record("9_CLEAN_RESULT_1180x760")
    renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_clean_result_dark.png").path)

    // 10. Purge synthetic result state (zero real mo purge!)
    appState.selectedPage = .purge
    try? await Task.sleep(for: .milliseconds(150))
    appState.purgeStore.cancel()
    appState.presentSyntheticPurgeResultFixtureForDebug()
    try? await Task.sleep(for: .milliseconds(350))
    record("10_PURGE_RESULT_1180x760")
    renderDebugSnapshot(appState: appState, colorScheme: .dark, width: 1180, height: 760, to: shotsDir.appendingPathComponent("p10_purge_result_dark.png").path)

    let summary = allViolations.isEmpty
        ? "LAYOUT_INVARIANTS_PASSED (0 violations across all states and window sizes)"
        : "LAYOUT_INVARIANTS_FAILED (\(allViolations.count) violations):\n" + allViolations.joined(separator: "\n")
    let fullLog = summary + "\n\n" + reportSections.joined(separator: "\n\n") + "\n"
    try? fullLog.write(to: dirURL.appendingPathComponent("layout-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

@MainActor
private func describeStyleMask(_ mask: NSWindow.StyleMask) -> String {
    if mask == .borderless {
        return "0x0 [borderless]"
    }
    var flags: [String] = []
    if mask.contains(.titled) { flags.append("titled") }
    if mask.contains(.closable) { flags.append("closable") }
    if mask.contains(.miniaturizable) { flags.append("miniaturizable") }
    if mask.contains(.resizable) { flags.append("resizable") }
    if mask.contains(.unifiedTitleAndToolbar) { flags.append("unifiedTitleAndToolbar") }
    if mask.contains(.fullScreen) { flags.append("fullScreen") }
    if mask.contains(.fullSizeContentView) { flags.append("fullSizeContentView") }
    if mask.contains(.utilityWindow) { flags.append("utilityWindow") }
    if mask.contains(.docModalWindow) { flags.append("docModalWindow") }
    if mask.contains(.nonactivatingPanel) { flags.append("nonactivatingPanel") }
    if mask.contains(.hudWindow) { flags.append("hudWindow") }
    return "0x\(String(mask.rawValue, radix: 16)) [\(flags.joined(separator: ", "))]"
}

@MainActor
private func dumpTrafficLightDiagnostics(label: String, window: NSWindow?) -> String {
    var lines: [String] = ["=== TRAFFIC_LIGHT_DIAG: \(label) ==="]
    guard let window else {
        lines.append("NO WINDOW")
        return lines.joined(separator: "\n")
    }
    lines.append("window.class=\(String(describing: type(of: window)))")
    lines.append("styleMask=\(describeStyleMask(window.styleMask))")
    lines.append("titleVisibility=\(window.titleVisibility.rawValue) titlebarAppearsTransparent=\(window.titlebarAppearsTransparent) titlebarSeparatorStyle=\(window.titlebarSeparatorStyle.rawValue)")
    lines.append("toolbar=\(String(describing: window.toolbar)) toolbar.isVisible=\(window.toolbar?.isVisible ?? false) toolbarStyle=\(window.toolbarStyle.rawValue)")
    lines.append("frame=\(NSStringFromRect(window.frame)) contentLayoutRect=\(NSStringFromRect(window.contentLayoutRect))")
    if let content = window.contentView {
        lines.append("contentView.class=\(String(describing: type(of: content))) frame=\(NSStringFromRect(content.frame)) safeArea=\(content.safeAreaInsets) additionalSafeArea=\(content.additionalSafeAreaInsets)")
    }

    let themeFrame = window.contentView?.superview
    lines.append("themeFrame=\(themeFrame.map { "\(String(describing: type(of: $0))) frame=\(NSStringFromRect($0.frame)) isFlipped=\($0.isFlipped)" } ?? "nil")")

    let buttons: [(String, NSWindow.ButtonType)] = [
        ("close", .closeButton),
        ("miniaturize", .miniaturizeButton),
        ("zoom", .zoomButton),
    ]
    for (name, btnType) in buttons {
        if let btn = window.standardWindowButton(btnType) {
            let winRect = btn.convert(btn.bounds, to: nil)
            let screenRect = window.convertToScreen(winRect)
            let centerInWin = NSPoint(x: winRect.midX, y: winRect.midY)
            var chain: [String] = []
            var cur: NSView? = btn
            while let v = cur {
                let vWinRect = v.convert(v.bounds, to: nil)
                chain.append("\(String(describing: type(of: v)))(hidden=\(v.isHidden),alpha=\(String(format: "%.2f", v.alphaValue)),z=\(v.layer?.zPosition ?? 0),winFrame=\(NSStringFromRect(vWinRect)))")
                cur = v.superview
            }
            let themeHit: String
            if let tf = themeFrame {
                let ptInTF = tf.convert(centerInWin, from: nil)
                let hit = tf.hitTest(ptInTF)
                themeHit = hit.map { "\(String(describing: type(of: $0))) (isBtn=\($0 === btn), isDescendant=\($0.isDescendant(of: btn)), winFrame=\(NSStringFromRect($0.convert($0.bounds, to: nil))))" } ?? "nil"
            } else {
                themeHit = "no-themeFrame"
            }
            let contentHit: String
            if let cv = window.contentView {
                let ptInCV = cv.convert(centerInWin, from: nil)
                let hit = cv.hitTest(ptInCV)
                contentHit = hit.map { "\(String(describing: type(of: $0))) winFrame=\(NSStringFromRect($0.convert($0.bounds, to: nil)))" } ?? "nil"
            } else {
                contentHit = "no-contentView"
            }
            lines.append("BTN[\(name)]: exists=true isHidden=\(btn.isHidden) isHiddenOrAncestor=\(btn.isHiddenOrHasHiddenAncestor) alpha=\(btn.alphaValue) isEnabled=\(btn.isEnabled) frame=\(NSStringFromRect(btn.frame)) winRect=\(NSStringFromRect(winRect)) screenRect=\(NSStringFromRect(screenRect))")
            lines.append("  superviewChain: \(chain.joined(separator: " -> "))")
            lines.append("  themeFrame.hitTest(center): \(themeHit)")
            lines.append("  contentView.hitTest(center): \(contentHit)")
        } else {
            lines.append("BTN[\(name)]: NIL (does not exist!)")
        }
    }

    // Dump direct subviews of themeFrame in z-order (front is last)
    if let tf = themeFrame {
        lines.append("themeFrame direct subviews (back -> front, count=\(tf.subviews.count)):")
        for (i, sub) in tf.subviews.enumerated() {
            let winRect = sub.convert(sub.bounds, to: nil)
            lines.append("  [\(i)] \(String(describing: type(of: sub))) hidden=\(sub.isHidden) alpha=\(sub.alphaValue) z=\(sub.layer?.zPosition ?? 0) clips=\(sub.clipsToBounds) winFrame=\(NSStringFromRect(winRect))")
            for (j, child) in sub.subviews.enumerated() {
                let cWin = child.convert(child.bounds, to: nil)
                lines.append("      [\(i).\(j)] \(String(describing: type(of: child))) hidden=\(child.isHidden) alpha=\(child.alphaValue) z=\(child.layer?.zPosition ?? 0) winFrame=\(NSStringFromRect(cWin))")
            }
        }
    }

    // Dump in-process AX tree attributes for the window
    let appAX = AXUIElementCreateApplication(getpid())
    var windowsRef: CFTypeRef?
    let axStatus = AXUIElementCopyAttributeValue(appAX, kAXWindowsAttribute as CFString, &windowsRef)
    lines.append("AX kAXWindowsAttribute status=\(axStatus.rawValue)")
    if axStatus == .success, let axWindows = windowsRef as? [AXUIElement], let axWin = axWindows.first {
        for attr in [kAXCloseButtonAttribute, kAXMinimizeButtonAttribute, kAXZoomButtonAttribute, kAXFullScreenButtonAttribute, kAXToolbarButtonAttribute] {
            var btnRef: CFTypeRef?
            let st = AXUIElementCopyAttributeValue(axWin, attr as CFString, &btnRef)
            if st == .success, let el = btnRef {
                let axEl = el as! AXUIElement
                var posRef: CFTypeRef?
                var sizeRef: CFTypeRef?
                var enabledRef: CFTypeRef?
                AXUIElementCopyAttributeValue(axEl, kAXPositionAttribute as CFString, &posRef)
                AXUIElementCopyAttributeValue(axEl, kAXSizeAttribute as CFString, &sizeRef)
                AXUIElementCopyAttributeValue(axEl, kAXEnabledAttribute as CFString, &enabledRef)
                var pt = CGPoint.zero
                var sz = CGSize.zero
                if let p = posRef { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
                if let s = sizeRef { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
                lines.append("  AX[\(attr)]: exists pos=\(NSStringFromPoint(pt)) size=\(NSStringFromSize(sz)) enabled=\(String(describing: enabledRef))")
            } else {
                lines.append("  AX[\(attr)]: missing/err=\(st.rawValue)")
            }
        }
    }

    return lines.joined(separator: "\n")
}

@MainActor
private func captureLiveThemeFramePNG(window: NSWindow, to path: String) -> Bool {
    guard let targetView = window.contentView?.superview ?? window.contentView else { return false }
    targetView.layoutSubtreeIfNeeded()
    let bounds = targetView.bounds
    guard bounds.width > 0, bounds.height > 0,
          let rep = targetView.bitmapImageRepForCachingDisplay(in: bounds) else {
        return false
    }
    targetView.cacheDisplay(in: bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { return false }
    let url = URL(fileURLWithPath: path)
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    do {
        try png.write(to: url)
        return true
    } catch {
        return false
    }
}

@MainActor
private func runP11TrafficLightsAudit(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var sections: [String] = []
    var allViolations: [String] = []

    func check(_ label: String, includeDiag: Bool = false) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        if includeDiag || !v.isEmpty {
            sections.append(dumpTrafficLightDiagnostics(label: label, window: window))
        } else {
            sections.append("=== \(label): OK (0 violations) ===")
        }
    }

    // 1. Overview (dark) — wait briefly for status snapshot so the disk ring is populated
    appState.selectedPage = .overview
    let statusDeadline = Date().addingTimeInterval(6.0)
    while appState.statusStore.snapshot == nil && Date() < statusDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    try? await Task.sleep(for: .milliseconds(450))
    check("PAGE_OVERVIEW_DARK_1180x760", includeDiag: true)
    if let window {
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p11_traffic_overview_dark.png").path)
    }

    // Light mode check on overview
    appState.appearance = .light
    try? await Task.sleep(for: .milliseconds(350))
    check("PAGE_OVERVIEW_LIGHT_1180x760")
    if let window {
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p11_traffic_overview_light.png").path)
    }
    appState.appearance = .dark
    try? await Task.sleep(for: .milliseconds(250))

    // 2. Uninstall (idle -> selected real app read-only -> protected plugin -> removed state -> 1100x640)
    appState.selectedPage = .uninstall
    appState.uninstallStore.loadItemsIfNeeded(for: .applications)
    let listDeadline = Date().addingTimeInterval(15.0)
    while (appState.uninstallStore.isLoading || appState.uninstallStore.apps.isEmpty) && Date() < listDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    try? await Task.sleep(for: .milliseconds(350))
    check("UNINSTALL_IDLE_DARK_1180x760", includeDiag: true)

    if let sampleApp = appState.uninstallStore.apps.first(where: { !$0.isSystemOrProtected }) ?? appState.uninstallStore.apps.first {
        appState.uninstallStore.inspectApp(sampleApp)
        let scanDeadline = Date().addingTimeInterval(12.0)
        while (appState.uninstallStore.isScanningRelated || appState.uninstallStore.scanReport == nil) && Date() < scanDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(350))
        check("UNINSTALL_SELECTED_DARK_1180x760")
        if let window {
            _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p11_traffic_uninstall_dark.png").path)
        }
    }

    // Protected plugin (p6/p10 regression target: NPClientBinding)
    appState.uninstallStore.activeTab = .plugins
    appState.uninstallStore.loadItems(for: .plugins, force: true)
    let pluginDeadline = Date().addingTimeInterval(12.0)
    while appState.uninstallStore.isLoading && Date() < pluginDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    if let protectedItem = appState.uninstallStore.currentTabItems.first(where: { $0.name.localizedCaseInsensitiveContains("NPClientBinding") })
        ?? appState.uninstallStore.currentTabItems.first(where: { $0.isSystemOrProtected }) {
        appState.uninstallStore.inspectApp(protectedItem)
        let pScanDeadline = Date().addingTimeInterval(12.0)
        while (appState.uninstallStore.isScanningRelated || appState.uninstallStore.scanReport == nil) && Date() < pScanDeadline {
            try? await Task.sleep(for: .milliseconds(150))
        }
        try? await Task.sleep(for: .milliseconds(350))
        check("UNINSTALL_PROTECTED_DARK_1180x760", includeDiag: true)
        if let window {
            _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p11_traffic_uninstall_protected_dark.png").path)
            window.setContentSize(NSSize(width: 1100, height: 640))
            try? await Task.sleep(for: .milliseconds(300))
            check("UNINSTALL_PROTECTED_DARK_1100x640")
            window.setContentSize(NSSize(width: 1180, height: 760))
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    // Removed/missing app state (nonexistent path, read-only)
    let missingPath = (NSHomeDirectory() as NSString).appendingPathComponent("Scratch/molegui-p11-nonexistent/Dummy Missing.app")
    let ghostApp = InstalledApp(
        name: "Dummy Missing",
        bundleIdentifier: "com.wszf.dummy.molegui-p11-missing",
        path: missingPath,
        sizeBytes: 36_000,
        source: "拖拽导入"
    )
    appState.uninstallStore.inspectedApp = ghostApp
    appState.uninstallStore.rescanInspectedApp()
    try? await Task.sleep(for: .milliseconds(350))
    check("UNINSTALL_REMOVED_DARK_1180x760")

    // 3. Remaining 8 pages (cancel long scans right after switching so audit is fast & read-only)
    let remainingPages: [NavigationPage] = [.clean, .analyze, .purge, .installer, .optimize, .status, .history, .settings]
    for page in remainingPages {
        appState.selectedPage = page
        try? await Task.sleep(for: .milliseconds(300))
        check("PAGE_\(page.rawValue.uppercased())_DARK_1180x760")
        if page == .clean {
            appState.cleanStore.cancel()
            appState.presentSyntheticCleanResultFixtureForDebug()
            try? await Task.sleep(for: .milliseconds(250))
            check("PAGE_CLEAN_RESULT_SYNTHETIC_1180x760")
        } else if page == .purge {
            appState.purgeStore.cancel()
            appState.presentSyntheticPurgeResultFixtureForDebug()
            try? await Task.sleep(for: .milliseconds(250))
            check("PAGE_PURGE_RESULT_SYNTHETIC_1180x760")
        } else if page == .settings, let window {
            _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p11_traffic_settings_dark.png").path)
        } else {
            appState.cancelAllTasks()
        }
    }

    let summary = allViolations.isEmpty
        ? "LAYOUT_INVARIANTS_PASSED (0 violations across all pages, states, and traffic-light checks)"
        : "LAYOUT_INVARIANTS_FAILED (\(allViolations.count) violations):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + sections.joined(separator: "\n\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p11-layout-invariants.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

@MainActor
private func runP12AnalyzeMarkAudit(
    toDirectory dirPath: String,
    fixtureDir: String,
    appState: AppState
) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var allViolations: [String] = []
    var logLines: [String] = []

    func check(_ label: String) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        logLines.append(v.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(v.joined(separator: "; "))")
    }

    // 1. Scan isolated dummy fixture directory via real read-only `mo analyze --json <fixtureDir>`
    appState.selectedPage = .analyze
    appState.analyzeStore.jumpToRoot(fixtureDir)
    let scanDeadline = Date().addingTimeInterval(20.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < scanDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    try? await Task.sleep(for: .milliseconds(350))
    check("P12_SCANNED_1180x760")

    guard let snapshot = appState.analyzeStore.snapshot, !snapshot.entries.isEmpty else {
        logLines.append("ERROR: Fixture scan produced empty snapshot (err=\(appState.analyzeStore.errorMessage ?? "nil"))")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p12-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    // 2. Mark 2 dummy items inside ~/Scratch/molegui-p12-fixture/
    let markableEntries = snapshot.entries.filter { entry in
        appState.analyzeStore.refusalReason(for: entry) == nil
            && DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: [entry.path])
    }
    let targetTwo = Array(markableEntries.prefix(2))
    guard targetTwo.count == 2 else {
        logLines.append("ERROR: Expected 2 markable dummy fixture entries, found \(markableEntries.count)")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p12-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    for entry in targetTwo {
        let outcome = appState.analyzeStore.toggleMark(for: entry)
        logLines.append("MARK \(entry.name): \(outcome)")
    }
    appState.analyzeStore.selectedEntry = targetTwo.first
    try? await Task.sleep(for: .milliseconds(350))
    check("P12_MARKED_DARK_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p12_mark_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p12_mark_light.png").path
    )

    // 3. Open Review sheet
    appState.analyzeStore.showingReviewSheet = true
    try? await Task.sleep(for: .milliseconds(350))
    check("P12_REVIEW_DARK_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p12_review_dark.png").path
    )
    appState.analyzeStore.showingReviewSheet = false
    try? await Task.sleep(for: .milliseconds(250))

    // 4. Confirm & Move to Trash (strictly guarded by dummy fixture marker)
    let markedPaths = appState.analyzeStore.markedItems.map(\.path)
    guard DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: markedPaths),
          let req = appState.analyzeStore.buildMoveToTrashConfirmationRequest() else {
        logLines.append("ERROR: Dummy fixture safety guard refused paths: \(markedPaths)")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p12-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    appState.requestConfirmation(req) {}
    try? await Task.sleep(for: .milliseconds(300))
    check("P12_CONFIRM_SHEET_1180x760")
    appState.pendingConfirmation = nil
    try? await Task.sleep(for: .milliseconds(150))

    appState.analyzeStore.executeConfirmedMoveToTrash()
    let removeDeadline = Date().addingTimeInterval(20.0)
    while (appState.analyzeStore.isRemoving || appState.analyzeStore.removalResult == nil || appState.analyzeStore.isScanning)
            && Date() < removeDeadline {
        try? await Task.sleep(for: .milliseconds(120))
    }
    try? await Task.sleep(for: .milliseconds(450))
    check("P12_RESULT_DARK_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p12_result_dark.png").path
    )

    if let window {
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p12_live_theme_dark.png").path)
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(300))
        check("P12_RESULT_DARK_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    if let res = appState.analyzeStore.removalResult {
        logLines.append("TRASH_RESULT: moved=\(res.movedCount) bytes=\(res.movedBytes) skipped=\(res.skipped.count) failed=\(res.failed.count)")
        if res.movedCount != 2 {
            allViolations.append("[P12_TRASH] Expected movedCount == 2, got \(res.movedCount)")
        }
    } else {
        allViolations.append("[P12_TRASH] Missing removalResult")
    }

    // 5. Undo via recorded Trash URLs so both dummy items move right back to fixtureDir (zero Trash residue!)
    if let restore = await appState.analyzeStore.undoLastRemoval() {
        logLines.append("UNDO_RESULT: restored=\(restore.restoredPaths.count) failures=\(restore.failures.count)")
        if restore.restoredPaths.count != 2 || !restore.failures.isEmpty {
            allViolations.append("[P12_UNDO] Expected 2 restored with 0 failures, got restored=\(restore.restoredPaths.count) failures=\(restore.failures.count)")
        }
    } else {
        allViolations.append("[P12_UNDO] undoLastRemoval returned nil")
    }

    let undoScanDeadline = Date().addingTimeInterval(15.0)
    while appState.analyzeStore.isScanning && Date() < undoScanDeadline {
        try? await Task.sleep(for: .milliseconds(120))
    }
    try? await Task.sleep(for: .milliseconds(300))
    check("P12_AFTER_UNDO_1180x760")

    for path in markedPaths {
        if !FileManager.default.fileExists(atPath: path) {
            allViolations.append("[P12_UNDO] Restored path missing on disk: \(path)")
        }
    }

    let summary = allViolations.isEmpty
        ? "P12_AUDIT_PASSED (0 layout/traffic-light violations, 2 items marked->reviewed->trashed->undone)"
        : "P12_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p12-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Stage p13 DEBUG-only visual & layout-invariant verification hook.
/// Strictly READ-ONLY: opens confirmation sheets with fixture numbers, intercepts confirm so
/// neither Empty Trash nor Permanent Delete can EVER execute, captures screenshots, and cancels them.
@MainActor
private func runP13DestructiveConfirmAudit(
    toDirectory dirPath: String,
    fixtureDir: String,
    appState: AppState
) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var allViolations: [String] = []
    var logLines: [String] = []

    func check(_ label: String) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        logLines.append(v.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(v.joined(separator: "; "))")
    }

    // 1. Overview with Trash size & Empty Trash entry
    appState.selectedPage = .overview
    let statusDeadline = Date().addingTimeInterval(6.0)
    while appState.statusStore.snapshot == nil && Date() < statusDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    appState.cleanStore.cancel()
    try? await Task.sleep(for: .milliseconds(350))
    check("P13_OVERVIEW_1180x760")

    // 2. Open Empty Trash confirmation sheet with fixture numbers (strictly intercepted — cannot execute!)
    appState.debugEmptyTrashIntercepted = true
    appState.isInspectingTrash = false
    appState.emptyTrashSummary = TrashSummary(
        itemCount: 17,
        totalBytes: 1_840_000_000,
        isApproximate: false,
        accessDenied: false,
        trashDirectoryPath: "~/.Trash (DEBUG 预览夹具)"
    )
    appState.showingEmptyTrashSheet = true
    try? await Task.sleep(for: .milliseconds(350))
    check("P13_EMPTY_TRASH_CONFIRM_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p13_empty_trash_confirm_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p13_empty_trash_confirm_light.png").path
    )

    // Cancel Empty Trash confirmation sheet (NEVER confirm!)
    appState.cancelEmptyTrashConfirmation()
    try? await Task.sleep(for: .milliseconds(250))
    check("P13_AFTER_EMPTY_TRASH_CANCEL_1180x760")

    // 3. Switch to Disk Analysis and scan isolated dummy fixture directory (read-only `mo analyze --json`)
    appState.selectedPage = .analyze
    appState.analyzeStore.jumpToRoot(fixtureDir)
    let scanDeadline = Date().addingTimeInterval(20.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < scanDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    try? await Task.sleep(for: .milliseconds(350))
    check("P13_ANALYZE_1180x760")

    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(250))
        check("P13_ANALYZE_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    guard let snapshot = appState.analyzeStore.snapshot, !snapshot.entries.isEmpty else {
        logLines.append("ERROR: Fixture scan produced empty snapshot (err=\(appState.analyzeStore.errorMessage ?? "nil"))")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p13-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    let markableEntries = snapshot.entries.filter { entry in
        appState.analyzeStore.refusalReason(for: entry) == nil
            && DebugHookConfig.isAutoConfirmSafeForDummyFixtures(paths: [entry.path])
    }
    let targets = Array(markableEntries.prefix(3))
    guard targets.count >= 2 else {
        logLines.append("ERROR: Expected >=2 markable dummy fixture entries, found \(markableEntries.count)")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p13-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    for entry in targets {
        _ = appState.analyzeStore.toggleMark(for: entry)
    }
    appState.analyzeStore.selectedEntry = targets.first
    try? await Task.sleep(for: .milliseconds(300))

    // 4. Open Review sheet (shows both 「移到废纸篓…」 and 「永久删除…」)
    appState.analyzeStore.showingReviewSheet = true
    try? await Task.sleep(for: .milliseconds(350))
    check("P13_REVIEW_SHEET_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p13_review_dark.png").path
    )
    appState.analyzeStore.showingReviewSheet = false
    try? await Task.sleep(for: .milliseconds(250))

    // 5. Open Permanent Delete confirmation sheet (strictly intercepted — cannot execute!)
    appState.debugPermanentDeleteIntercepted = true
    appState.analyzeStore.showingPermanentDeleteSheet = true
    try? await Task.sleep(for: .milliseconds(350))
    check("P13_PERMANENT_DELETE_CONFIRM_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p13_delete_permanently_confirm_dark.png").path
    )

    // Cancel Permanent Delete confirmation sheet (NEVER confirm!)
    appState.analyzeStore.showingPermanentDeleteSheet = false
    appState.debugPermanentDeleteIntercepted = false
    try? await Task.sleep(for: .milliseconds(250))
    check("P13_AFTER_PERMANENT_CANCEL_1180x760")

    // Verify every single fixture file is 100% untouched on disk
    for entry in targets {
        if !FileManager.default.fileExists(atPath: entry.path) {
            allViolations.append("[P13_SAFETY] Fixture unexpectedly missing: \(entry.path)")
        }
    }

    let summary = allViolations.isEmpty
        ? "P13_AUDIT_PASSED (0 layout/traffic-light violations; both destructive sheets previewed, intercepted & cancelled with 0 files touched)"
        : "P13_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p13-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Stage p14 DEBUG-only live layout-invariant verification & screenshot capture
/// for the Native Swift Disk Scanner (strictly read-only against ~/Scratch/molegui-p14-fixture).
@MainActor
private func runP14NativeScannerAudit(
    toDirectory dirPath: String,
    fixtureDir: String,
    appState: AppState
) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var allViolations: [String] = []
    var logLines: [String] = []

    func check(_ label: String) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        logLines.append(v.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(v.joined(separator: "; "))")
    }

    // 1. Scan isolated dummy fixture directory via real Native Swift Scanner (read-only)
    appState.selectedPage = .analyze
    appState.analyzeStore.jumpToRoot(fixtureDir)
    let scanDeadline = Date().addingTimeInterval(15.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < scanDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(350))
    check("P14_ALLOCATED_1180x760")

    guard let allocSnap = appState.analyzeStore.snapshot, allocSnap.isNativeScan, !allocSnap.entries.isEmpty else {
        logLines.append("ERROR: Native fixture scan failed or empty (err=\(appState.analyzeStore.errorMessage ?? "nil"))")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p14-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    logLines.append(
        "NATIVE_SCAN: entries=\(allocSnap.entries.count) alloc=\(allocSnap.totalSize) apparent=\(allocSnap.totalApparentSize ?? -1) files=\(allocSnap.totalFileCount ?? -1) unreadable=\(allocSnap.totalUnreadableCount) status=\(allocSnap.scanStatus.rawValue)"
    )

    // Select top entry for informative inspector strip
    appState.analyzeStore.selectedEntry = allocSnap.entries.first
    try? await Task.sleep(for: .milliseconds(250))

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p14_measure_allocated_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p14_measure_allocated_light.png").path
    )

    // Check compact 1100x640 window layout invariants
    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(300))
        check("P14_ALLOCATED_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    // 2. Switch to File Count mode (instantaneous, zero re-scan)
    appState.analyzeStore.setMeasureMode(.fileCount)
    appState.analyzeStore.selectedEntry = appState.analyzeStore.snapshot?.entries.first
    try? await Task.sleep(for: .milliseconds(300))
    check("P14_FILE_COUNT_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p14_measure_count_dark.png").path
    )

    // 3. Switch to Apparent Size mode (verify sparse file ranking)
    appState.analyzeStore.setMeasureMode(.apparent)
    if let topApparent = appState.analyzeStore.snapshot?.entries.first {
        logLines.append("APPARENT_TOP: \(topApparent.name) apparent=\(topApparent.apparentSize ?? -1) alloc=\(topApparent.size)")
    }
    try? await Task.sleep(for: .milliseconds(250))
    check("P14_APPARENT_1180x760")

    // 4. Open Unreadable Paths Sheet (reproducing incomplete totals + unreadable list)
    appState.analyzeStore.setMeasureMode(.allocated)
    appState.analyzeStore.showingUnreadablePathsSheet = true
    try? await Task.sleep(for: .milliseconds(350))
    check("P14_INCOMPLETE_SHEET_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p14_incomplete_dark.png").path
    )
    appState.analyzeStore.showingUnreadablePathsSheet = false
    try? await Task.sleep(for: .milliseconds(200))
    check("P14_AFTER_SHEET_CLOSE_1180x760")

    if let window {
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p14_live_theme_dark.png").path)
    }

    let summary = allViolations.isEmpty
        ? "P14_AUDIT_PASSED (0 layout/traffic-light violations across allocated/apparent/count/incomplete states)"
        : "P14_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p14-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Stage p15 live navigation-polish audit (read-only against isolated dummy fixture `~/Scratch/molegui-p15-fixture`).
/// Verifies p10/p11 layout & traffic-light invariants across deep collapsed breadcrumbs, zoomed+panned treemap,
/// 80-item list paging + directory-wide filtering, keyboard selection/drill-down/ascend, and captures
/// `p15_breadcrumbs_dark.png`, `p15_breadcrumbs_light.png`, `p15_zoom_dark.png`, and `p15_list_paging_dark.png`.
@MainActor
private func runP15NavigationPolishAudit(toDirectory dirPath: String, fixtureDir: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var allViolations: [String] = []
    var logLines: [String] = []

    func check(_ label: String) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        logLines.append(v.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(v.joined(separator: "; "))")
    }

    // 1. Scan isolated p15 fixture root (read-only)
    appState.selectedPage = .analyze
    appState.analyzeStore.displayMode = .treemap
    appState.analyzeStore.jumpToRoot(fixtureDir)
    let scanDeadline = Date().addingTimeInterval(15.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < scanDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(300))
    check("P15_ROOT_1180x760")

    guard let rootSnap = appState.analyzeStore.snapshot, rootSnap.isNativeScan, !rootSnap.entries.isEmpty else {
        logLines.append("ERROR: p15 fixture scan failed (err=\(appState.analyzeStore.errorMessage ?? "nil"))")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p15-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    // 2. Navigate into deeply nested path to verify middle-collapse breadcrumbs
    let deepPath = (fixtureDir as NSString)
        .appendingPathComponent("deep-workspace/alpha-platform/beta-services/gamma-runtime/delta-bundles/epsilon-assets")
    appState.analyzeStore.navigateToPath(deepPath, direction: .drillDown)
    try? await Task.sleep(for: .milliseconds(350))
    let deepCrumbs = appState.analyzeStore.breadcrumbs
    let collapsedCheck = AnalyzeBreadcrumbBuilder.collapse(crumbs: deepCrumbs, availableWidth: 460)
    logLines.append("DEEP_BREADCRUMBS: total=\(deepCrumbs.count) hidden=\(collapsedCheck.hidden.count) tail=\(collapsedCheck.tail.count)")
    if !collapsedCheck.hasHidden {
        allViolations.append("Expected middle-collapsed breadcrumbs for deep path (\(deepCrumbs.count) segments)")
    }
    appState.analyzeStore.selectedEntry = appState.analyzeStore.snapshot?.entries.first
    try? await Task.sleep(for: .milliseconds(250))
    check("P15_BREADCRUMBS_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p15_breadcrumbs_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p15_breadcrumbs_light.png").path
    )

    // Verify compact 1100x640 window layout invariants under deep breadcrumbs
    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(300))
        check("P15_BREADCRUMBS_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    // Verify Alt+Up parent navigation ascends cleanly
    appState.analyzeStore.navigateUp()
    try? await Task.sleep(for: .milliseconds(250))
    let expectedParent = (deepPath as NSString).deletingLastPathComponent
    if appState.analyzeStore.currentPath != expectedParent {
        allViolations.append("navigateUp expected \(expectedParent), got \(appState.analyzeStore.currentPath ?? "nil")")
    }
    check("P15_ASCEND_1180x760")

    // 3. Return to root, zoom treemap to 225% + pan offset, capture p15_zoom_dark.png
    appState.analyzeStore.navigateToPath(fixtureDir, direction: .ascend)
    try? await Task.sleep(for: .milliseconds(300))
    var zoomedCam = TreemapCameraState()
    let viewport = CGSize(width: 840, height: 360)
    zoomedCam.zoomIn(in: viewport)
    zoomedCam.zoomIn(in: viewport) // 2.25x
    zoomedCam.pan(by: CGSize(width: -260, height: -60), in: viewport)
    appState.analyzeStore.camera = zoomedCam
    appState.analyzeStore.selectedEntry = appState.analyzeStore.snapshot?.entries.dropFirst(2).first ?? appState.analyzeStore.snapshot?.entries.first
    try? await Task.sleep(for: .milliseconds(300))
    check("P15_ZOOM_1180x760")
    logLines.append("ZOOM_STATE: scale=\(appState.analyzeStore.camera.scale) offset=\(appState.analyzeStore.camera.offset)")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p15_zoom_dark.png").path
    )

    // 4. Enter large-catalog (215+ items), switch to List view, verify 80-item paging & filter
    let catalogPath = (fixtureDir as NSString).appendingPathComponent("large-catalog")
    appState.analyzeStore.navigateToPath(catalogPath, direction: .drillDown)
    appState.analyzeStore.displayMode = .list
    try? await Task.sleep(for: .milliseconds(300))
    let page0 = appState.analyzeStore.currentListPage
    logLines.append("LIST_PAGE0: range=\(page0.displayRangeText) count=\(page0.entries.count) total=\(page0.totalMatchingCount) pages=\(page0.totalPages)")
    if page0.entries.count != 80 || page0.totalPages < 3 {
        allViolations.append("Expected 80 items on page 0 and >= 3 pages, got count=\(page0.entries.count) pages=\(page0.totalPages)")
    }

    // Advance to page 2 (items 81-160) for clear pagination visual proof
    appState.analyzeStore.goToNextListPage()
    appState.analyzeStore.selectedEntry = appState.analyzeStore.currentListPage.entries.first
    try? await Task.sleep(for: .milliseconds(300))
    let page1 = appState.analyzeStore.currentListPage
    logLines.append("LIST_PAGE1: range=\(page1.displayRangeText) pageIndex=\(page1.pageIndex)")
    check("P15_LIST_PAGING_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p15_list_paging_dark.png").path
    )

    // Verify directory-wide filter finds item from page 3 (index > 160)
    appState.analyzeStore.setListFilterQuery("special-archive")
    try? await Task.sleep(for: .milliseconds(200))
    let filteredPage = appState.analyzeStore.currentListPage
    logLines.append("LIST_FILTER: query=special-archive matched=\(filteredPage.totalMatchingCount) unfiltered=\(filteredPage.totalUnfilteredCount)")
    if filteredPage.totalMatchingCount < 1 {
        allViolations.append("Directory-wide filter failed to find special-archive item beyond page 1")
    }
    appState.analyzeStore.setListFilterQuery("")
    check("P15_AFTER_FILTER_CLEAR_1180x760")

    if let window {
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p15_live_theme_dark.png").path)
    }

    let summary = allViolations.isEmpty
        ? "P15_AUDIT_PASSED (0 layout/traffic-light violations across breadcrumbs/zoom/paging/filter/ascend states)"
        : "P15_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p15-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Stage p16 live classification audit (read-only against isolated dummy fixture `~/Scratch/molegui-p16-fixture`).
/// Verifies p10/p11 layout & traffic-light invariants across category-colored treemap (dark + light),
/// rank-color toggle, active category filter (tile dimming + filtered list), list-only legend view,
/// and captures `p16_classification_dark.png`, `p16_classification_light.png`, and `p16_filter_dark.png`.
@MainActor
private func runP16ClassificationAudit(toDirectory dirPath: String, fixtureDir: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var allViolations: [String] = []
    var logLines: [String] = []

    func check(_ label: String) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        logLines.append(v.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(v.joined(separator: "; "))")
    }

    // 1. Scan isolated p16 fixture root (read-only, zero mutations)
    appState.selectedPage = .analyze
    appState.analyzeStore.displayMode = .treemap
    appState.analyzeStore.colorByCategory = true
    appState.analyzeStore.setCategoryFilter(nil)
    appState.analyzeStore.jumpToRoot(fixtureDir)

    let scanDeadline = Date().addingTimeInterval(15.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < scanDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(350))

    guard let rootSnap = appState.analyzeStore.snapshot, rootSnap.isNativeScan, !rootSnap.entries.isEmpty else {
        logLines.append("ERROR: p16 fixture scan failed (err=\(appState.analyzeStore.errorMessage ?? "nil"))")
        try? logLines.joined(separator: "\n").write(to: dirURL.appendingPathComponent("p16-audit.log"), atomically: true, encoding: .utf8)
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    let breakdowns = appState.analyzeStore.currentCategoryBreakdowns
    let foundCategories = Set(breakdowns.map(\.category))
    logLines.append("CATEGORIES_FOUND (\(breakdowns.count)): \(breakdowns.map { "\($0.category.displayName)(\($0.itemCount))" }.joined(separator: ", "))")
    if breakdowns.count < 8 {
        allViolations.append("Expected >= 8 distinct categories in p16 fixture, found \(breakdowns.count)")
    }
    if !foundCategories.contains(.codeRepo) {
        allViolations.append("Expected .codeRepo via .git direct-child hint in p16 fixture")
    }

    // Select the codeRepo item so the inspector strip clearly displays the 代码仓库 badge
    appState.analyzeStore.selectedEntry = rootSnap.entries.first(where: { $0.resolvedCategory == .codeRepo }) ?? rootSnap.entries.first
    try? await Task.sleep(for: .milliseconds(250))
    check("P16_CLASSIFICATION_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p16_classification_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p16_classification_light.png").path
    )

    // Verify compact 1100x640 invariants with legend + treemap
    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(300))
        check("P16_CLASSIFICATION_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    // 2. Toggle color-by-category off and back on, verifying invariants
    appState.analyzeStore.colorByCategory = false
    try? await Task.sleep(for: .milliseconds(200))
    check("P16_COLOR_TOGGLE_OFF_1180x760")
    appState.analyzeStore.colorByCategory = true
    try? await Task.sleep(for: .milliseconds(200))

    // 3. Activate category filter (buildArtifacts), verify dimmed non-matching tiles + filtered list, capture p16_filter_dark.png
    let filterTarget: DiskItemCategory = foundCategories.contains(.buildArtifacts) ? .buildArtifacts : (breakdowns.first?.category ?? .other)
    appState.analyzeStore.setCategoryFilter(filterTarget)
    appState.analyzeStore.selectedEntry = appState.analyzeStore.currentListPage.entries.first
    try? await Task.sleep(for: .milliseconds(300))

    let filteredPage = appState.analyzeStore.currentListPage
    logLines.append("CATEGORY_FILTER: target=\(filterTarget.displayName) matched=\(filteredPage.totalMatchingCount) unfiltered=\(filteredPage.totalUnfilteredCount)")
    if filteredPage.totalMatchingCount == 0 || !filteredPage.entries.allSatisfy({ $0.resolvedCategory == filterTarget }) {
        allViolations.append("Category filter did not restrict list strictly to \(filterTarget.displayName)")
    }
    check("P16_FILTER_TREEMAP_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p16_filter_dark.png").path
    )

    // 4. Switch to List-only mode with filter active, verify legend card + filtered list invariants
    appState.analyzeStore.displayMode = .list
    try? await Task.sleep(for: .milliseconds(250))
    check("P16_FILTER_LIST_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p16_list_filter_dark.png").path
    )

    // 5. Clear filter and verify clean return
    appState.analyzeStore.setCategoryFilter(nil)
    appState.analyzeStore.displayMode = .treemap
    try? await Task.sleep(for: .milliseconds(250))
    check("P16_FILTER_CLEARED_1180x760")

    if let window {
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p16_live_theme_dark.png").path)
    }

    let summary = allViolations.isEmpty
        ? "P16_AUDIT_PASSED (0 layout/traffic-light violations across classification/light/filter/toggle/list states)"
        : "P16_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p16-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Stage p17 live SQLite disk-index, cached banner, whole-volume, and Settings index-management audit.
/// Operates strictly on an isolated temporary index directory (`indexDir`) and dummy fixture (`fixtureDir`),
/// never touching the user's real `~/Library/Application Support/MoleGUI/index/` or `~/.Trash`.
@MainActor
private func runP17DiskIndexAudit(
    toDirectory dirPath: String,
    fixtureDir: String,
    indexDir: String,
    appState: AppState
) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let shotsDir = dirURL.appendingPathComponent("screenshots", isDirectory: true)
    try? FileManager.default.createDirectory(at: shotsDir, withIntermediateDirectories: true)

    // Strictly isolate index storage to the temporary audit directory
    appState.analyzeStore.closeActiveIndexSession()
    appState.analyzeStore.indexManager = DiskIndexManager(indexDirectoryURL: URL(fileURLWithPath: indexDir))

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    var allViolations: [String] = []
    var logLines: [String] = []

    func check(_ label: String) {
        let v = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: v)
        logLines.append(v.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(v.joined(separator: "; "))")
    }

    // 1. Open pre-indexed whole startup volume `/` (Macintosh HD)
    appState.selectedPage = .analyze
    appState.analyzeStore.displayMode = .treemap
    appState.analyzeStore.colorByCategory = true
    appState.analyzeStore.setCategoryFilter(nil)
    appState.analyzeStore.jumpToRoot("/")

    let wholeDeadline = Date().addingTimeInterval(15.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < wholeDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(350))

    if let wholeSnap = appState.analyzeStore.snapshot, wholeSnap.path == "/" {
        // Show freshly-scanned whole-disk view (no cached banner clutter on the whole-disk hero shot;
        // cached banner is captured distinctly in step 2)
        appState.analyzeStore.isViewingCachedIndex = false
        appState.analyzeStore.selectedEntry = wholeSnap.entries.first
        try? await Task.sleep(for: .milliseconds(250))
        logLines.append("WHOLE_DISK: totalAlloc=\(wholeSnap.totalSize) entries=\(wholeSnap.entries.count) unreadable=\(wholeSnap.totalUnreadableCount)")
        check("P17_WHOLE_DISK_1180x760")

        renderDebugSnapshot(
            appState: appState,
            colorScheme: .dark,
            width: 1180,
            height: 760,
            to: shotsDir.appendingPathComponent("p17_whole_disk_dark.png").path
        )

        if let window {
            window.setContentSize(NSSize(width: 1100, height: 640))
            try? await Task.sleep(for: .milliseconds(300))
            check("P17_WHOLE_DISK_1100x640")
            window.setContentSize(NSSize(width: 1180, height: 760))
            try? await Task.sleep(for: .milliseconds(200))
        }
    } else {
        allViolations.append("Failed to load whole-disk (/) index snapshot")
    }

    // 2. Scan fixtureDir to create its SQLite index, close session, then reopen to verify REAL cached-index banner
    appState.analyzeStore.closeActiveIndexSession()
    appState.analyzeStore.jumpToRoot(fixtureDir)
    let fixDeadline = Date().addingTimeInterval(15.0)
    while (appState.analyzeStore.isScanning || appState.analyzeStore.snapshot == nil) && Date() < fixDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(250))

    // Close active session and reopen `fixtureDir` from persisted SQLite DB -> triggers `isViewingCachedIndex == true`
    appState.analyzeStore.closeActiveIndexSession()
    appState.analyzeStore.cache.removeAll()
    appState.analyzeStore.snapshot = nil
    appState.analyzeStore.scan(path: fixtureDir, forceRefresh: false)
    try? await Task.sleep(for: .milliseconds(350))

    if !appState.analyzeStore.isViewingCachedIndex {
        allViolations.append("Expected isViewingCachedIndex == true when reopening persisted SQLite index")
    }
    appState.analyzeStore.selectedEntry = appState.analyzeStore.snapshot?.entries.first
    logLines.append("CACHED_BANNER: cached=\(appState.analyzeStore.isViewingCachedIndex) root=\(appState.analyzeStore.activeIndexRootPath ?? "nil") dbBytes=\(appState.analyzeStore.activeIndexDatabaseSizeBytes)")
    check("P17_CACHED_BANNER_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p17_cached_banner_dark.png").path
    )

    // Verify incremental update action clears cached banner and reuses directories
    appState.analyzeStore.incrementalUpdateCurrentIndex()
    let incrDeadline = Date().addingTimeInterval(10.0)
    while appState.analyzeStore.isScanning && Date() < incrDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(250))
    if let sum = appState.analyzeStore.lastScanSummary {
        logLines.append("INCREMENTAL_UPDATE: strategy=\(sum.strategy.rawValue) reused=\(sum.reusedDirectoryCount) rescanned=\(sum.rescannedDirectoryCount)")
    }
    check("P17_AFTER_INCREMENTAL_1180x760")

    // 3. Navigate to Settings -> 索引管理 (dark + light)
    appState.selectedPage = .settings
    appState.refreshDiskIndexes()
    let idxDeadline = Date().addingTimeInterval(8.0)
    while (appState.isLoadingDiskIndexes || appState.diskIndexes.isEmpty) && Date() < idxDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(350))

    logLines.append("SETTINGS_INDEXES: count=\(appState.diskIndexes.count) totalBytes=\(appState.totalDiskIndexBytes)")
    if appState.diskIndexes.count < 2 {
        allViolations.append("Expected >= 2 indexes listed in Settings (whole-disk + fixture), got \(appState.diskIndexes.count)")
    }
    check("P17_SETTINGS_INDEX_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p17_settings_index_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: shotsDir.appendingPathComponent("p17_settings_index_light.png").path
    )

    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(300))
        check("P17_SETTINGS_INDEX_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
        _ = captureLiveThemeFramePNG(window: window, to: shotsDir.appendingPathComponent("p17_live_theme_dark.png").path)
    }

    let summary = allViolations.isEmpty
        ? "P17_AUDIT_PASSED (0 layout/traffic-light violations across whole-disk/cached-banner/incremental/settings-index dark+light states)"
        : "P17_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p17-audit.log"), atomically: true, encoding: .utf8)

    appState.analyzeStore.closeActiveIndexSession()
    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Stage p20 live layout & traffic-light audit for bundled-only Mole engine Settings view
/// (read-only "Mole 引擎" card, Sparkle "软件更新" card, dark + light modes, 1180x760 & 1100x640).
@MainActor
private func runP20BundledOnlyAudit(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    var allViolations: [String] = []
    var logLines: [String] = []

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })
    func check(_ label: String) {
        let issues = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: issues)
        logLines.append(issues.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(issues.joined(separator: "; "))")
        logLines.append(dumpLiveWindowGeometry(label: label, window: window))
    }

    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    appState.selectedPage = .settings
    await appState.refreshBinaryInfo(forceReprepare: true)

    let probeDeadline = Date().addingTimeInterval(12.0)
    while appState.isCheckingBinary && Date() < probeDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    try? await Task.sleep(for: .milliseconds(350))

    let updater = appState.updaterService
    logLines.append("P20_INITIAL: path=\(appState.moleBinaryPath ?? "nil") version=\(appState.moleVersion ?? "nil") bundledAvail=\(appState.bundledPreparation?.isAvailable ?? false) fallbackCopy=\(appState.bundledPreparation?.usedFallbackCopy ?? false) license=\(appState.bundledLicenseFileURL?.path ?? "nil") tag=\(appState.bundledSourceTagURL?.absoluteString ?? "nil")")
    logLines.append("P20_UPDATER: version=\(updater.formattedVersion) canCheck=\(updater.canCheckForUpdates) autoCheck=\(updater.automaticallyChecksForUpdates) autoDownload=\(updater.automaticallyDownloadsUpdates) lastCheck=\(updater.formattedLastCheckDate) feed=\(updater.effectiveFeedURLString ?? "nil")")

    if appState.moleBinaryPath == nil || appState.bundledPreparation?.isAvailable != true {
        allViolations.append("Expected bundled Mole runtime to be prepared and resolved")
    }
    if appState.moleVersion == nil {
        allViolations.append("Expected bundled Mole --version to succeed")
    }
    if appState.bundledLicenseFileURL == nil || appState.bundledSourceTagURL == nil {
        allViolations.append("Expected bundled LICENSE and SOURCE.txt tag URL to be resolved")
    }
    if updater.currentVersion.isEmpty || updater.buildNumber.isEmpty {
        allViolations.append("Expected UpdaterService currentVersion and buildNumber to be non-empty")
    }
    if !updater.canCheckForUpdates {
        allViolations.append("Expected UpdaterService.canCheckForUpdates == true in idle Settings audit")
    }
    if updater.effectiveFeedURLString?.isEmpty ?? true {
        allViolations.append("Expected UpdaterService feedURL to be configured")
    }

    check("P20_SETTINGS_BUNDLED_1180x760")

    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p20_settings_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p20_settings_light.png").path
    )

    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(300))
        check("P20_SETTINGS_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    let summary = allViolations.isEmpty
        ? "P20_AUDIT_PASSED (0 layout/traffic-light/runtime violations across bundled-only Settings dark+light & 1180x760/1100x640)"
        : "P20_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p20-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// DEBUG-only CLI probe (`-MoleGUIFDAProbe`):
/// Prints in-process FDA status and child-process (`/usr/bin/head -c 1` via `ProcessGroupExecutor`)
/// FDA status to stdout so we can verify child processes inherit the app's TCC attribution.
@MainActor
private func runDebugFDAProbeAndExit(appState: AppState) async {
    let checker = FullDiskAccessChecker()
    let inProc = checker.probeReport()
    let child = await FullDiskAccessChecker.probeViaChildProcess(candidates: checker.candidates)
    let inProcCandidate = inProc.matchedCandidatePath ?? "none"
    let childCandidate = child.matchedCandidatePath ?? "none"
    let childExitText = child.exitCode.map(String.init) ?? "none"
    let matches = inProc.status == child.status

    print("FDA_PROBE in_process=\(inProc.status.rawValue) candidate=\(inProcCandidate)")
    print("FDA_PROBE child_process=\(child.status.rawValue) exit_code=\(childExitText) candidate=\(childCandidate) match=\(matches)")
    fflush(stdout)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    exit(0)
}

/// Stage p21 live layout & traffic-light audit for Full Disk Access onboarding:
/// Overview banner (denied, reauth hint, light mode) & Settings “权限” card (denied, reauth, granted),
/// verifying p10/p11 window/traffic-light invariants across 1180x760 and 1100x640.
@MainActor
private func runP21FullDiskAccessAudit(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    var allViolations: [String] = []
    var logLines: [String] = []

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })

    func check(_ label: String) {
        let issues = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: issues)
        logLines.append(issues.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(issues.joined(separator: "; "))")
        logLines.append(dumpLiveWindowGeometry(label: label, window: window))
    }

    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    // Wait briefly for initial read-only status snapshot so Overview disk ring is populated.
    let statusDeadline = Date().addingTimeInterval(10.0)
    while appState.statusStore.snapshot == nil && Date() < statusDeadline {
        try? await Task.sleep(for: .milliseconds(150))
    }
    try? await Task.sleep(for: .milliseconds(350))

    // 1. Overview with FDA denied banner (no reauth hint) — dark & light + 1100x640
    appState.selectedPage = .overview
    appState.appearance = .dark
    appState.fullDiskAccessState.applyDebugState(status: .denied, lastGrantedBuild: nil, dismissedBuild: nil)
    try? await Task.sleep(for: .milliseconds(300))

    if !appState.fullDiskAccessState.shouldShowOverviewBanner {
        allViolations.append("[P21_OVERVIEW_BANNER_DENIED] Expected shouldShowOverviewBanner == true")
    }
    if appState.fullDiskAccessState.needsReauthorizationHint {
        allViolations.append("[P21_OVERVIEW_BANNER_DENIED] Expected needsReauthorizationHint == false")
    }
    check("P21_OVERVIEW_BANNER_DENIED_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_overview_denied_dark.png").path
    )

    // Light mode on Overview with banner
    appState.appearance = .light
    try? await Task.sleep(for: .milliseconds(250))
    check("P21_OVERVIEW_BANNER_DENIED_LIGHT_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_overview_denied_light.png").path
    )
    appState.appearance = .dark
    try? await Task.sleep(for: .milliseconds(200))

    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(250))
        check("P21_OVERVIEW_BANNER_DENIED_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    // 2. Overview with FDA denied banner + reauthorization hint
    appState.fullDiskAccessState.applyDebugState(status: .denied, lastGrantedBuild: "88", dismissedBuild: nil)
    try? await Task.sleep(for: .milliseconds(250))
    if !appState.fullDiskAccessState.shouldShowOverviewBanner || !appState.fullDiskAccessState.needsReauthorizationHint {
        allViolations.append("[P21_OVERVIEW_BANNER_REAUTH] Expected banner + reauth hint both true")
    }
    check("P21_OVERVIEW_BANNER_REAUTH_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_overview_reauth_dark.png").path
    )

    // 3. Settings card — denied (dark & light) + 1100x640
    appState.selectedPage = .settings
    appState.fullDiskAccessState.applyDebugState(status: .denied, lastGrantedBuild: nil, dismissedBuild: nil)
    try? await Task.sleep(for: .milliseconds(300))
    check("P21_SETTINGS_FDA_DENIED_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_settings_denied_dark.png").path
    )
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_settings_denied_light.png").path
    )
    if let window {
        window.setContentSize(NSSize(width: 1100, height: 640))
        try? await Task.sleep(for: .milliseconds(250))
        check("P21_SETTINGS_FDA_DENIED_1100x640")
        window.setContentSize(NSSize(width: 1180, height: 760))
        try? await Task.sleep(for: .milliseconds(200))
    }

    // 4. Settings card — denied with reauth hint
    appState.fullDiskAccessState.applyDebugState(status: .denied, lastGrantedBuild: "88", dismissedBuild: nil)
    try? await Task.sleep(for: .milliseconds(200))
    check("P21_SETTINGS_FDA_REAUTH_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_settings_reauth_dark.png").path
    )

    // 5. Settings card — granted (calm confirmation, steps hidden)
    appState.fullDiskAccessState.applyDebugState(
        status: .granted,
        lastGrantedBuild: appState.fullDiskAccessState.currentBuild,
        dismissedBuild: nil
    )
    try? await Task.sleep(for: .milliseconds(250))
    if appState.fullDiskAccessState.shouldShowOverviewBanner || appState.fullDiskAccessState.needsReauthorizationHint {
        allViolations.append("[P21_SETTINGS_FDA_GRANTED] Expected banner & reauth hint false when granted")
    }
    check("P21_SETTINGS_FDA_GRANTED_1180x760")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p19_fda_settings_granted_dark.png").path
    )

    let summary = allViolations.isEmpty
        ? "P21_AUDIT_PASSED (0 layout/traffic-light/FDA-state violations across Overview banner & Settings card dark+light & 1180x760/1100x640)"
        : "P21_AUDIT_FAILED (\(allViolations.count) issues):\n" + allViolations.joined(separator: "\n")
    let report = summary + "\n\n" + logLines.joined(separator: "\n") + "\n"
    try? report.write(to: dirURL.appendingPathComponent("p21-audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 3)
}

/// Renders the exact live SwiftUI MainWindowView hierarchy (sidebar + detail + optional confirmation sheet)
/// at 2x Retina using ImageRenderer so screenshots work even when macOS Screen Recording blocks `screencapture`.
private struct DebugSnapshotCanvas: View {
    let appState: AppState
    let colorScheme: ColorScheme
    var forceReduceMotion: Bool = false
    var width: CGFloat = 1180
    var height: CGFloat = 760

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)
        let main = MainWindowView(appState: appState)

        ZStack {
            MoleCanvasBackground()

            HStack(spacing: 0) {
                // Sidebar column (226pt) with traffic-lights top inset
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Circle().fill(Color(hex: 0xFF5F57)).frame(width: 12, height: 12)
                        Circle().fill(Color(hex: 0xFEBC2E)).frame(width: 12, height: 12)
                        Circle().fill(Color(hex: 0x28C840)).frame(width: 12, height: 12)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 14)
                    .padding(.bottom, 6)

                    main.sidebarContent(palette: palette)
                }
                .frame(width: 226)
                .background(
                    colorScheme == .dark
                        ? Color(hex: 0x0C0926)
                        : Color(hex: 0xEBEEF7)
                )

                Rectangle()
                    .fill(palette.cardBorder)
                    .frame(width: 1)

                // Detail page
                ZStack {
                    MoleCanvasBackground()
                    main.detailPageView
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            // If confirmation sheet is active (e.g. -MoleGUIShowConfirm), overlay it faithfully
            if let req = appState.pendingConfirmation {
                Color.black.opacity(0.42)
                ConfirmationSheetView(request: req) {}
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(palette.cardBorder, lineWidth: 1)
                    )
                    .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 14)
            } else if appState.showingEmptyTrashSheet {
                Color.black.opacity(0.44)
                EmptyTrashConfirmationSheet(
                    summary: appState.emptyTrashSummary,
                    isInspecting: appState.isInspectingTrash,
                    isEmptying: appState.isEmptyingTrash,
                    onOpenFullDiskAccessSettings: {},
                    onCancel: {},
                    onConfirmEmptyTrash: {}
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 14)
            } else if appState.analyzeStore.showingPermanentDeleteSheet {
                Color.black.opacity(0.44)
                PermanentDeleteConfirmationSheet(
                    items: appState.analyzeStore.markedItems,
                    totalBytes: appState.analyzeStore.markedTotalBytes,
                    totalDisplay: appState.analyzeStore.markedTotalDisplay,
                    homeDirectory: appState.analyzeStore.pathValidator.homeDirectory,
                    onCancel: {},
                    onConfirmPermanentDelete: {}
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 14)
            } else if appState.analyzeStore.showingUnreadablePathsSheet {
                Color.black.opacity(0.42)
                UnreadablePathsSheet(
                    rootPath: appState.analyzeStore.snapshot?.path ?? appState.analyzeStore.currentPath ?? "/",
                    unreadablePaths: appState.analyzeStore.snapshot?.unreadablePaths ?? [],
                    totalUnreadableCount: appState.analyzeStore.snapshot?.totalUnreadableCount ?? 0,
                    skippedCloudCount: appState.analyzeStore.snapshot?.skippedCloudCount ?? 0,
                    onOpenFullDiskAccessSettings: {},
                    onClose: {}
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 14)
            } else if appState.analyzeStore.showingReviewSheet {
                Color.black.opacity(0.42)
                AnalyzeReviewSheet(
                    store: appState.analyzeStore,
                    onClose: {},
                    onRequestMoveToTrash: {},
                    onRequestPermanentDelete: {}
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(palette.cardBorder, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 14)
            }
        }
        .frame(width: width, height: height)
        .environment(\.colorScheme, colorScheme)
        .environment(\.moleStaticSnapshotMode, true)
        .environment(\.moleForceReduceMotion, forceReduceMotion)
        .preferredColorScheme(colorScheme)
    }
}

@MainActor
private func renderDebugSnapshot(
    appState: AppState,
    colorScheme: ColorScheme,
    forceReduceMotion: Bool = false,
    width: CGFloat = 1180,
    height: CGFloat = 760,
    to path: String
) {
    let snapshotView = DebugSnapshotCanvas(
        appState: appState,
        colorScheme: colorScheme,
        forceReduceMotion: forceReduceMotion,
        width: width,
        height: height
    )
    let renderer = ImageRenderer(content: snapshotView)
    renderer.scale = 2.0
    renderer.proposedSize = ProposedViewSize(width: width, height: height)

    if let cgImage = renderer.cgImage {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let png = rep.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: url)
        }
    }
}

/// Captures Stage p8 progress, reduce-motion, completion transition/result, and mocked full `mo clean`
/// screenshots from a single isolated dummy fixture run (never touches real user caches).
@MainActor
private func captureCleanProgressBatchSnapshots(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath)
    let startDeadline = Date().addingTimeInterval(20.0)
    var capturedMidProgress = false

    // Wait for fixture execution to reach ~40%-55% progress so the ring, bar, ticker, and ETA are populated.
    while Date() < startDeadline {
        if appState.cleanStore.isExecuting,
           let prog = appState.cleanStore.executionProgress,
           prog.total > 0,
           prog.completed >= max(4, prog.total * 45 / 100) {
            renderDebugSnapshot(
                appState: appState,
                colorScheme: .dark,
                to: dirURL.appendingPathComponent("p8_progress_dark.png").path
            )
            renderDebugSnapshot(
                appState: appState,
                colorScheme: .light,
                to: dirURL.appendingPathComponent("p8_progress_light.png").path
            )
            renderDebugSnapshot(
                appState: appState,
                colorScheme: .dark,
                forceReduceMotion: true,
                to: dirURL.appendingPathComponent("p8_progress_reduce_motion.png").path
            )
            capturedMidProgress = true
            break
        }
        try? await Task.sleep(for: .milliseconds(60))
    }

    // Wait for the fixture batch to finish and capture the completion transition / result state.
    let finishDeadline = Date().addingTimeInterval(35.0)
    while Date() < finishDeadline {
        if !appState.cleanStore.isExecuting && appState.cleanStore.selectionResult != nil {
            try? await Task.sleep(for: .milliseconds(250))
            renderDebugSnapshot(
                appState: appState,
                colorScheme: .dark,
                to: dirURL.appendingPathComponent("p8_progress_complete_dark.png").path
            )
            break
        }
        try? await Task.sleep(for: .milliseconds(80))
    }

    // Capture mocked full `mo clean` streaming progress (strictly synthetic log, never runs `mo clean`).
    appState.cleanStore.loadDebugMockMoleCleanMidProgress()
    try? await Task.sleep(for: .milliseconds(200))
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        to: dirURL.appendingPathComponent("p8_progress_moclean_dark.png").path
    )

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(capturedMidProgress ? 0 : 2)
}

/// Captures all 4 Clean selection screenshots (collapsed dark, expanded partial dark, expanded partial light,
/// intercepted confirmation sheet dark) from a SINGLE completed real `mo clean --dry-run` scan.
@MainActor
private func captureCleanSelectBatchSnapshots(toDirectory dirPath: String, appState: AppState) async {
    let deadline = Date().addingTimeInterval(appState.launchOptions.confirmTimeoutSeconds)
    while Date() < deadline {
        if !appState.cleanStore.isScanning && appState.cleanStore.hasPerItemSelection {
            break
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    guard !appState.cleanStore.isScanning, appState.cleanStore.hasPerItemSelection else {
        appState.cancelAllTasks()
        MoleProcessRegistry.shared.terminateAllSynchronously()
        exit(2)
    }

    try? await Task.sleep(for: .milliseconds(400))
    let dirURL = URL(fileURLWithPath: dirPath)

    // (a) Dark mode, collapsed with default selection
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        to: dirURL.appendingPathComponent("clean_select_dark_collapsed.png").path
    )

    // (b) Dark mode, expanded section + group + partial selection (tri-state visible)
    appState.cleanStore.applyDebugExpandAndPartialSelection(expand: true, partialSelection: true)
    try? await Task.sleep(for: .milliseconds(250))
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        to: dirURL.appendingPathComponent("clean_select_dark_expanded_partial.png").path
    )

    // (c) Light mode, partial selection expanded
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        to: dirURL.appendingPathComponent("clean_select_light_partial.png").path
    )

    // (d) Dark mode, intercepted confirmation sheet for partial selection (never confirmable)
    if let req = appState.cleanStore.buildSelectionConfirmationRequest() {
        appState.pendingConfirmation = req
        try? await Task.sleep(for: .milliseconds(250))
        renderDebugSnapshot(
            appState: appState,
            colorScheme: .dark,
            to: dirURL.appendingPathComponent("clean_select_confirm_dark.png").path
        )
    }

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    appState.pendingConfirmation = nil
    try? await Task.sleep(for: .milliseconds(150))
    exit(0)
}

@MainActor
private func captureDebugWindowSnapshot(to path: String, delay: Double, appState: AppState) async {
    let effectiveDelay = (appState.selectedPage == .clean && (appState.launchOptions.showConfirmSheet || appState.launchOptions.expandClean || appState.launchOptions.partialCleanSelection))
        ? max(delay, appState.launchOptions.confirmTimeoutSeconds)
        : max(1.5, delay)
    let deadline = Date().addingTimeInterval(effectiveDelay)
    while Date() < deadline {
        let ready: Bool = {
            switch appState.selectedPage {
            case .overview:
                return appState.statusStore.snapshot != nil && (appState.cleanStore.report?.sections.count ?? 0) >= 2 && (appState.cleanStore.report?.totalCategoryCount ?? 0) >= 3
            case .clean:
                if appState.launchOptions.showMockMoleCleanProgress {
                    return appState.cleanStore.isExecuting && appState.cleanStore.executionProgress != nil
                }
                if appState.launchOptions.showCleanResultFixture {
                    return appState.cleanStore.executionResult != nil
                }
                if appState.launchOptions.cleanAutoConfirmFixture {
                    return !appState.cleanStore.isExecuting && appState.cleanStore.selectionResult != nil
                }
                if appState.launchOptions.showConfirmSheet {
                    return !appState.cleanStore.isScanning && appState.pendingConfirmation != nil
                }
                if appState.launchOptions.cleanFixtureDir != nil {
                    return appState.cleanStore.hasPerItemSelection
                }
                if appState.launchOptions.expandClean {
                    return !appState.cleanStore.isScanning
                        && appState.cleanStore.hasPerItemSelection
                        && !appState.cleanStore.expandedSectionIDs.isEmpty
                }
                return !appState.cleanStore.isScanning && appState.cleanStore.report != nil && appState.cleanStore.hasPerItemSelection
            case .analyze:
                return appState.analyzeStore.snapshot != nil && !appState.analyzeStore.isScanning
            case .status:
                return appState.statusStore.snapshot != nil
            case .uninstall:
                if appState.launchOptions.showAdminConfirmFixture {
                    return appState.pendingConfirmation != nil
                }
                if appState.launchOptions.showRemovedAppFixture {
                    return appState.uninstallStore.missingAppNotice != nil && !appState.uninstallStore.isScanningRelated
                }
                if appState.launchOptions.autoTrashDummyUninstall {
                    if appState.launchOptions.autoUndoAfterDummyTrash {
                        return !appState.uninstallStore.isTrashing
                            && !appState.uninstallStore.isUndoingTrash
                            && appState.uninstallStore.postTrashState == nil
                            && appState.uninstallStore.scanReport != nil
                    }
                    return !appState.uninstallStore.isTrashing && appState.uninstallStore.postTrashState != nil
                }
                if appState.launchOptions.showConfirmSheet {
                    return !appState.uninstallStore.isScanningRelated
                        && appState.uninstallStore.scanReport != nil
                        && appState.pendingConfirmation != nil
                }
                if appState.launchOptions.inspectAppTarget != nil {
                    return !appState.uninstallStore.isLoading
                        && !appState.uninstallStore.isScanningRelated
                        && appState.uninstallStore.scanReport != nil
                }
                let tab = appState.uninstallStore.activeTab
                if tab == .applications {
                    return !appState.uninstallStore.isLoading && !appState.uninstallStore.apps.isEmpty
                }
                return !appState.uninstallStore.isLoading && appState.uninstallStore.extrasByTab[tab] != nil
            case .installer:
                return appState.installerStore.report != nil && !appState.installerStore.isScanning
            case .optimize:
                return appState.optimizeStore.report != nil && !appState.optimizeStore.isScanning
            case .history:
                return appState.historyStore.snapshot != nil
            case .settings:
                return !appState.isCheckingBinary
            default:
                return true
            }
        }()
        if ready {
            try? await Task.sleep(for: .milliseconds(600))
            break
        }
        try? await Task.sleep(for: .milliseconds(350))
    }

    // Ensure DEBUG confirmation preview matches the completed dry-run report byte-for-byte.
    if appState.selectedPage == .clean,
       appState.launchOptions.showConfirmSheet,
       !appState.cleanStore.isScanning,
       let freshReq = (appState.cleanStore.hasPerItemSelection
           ? appState.cleanStore.buildSelectionConfirmationRequest()
           : appState.cleanStore.buildConfirmationRequest()) {
        appState.pendingConfirmation = freshReq
    } else if appState.selectedPage == .uninstall,
              appState.launchOptions.showConfirmSheet,
              !appState.uninstallStore.isScanningRelated,
              let freshReq = appState.uninstallStore.buildTrashConfirmationRequest() {
        appState.pendingConfirmation = freshReq
    }

    let scheme: ColorScheme = (appState.appearance == .light) ? .light : .dark
    let snapW = CGFloat(appState.launchOptions.snapshotWidth)
    let snapH = CGFloat(appState.launchOptions.snapshotHeight)
    let snapshotView = DebugSnapshotCanvas(appState: appState, colorScheme: scheme, width: snapW, height: snapH)
    let renderer = ImageRenderer(content: snapshotView)
    renderer.scale = 2.0
    renderer.proposedSize = ProposedViewSize(width: snapW, height: snapH)

    if let cgImage = renderer.cgImage {
        let rep = NSBitmapImageRep(cgImage: cgImage)
        if let png = rep.representation(using: .png, properties: [:]) {
            let url = URL(fileURLWithPath: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? png.write(to: url)
        }
    }

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    appState.pendingConfirmation = nil
    try? await Task.sleep(for: .milliseconds(150))
    exit(0)
}

@MainActor
private func runP23FastScannerAudit(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    var allViolations: [String] = []
    var logLines: [String] = []

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })

    func check(_ label: String) {
        let issues = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: issues)
        logLines.append(issues.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(issues.joined(separator: "; "))")
        logLines.append(dumpLiveWindowGeometry(label: label, window: window))
    }

    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    appState.selectedPage = .clean
    appState.appearance = .dark
    try? await Task.sleep(for: .milliseconds(250))

    // Start real read-only fast scan (cold: don't load cache first so we capture true streaming mid-scan).
    appState.cleanStore.startDryRunScan(loadCacheFirst: false)

    // 1. Mid-scan streaming state: capture as soon as first 1..4 sections have streamed in while still scanning.
    let streamDeadline = Date().addingTimeInterval(15.0)
    var capturedMidScan = false
    while Date() < streamDeadline {
        if appState.cleanStore.isScanning,
           let snap = appState.cleanStore.snapshot,
           snap.sections.count >= 2 {
            try? await Task.sleep(for: .milliseconds(80))
            check("P23_MID_SCAN_STREAMING")
            renderDebugSnapshot(
                appState: appState,
                colorScheme: .dark,
                width: 1180,
                height: 760,
                to: dirURL.appendingPathComponent("p20_clean_mid_scan_streaming.png").path
            )
            logLines.append("[P23_MID_SCAN_STREAMING] sections=\(snap.sections.count) items=\(snap.totalPrimaryItemCount) completedSections=\(appState.cleanStore.completedSectionCount)")
            capturedMidScan = true
            break
        }
        if !appState.cleanStore.isScanning {
            break
        }
        try? await Task.sleep(for: .milliseconds(40))
    }
    if !capturedMidScan {
        logLines.append("[P23_MID_SCAN_STREAMING] Fast scan completed before 2-section mid-capture window; rendering completed snapshot")
        renderDebugSnapshot(
            appState: appState,
            colorScheme: .dark,
            width: 1180,
            height: 760,
            to: dirURL.appendingPathComponent("p20_clean_mid_scan_streaming.png").path
        )
    }

    // 2. Fast preview completed (background Mole verification still running)
    let fastDoneDeadline = Date().addingTimeInterval(30.0)
    while appState.cleanStore.isScanning && Date() < fastDoneDeadline {
        try? await Task.sleep(for: .milliseconds(80))
    }
    try? await Task.sleep(for: .milliseconds(250))
    check("P23_FAST_COMPLETED_VERIFYING")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p20_clean_completed_verifying.png").path
    )
    if let snap = appState.cleanStore.snapshot {
        logLines.append("[P23_FAST_COMPLETED_VERIFYING] sections=\(snap.sections.count) items=\(snap.totalPrimaryItemCount) canExecute=\(appState.cleanStore.canExecuteSelection)")
    }

    // 3. Wait for authoritative background Mole verification to finish (up to 180s)
    let verifyDeadline = Date().addingTimeInterval(180.0)
    while appState.cleanStore.isVerifyingWithMole && Date() < verifyDeadline {
        try? await Task.sleep(for: .milliseconds(300))
    }
    try? await Task.sleep(for: .milliseconds(350))
    check("P23_VERIFICATION_FINISHED_DARK")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p20_clean_verification_finished_dark.png").path
    )
    // Light mode verification finished
    appState.appearance = .light
    try? await Task.sleep(for: .milliseconds(250))
    check("P23_VERIFICATION_FINISHED_LIGHT")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p20_clean_verification_finished_light.png").path
    )
    appState.appearance = .dark
    try? await Task.sleep(for: .milliseconds(200))

    // Also capture expanded section showing locked unverified items (if any exist)
    if appState.cleanStore.effectiveUnverifiedCount > 0 {
        appState.cleanStore.expandFirstSectionWithUnverifiedItems()
        try? await Task.sleep(for: .milliseconds(250))
        renderDebugSnapshot(
            appState: appState,
            colorScheme: .dark,
            width: 1180,
            height: 760,
            to: dirURL.appendingPathComponent("p20_clean_verification_locked_items.png").path
        )
    }

    if case .verified(let summary) = appState.cleanStore.verificationState {
        logLines.append("[P23_VERIFICATION_FINISHED] verified=\(summary.verifiedItemCount) locked=\(summary.lockedItemCount) moleOnly=\(summary.moleOnlyItemCount) dur=\(String(format: "%.2f", summary.duration))s canExecute=\(appState.cleanStore.canExecuteSelection)")
    } else {
        logLines.append("[P23_VERIFICATION_FINISHED] state=\(appState.cleanStore.verificationState)")
    }

    // 4. Stale-cache state loaded from the just-persisted real cache file
    let loadedStale = appState.cleanStore.applyDebugStaleCacheFromDisk(simulatingBackgroundRefresh: true)
    try? await Task.sleep(for: .milliseconds(250))
    check("P23_STALE_CACHE")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p20_clean_stale_cache.png").path
    )
    logLines.append("[P23_STALE_CACHE] loaded=\(loadedStale) isShowingStaleCache=\(appState.cleanStore.isShowingStaleCache) canExecute=\(appState.cleanStore.canExecuteSelection)")

    let reportText = """
    P23 Fast Scanner UI Audit Report
    Violations: \(allViolations.count)
    \(allViolations.isEmpty ? "ALL INVARIANTS PASSED" : allViolations.joined(separator: "\n"))

    \(logLines.joined(separator: "\n"))
    """
    try? reportText.write(to: dirURL.appendingPathComponent("p23_audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 2)
}

@MainActor
private func runP24SafeBeforeVerifyAudit(toDirectory dirPath: String, appState: AppState) async {
    let dirURL = URL(fileURLWithPath: dirPath, isDirectory: true)
    try? FileManager.default.createDirectory(at: dirURL, withIntermediateDirectories: true)

    var allViolations: [String] = []
    var logLines: [String] = []

    let winDeadline = Date().addingTimeInterval(8.0)
    while NSApp.windows.first(where: { !($0 is NSPanel) }) == nil && Date() < winDeadline {
        try? await Task.sleep(for: .milliseconds(100))
    }
    let window = NSApp.windows.first(where: { !($0 is NSPanel) })

    func check(_ label: String) {
        let issues = checkLiveWindowInvariants(label: label, window: window)
        allViolations.append(contentsOf: issues)
        logLines.append(issues.isEmpty ? "[\(label)] OK (0 violations)" : "[\(label)] VIOLATIONS: \(issues.joined(separator: "; "))")
        logLines.append(dumpLiveWindowGeometry(label: label, window: window))
    }

    if let window {
        window.setContentSize(NSSize(width: 1180, height: 760))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    appState.selectedPage = .clean
    appState.appearance = .dark
    try? await Task.sleep(for: .milliseconds(250))

    // Start real read-only fast scan (cold: no cache first, so we capture fresh pre-verify & post-verify states).
    appState.cleanStore.startDryRunScan(loadCacheFirst: false)

    // 1. Wait until fast scan completes (while background Mole verification is still running).
    let fastDoneDeadline = Date().addingTimeInterval(35.0)
    while appState.cleanStore.isScanning && Date() < fastDoneDeadline {
        try? await Task.sleep(for: .milliseconds(80))
    }
    try? await Task.sleep(for: .milliseconds(250))

    check("P24_PRE_VERIFY_DARK")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p21_clean_pre_verify_dark.png").path
    )
    appState.appearance = .light
    try? await Task.sleep(for: .milliseconds(200))
    check("P24_PRE_VERIFY_LIGHT")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p21_clean_pre_verify_light.png").path
    )

    // 2. Expanded group/section showing BOTH 「可立即清理」 and 「等待 Mole 核验」 badges (dark + light).
    appState.cleanStore.expandMixedReadyAndPendingGroup()
    appState.appearance = .dark
    try? await Task.sleep(for: .milliseconds(250))
    check("P24_PRE_VERIFY_EXPANDED_MIXED_DARK")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p21_clean_pre_verify_expanded_mixed_dark.png").path
    )
    appState.appearance = .light
    try? await Task.sleep(for: .milliseconds(200))
    check("P24_PRE_VERIFY_EXPANDED_MIXED_LIGHT")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p21_clean_pre_verify_expanded_mixed_light.png").path
    )

    logLines.append(
        "[P24_PRE_VERIFY] ready=\(appState.cleanStore.effectiveReadyBeforeVerificationCount) (\(ByteSizeParser.formatDecimal(appState.cleanStore.effectiveReadyBeforeVerificationBytes))) pending=\(appState.cleanStore.effectivePendingVerificationCount) (\(ByteSizeParser.formatDecimal(appState.cleanStore.effectivePendingVerificationBytes))) selected=\(appState.cleanStore.effectiveSelectedCount) canExecute=\(appState.cleanStore.canExecuteSelection)"
    )

    // Collapse back before waiting for post-verification screenshots.
    appState.cleanStore.expandedSectionIDs = []
    appState.cleanStore.expandedGroupIDs = []
    appState.appearance = .dark

    // 3. Wait for authoritative background Mole verification to finish (up to 180s).
    let verifyDeadline = Date().addingTimeInterval(180.0)
    while appState.cleanStore.isVerifyingWithMole && Date() < verifyDeadline {
        try? await Task.sleep(for: .milliseconds(300))
    }
    try? await Task.sleep(for: .milliseconds(350))

    check("P24_POST_VERIFY_DARK")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .dark,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p21_clean_post_verify_dark.png").path
    )
    appState.appearance = .light
    try? await Task.sleep(for: .milliseconds(220))
    check("P24_POST_VERIFY_LIGHT")
    renderDebugSnapshot(
        appState: appState,
        colorScheme: .light,
        width: 1180,
        height: 760,
        to: dirURL.appendingPathComponent("p21_clean_post_verify_light.png").path
    )

    if case .verified(let summary) = appState.cleanStore.verificationState {
        logLines.append(
            "[P24_POST_VERIFY] verified=\(summary.verifiedItemCount) (\(ByteSizeParser.formatDecimal(appState.cleanStore.effectiveExecutableBytes))) locked=\(summary.lockedItemCount) safeDisagreed=\(summary.safeDisagreedPaths.count) moleOnly=\(summary.moleOnlyItemCount) dur=\(String(format: "%.2f", summary.duration))s canExecute=\(appState.cleanStore.canExecuteSelection)"
        )
        if !summary.safeDisagreedPaths.isEmpty {
            logLines.append("[P24_SAFE_DISAGREED_PATHS] \(summary.safeDisagreedPaths.joined(separator: ", "))")
        }
    } else {
        logLines.append("[P24_POST_VERIFY] state=\(appState.cleanStore.verificationState)")
    }

    let reportText = """
    P24 Safe-Before-Verify UI Audit Report
    Violations: \(allViolations.count)
    \(allViolations.isEmpty ? "ALL INVARIANTS PASSED" : allViolations.joined(separator: "\n"))

    \(logLines.joined(separator: "\n"))
    """
    try? reportText.write(to: dirURL.appendingPathComponent("p24_audit.log"), atomically: true, encoding: .utf8)

    appState.cancelAllTasks()
    MoleProcessRegistry.shared.terminateAllSynchronously()
    try? await Task.sleep(for: .milliseconds(150))
    exit(allViolations.isEmpty ? 0 : 2)
}
#endif

