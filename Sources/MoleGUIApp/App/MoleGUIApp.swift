import AppKit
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
        // Clamp any restored sidebar width before the window is materialized.
        SidebarColumnMetrics.sanitizePersistedFrames()
        #if DEBUG
        let state = _appState.wrappedValue
        if state.launchOptions.cleanProgressBatchDir != nil
            || state.launchOptions.cleanBatchScreenshotDir != nil
            || state.launchOptions.p10LayoutAuditDir != nil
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

    await appState.bootstrap()

    #if DEBUG
    if let p10Dir = appState.launchOptions.p10LayoutAuditDir {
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
    if window.titleVisibility != .hidden {
        violations.append("[\(label)] titleVisibility != .hidden (\(window.titleVisibility.rawValue))")
    }
    if window.toolbar?.isVisible == true {
        violations.append("[\(label)] toolbar.isVisible == true")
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
    let snapshotView = DebugSnapshotCanvas(appState: appState, colorScheme: scheme)
    let renderer = ImageRenderer(content: snapshotView)
    renderer.scale = 2.0
    renderer.proposedSize = ProposedViewSize(width: 1180, height: 760)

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
#endif

