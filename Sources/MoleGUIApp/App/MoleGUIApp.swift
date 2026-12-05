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
                .frame(minWidth: 1000, minHeight: 660)
                .task {
                    let state = appState
                    appDelegate.onTerminate = { [weak state] in
                        state?.cancelAllTasks()
                    }
                    appDelegate.onOpenURLs = { [weak state] urls in
                        state?.handleExternalDroppedURLs(urls)
                    }
                    appDelegate.shouldStayAliveWhenWindowsClosed = { [weak state] in
                        state?.smartDeleteEnabled ?? false
                    }
                    await appState.bootstrap()
                    #if DEBUG
                    if let batchDir = appState.launchOptions.cleanBatchScreenshotDir {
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
}

#if DEBUG
/// Renders the exact live SwiftUI MainWindowView hierarchy (sidebar + detail + optional confirmation sheet)
/// at 2x Retina using ImageRenderer so screenshots work even when macOS Screen Recording blocks `screencapture`.
private struct DebugSnapshotCanvas: View {
    let appState: AppState
    let colorScheme: ColorScheme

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
        .frame(width: 1180, height: 760)
        .environment(\.colorScheme, colorScheme)
        .environment(\.moleStaticSnapshotMode, true)
        .preferredColorScheme(colorScheme)
    }
}

@MainActor
private func renderDebugSnapshot(appState: AppState, colorScheme: ColorScheme, to path: String) {
    let snapshotView = DebugSnapshotCanvas(appState: appState, colorScheme: colorScheme)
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

