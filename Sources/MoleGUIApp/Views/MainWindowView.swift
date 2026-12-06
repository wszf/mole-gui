import AppKit
import MoleCore
import SwiftUI

/// Keeps `.hiddenTitleBar` window chrome strictly invariant across all detail/inspector state transitions
/// (empty, scanning, unprotected, protected plugin/app banner, running banner, post-trash result card),
/// while guaranteeing standard macOS traffic-light buttons remain visible and clickable.
private struct WindowChromeStabilizer: NSViewRepresentable {
    var onTitlebarHeightChange: (@MainActor (CGFloat) -> Void)?

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        let callback = onTitlebarHeightChange
        DispatchQueue.main.async {
            Self.stabilize(view.window, onTitlebarHeightChange: callback)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let callback = onTitlebarHeightChange
        DispatchQueue.main.async {
            Self.stabilize(nsView.window, onTitlebarHeightChange: callback)
        }
    }

    @MainActor
    private static func stabilize(_ window: NSWindow?, onTitlebarHeightChange: (@MainActor (CGFloat) -> Void)?) {
        guard let window else { return }
        if !window.styleMask.contains(.closable) {
            window.styleMask.insert(.closable)
        }
        if !window.styleMask.contains(.miniaturizable) {
            window.styleMask.insert(.miniaturizable)
        }
        if !window.styleMask.contains(.resizable) {
            window.styleMask.insert(.resizable)
        }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        if let toolbar = window.toolbar, toolbar.isVisible {
            toolbar.isVisible = false
        }
        let isFullScreen = window.styleMask.contains(.fullScreen)
        if !isFullScreen {
            // Never allow standard traffic-light buttons or their titlebar container to become hidden.
            for buttonType: NSWindow.ButtonType in [.closeButton, .miniaturizeButton, .zoomButton] {
                if let button = window.standardWindowButton(buttonType) {
                    if button.isHidden { button.isHidden = false }
                    if button.alphaValue < 0.99 { button.alphaValue = 1.0 }
                    var ancestor = button.superview
                    while let view = ancestor, view !== window.contentView?.superview {
                        if view.isHidden { view.isHidden = false }
                        if view.alphaValue < 0.99 { view.alphaValue = 1.0 }
                        ancestor = view.superview
                    }
                }
            }
            let measured = max(0, window.frame.height - window.contentLayoutRect.height)
            if measured > 0 {
                onTitlebarHeightChange?(measured)
            }
        }
        clampSidebarColumn(in: window)
    }

    /// Secondary guard: even if SwiftUI ignores `navigationSplitViewColumnWidth` or restores a
    /// too-narrow `NSSplitView` frame, keep the leading column inside the designed range.
    @MainActor
    private static func clampSidebarColumn(in window: NSWindow) {
        let minW = CGFloat(SidebarColumnMetrics.minWidth)
        let idealW = CGFloat(SidebarColumnMetrics.idealWidth)
        let maxW = CGFloat(SidebarColumnMetrics.maxWidth)

        func visit(_ view: NSView) {
            if let split = view as? NSSplitView, split.subviews.count >= 2 {
                let sidebar = split.arrangedSubviews.first ?? split.subviews[0]
                installWidthGuards(on: sidebar, min: minW, max: maxW)
                let width = sidebar.frame.width
                if width > 0, width < minW - 0.5 {
                    split.setPosition(idealW, ofDividerAt: 0)
                } else if width > maxW + 0.5 {
                    split.setPosition(maxW, ofDividerAt: 0)
                }
            }
            for child in view.subviews { visit(child) }
        }
        if let content = window.contentView {
            visit(content)
        }
    }

    @MainActor
    private static func installWidthGuards(on sidebar: NSView, min: CGFloat, max: CGFloat) {
        if !sidebar.constraints.contains(where: { $0.identifier == "mole.sidebar.minWidth" }) {
            let lower = sidebar.widthAnchor.constraint(greaterThanOrEqualToConstant: min)
            lower.identifier = "mole.sidebar.minWidth"
            lower.priority = .required
            lower.isActive = true
            let upper = sidebar.widthAnchor.constraint(lessThanOrEqualToConstant: max)
            upper.identifier = "mole.sidebar.maxWidth"
            upper.priority = .required
            upper.isActive = true
        }
    }
}

struct MainWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    @Bindable var appState: AppState

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var measuredTitlebarHeight: CGFloat = CGFloat(SidebarColumnMetrics.defaultTitlebarHeight)

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        NavigationSplitView(columnVisibility: $columnVisibility) {
            GeometryReader { geo in
                // GeometryReader inside NavigationSplitView is inset below the window's top safe area.
                // Derive header top padding from the real window titlebar height (`frame - contentLayoutRect`)
                // and applied safe-area inset so the logo always sits cleanly below the traffic lights.
                let appliedTopSafeArea = max(geo.safeAreaInsets.top, geo.frame(in: .global).minY)
                let headerTopPadding: CGFloat = staticSnapshotMode
                    ? CGFloat(SidebarColumnMetrics.headerGapBelowTitlebar)
                    : CGFloat(SidebarColumnMetrics.sidebarHeaderTopPadding(
                        windowTitlebarHeight: Double(measuredTitlebarHeight),
                        appliedTopSafeArea: Double(appliedTopSafeArea)
                    ))
                sidebarContent(palette: palette, headerTopPadding: headerTopPadding)
                    .frame(
                        width: max(CGFloat(SidebarColumnMetrics.minWidth), geo.size.width),
                        height: max(0, geo.size.height),
                        alignment: .topLeading
                    )
                    .clipped()
            }
            .frame(minWidth: CGFloat(SidebarColumnMetrics.minWidth), maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .background(.ultraThinMaterial, ignoresSafeAreaEdges: [.top, .bottom])
            .navigationSplitViewColumnWidth(
                min: CGFloat(SidebarColumnMetrics.minWidth),
                ideal: CGFloat(SidebarColumnMetrics.idealWidth),
                max: CGFloat(SidebarColumnMetrics.maxWidth)
            )
            .toolbar(removing: .sidebarToggle)
        } detail: {
            ZStack {
                MoleCanvasBackground()

                GeometryReader { geo in
                    Group {
                        if appState.moleBinaryPath == nil && appState.selectedPage != .settings {
                            MoleMissingView(appState: appState)
                        } else {
                            detailPageView
                                .id(appState.selectedPage)
                                .transition(
                                    reduceMotion
                                        ? .identity
                                        : .opacity.combined(with: .offset(y: 6))
                                )
                        }
                    }
                    .frame(
                        width: max(0, geo.size.width),
                        height: max(0, geo.size.height),
                        alignment: .topLeading
                    )
                    .clipped()
                }
                .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: appState.selectedPage)
            .navigationTitle("")
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .navigationSplitViewStyle(.balanced)
        .navigationTitle("")
        .toolbarBackground(.hidden, for: .windowToolbar)
        .background {
            if !staticSnapshotMode {
                WindowChromeStabilizer { height in
                    if abs(measuredTitlebarHeight - height) > 0.5 {
                        measuredTitlebarHeight = height
                    }
                }
            }
        }
        .overlay(alignment: .bottom) {
            // Floating toast feedback
            if let toast = appState.toastMessage {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.accentCyan)
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(palette.textPrimary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(palette.bgCardElevated)
                        .overlay(
                            Capsule(style: .continuous)
                                .strokeBorder(palette.accentCyan.opacity(0.40), lineWidth: 1)
                        )
                        .shadow(color: Color.black.opacity(0.32), radius: 14, x: 0, y: 6)
                )
                .padding(.bottom, 22)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.85), value: appState.toastMessage)
            }
        }
        .sheet(
            item: Binding(
                get: { appState.launchOptions.screenshotPath == nil ? appState.pendingConfirmation : nil },
                set: { appState.pendingConfirmation = $0 }
            )
        ) { request in
            ConfirmationSheetView(
                request: request,
                onConfirm: {
                    let action = appState.pendingConfirmAction
                    appState.pendingConfirmAction = nil
                    appState.pendingConfirmWithModeAction = nil
                    action?()
                },
                onConfirmWithPermanentMode: appState.pendingConfirmWithModeAction.map { handler in
                    { usePermanent in
                        appState.pendingConfirmAction = nil
                        appState.pendingConfirmWithModeAction = nil
                        handler(usePermanent)
                    }
                }
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .sheet(
            isPresented: Binding(
                get: { !staticSnapshotMode && appState.launchOptions.screenshotPath == nil && appState.showingEmptyTrashSheet },
                set: { isPresented in
                    if !isPresented {
                        appState.cancelEmptyTrashConfirmation()
                    }
                }
            )
        ) {
            EmptyTrashConfirmationSheet(
                summary: appState.emptyTrashSummary,
                isInspecting: appState.isInspectingTrash,
                isEmptying: appState.isEmptyingTrash,
                onOpenFullDiskAccessSettings: {
                    appState.openFullDiskAccessSettings()
                },
                onCancel: {
                    appState.cancelEmptyTrashConfirmation()
                },
                onConfirmEmptyTrash: {
                    appState.executeConfirmedEmptyTrash()
                }
            )
            .preferredColorScheme(appState.appearance.colorScheme)
        }
        .onChange(of: appState.selectedPage) { _, newPage in
            handlePageEntered(newPage)
        }
    }

    // MARK: - Sidebar (DESIGN.md Section 2)

    func sidebarContent(
        palette: MolePalette,
        headerTopPadding: CGFloat = CGFloat(SidebarColumnMetrics.headerGapBelowTitlebar)
    ) -> some View {
        VStack(spacing: 0) {
            // App Identity Header (sits cleanly below the native titlebar / traffic-light strip)
            HStack(spacing: 11) {
                SquircleIcon(
                    symbol: "sparkles",
                    colors: [Color(hex: 0x373AAA), Color(hex: 0x6C63FF), Color(hex: 0x3DD6F5)],
                    size: 36,
                    iconScale: 0.50
                )
                VStack(alignment: .leading, spacing: 1) {
                    Text("Mole 清理")
                        .font(.system(size: 15.5, weight: .bold, design: .rounded))
                        .foregroundStyle(palette.textPrimary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text("可视化 Mac 清理")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .layoutPriority(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.top, headerTopPadding)
            .padding(.bottom, 14)

            // Navigation items (only this inner nav list scrolls when window is short)
            MoleScrollContainer {
                VStack(spacing: 4) {
                    ForEach(NavigationPage.mainSidebarPages) { page in
                        sidebarRow(page: page, palette: palette)
                    }

                    Divider()
                        .padding(.vertical, 8)
                        .padding(.horizontal, 8)

                    sidebarRow(page: .settings, palette: palette)
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 12)
            }
            .frame(minHeight: 0, maxHeight: .infinity)

            // Pinned Mini Disk Ring + Mole CLI version
            SidebarDiskFooter(
                disk: appState.statusStore.snapshot?.primaryDisk,
                moleVersion: appState.moleVersion
            ) {
                appState.selectedPage = .overview
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 12)
        }
        .frame(minWidth: CGFloat(SidebarColumnMetrics.minWidth), maxWidth: .infinity, alignment: .topLeading)
    }

    private func sidebarRow(page: NavigationPage, palette: MolePalette) -> some View {
        let isSelected = appState.selectedPage == page
        return Button {
            appState.selectedPage = page
        } label: {
            HStack(spacing: 10) {
                SquircleIcon(
                    symbol: page.symbol,
                    colors: page.iconGradient,
                    size: 26,
                    iconScale: 0.46
                )
                Text(page.title)
                    .font(.system(size: 13.5, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? palette.textPrimary : palette.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                Spacer(minLength: 6)
                if page == .clean, !appState.cleanStore.isExecutingFullMoleClean {
                    let badgeBytes: Int64 = {
                        if let snap = appState.cleanStore.snapshot {
                            return snap.totalMeasuredBytes
                        }
                        return appState.cleanStore.report?.measuredTotalBytes ?? 0
                    }()
                    if badgeBytes > 0 {
                        Text(ByteSizeParser.formatDecimal(badgeBytes))
                            .font(.system(size: 10.5, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(palette.accentCyan)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .layoutPriority(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.accentCyan.opacity(0.14))
                            )
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(
                        isSelected
                            ? (colorScheme == .dark ? Color(hex: 0x373AAA, alpha: 0.34) : Color(hex: 0x373AAA, alpha: 0.12))
                            : Color.clear
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .strokeBorder(
                                isSelected ? palette.accentEnd.opacity(0.45) : Color.clear,
                                lineWidth: 1
                            )
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Detail Pages

    @ViewBuilder
    var detailPageView: some View {
        switch appState.selectedPage {
        case .overview:
            OverviewView(appState: appState)
        case .clean:
            CleanView(appState: appState)
        case .uninstall:
            UninstallView(appState: appState)
        case .analyze:
            AnalyzeView(appState: appState)
        case .purge:
            PurgeView(appState: appState)
        case .installer:
            InstallerView(appState: appState)
        case .optimize:
            OptimizeView(appState: appState)
        case .status:
            StatusView(appState: appState)
        case .history:
            HistoryView(appState: appState)
        case .settings:
            SettingsView(appState: appState)
        }
    }

    private func handlePageEntered(_ page: NavigationPage) {
        guard appState.moleBinaryPath != nil else { return }
        switch page {
        case .clean:
            if appState.cleanStore.report == nil && !appState.cleanStore.isScanning {
                appState.cleanStore.startDryRunScan()
            }
        case .uninstall:
            appState.uninstallStore.loadItemsIfNeeded(for: appState.uninstallStore.activeTab)
        case .analyze:
            if appState.analyzeStore.snapshot == nil && !appState.analyzeStore.isScanning {
                appState.analyzeStore.scan(path: nil)
            }
        case .purge:
            if appState.purgeStore.report == nil && !appState.purgeStore.isScanning {
                appState.purgeStore.startDryRunScan()
            }
        case .installer:
            if appState.installerStore.report == nil && !appState.installerStore.isScanning {
                appState.installerStore.startDryRunScan()
            }
        case .optimize:
            if appState.optimizeStore.report == nil && !appState.optimizeStore.isScanning {
                appState.optimizeStore.startDryRunScan()
            }
        case .history:
            if appState.historyStore.snapshot == nil && !appState.historyStore.isLoading {
                appState.historyStore.load()
            }
        case .overview, .status, .settings:
            break
        }
    }
}
