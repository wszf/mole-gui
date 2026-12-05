import AppKit
import MoleCore
import SwiftUI

/// Keeps `.hiddenTitleBar` window chrome strictly invariant across all detail/inspector state transitions
/// (empty, scanning, unprotected, protected plugin/app banner, running banner, post-trash result card).
private struct WindowChromeStabilizer: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        DispatchQueue.main.async {
            Self.stabilize(view.window)
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            Self.stabilize(nsView.window)
        }
    }

    @MainActor
    private static func stabilize(_ window: NSWindow?) {
        guard let window else { return }
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.titlebarSeparatorStyle = .none
        if let toolbar = window.toolbar, toolbar.isVisible {
            toolbar.isVisible = false
        }
    }
}

struct MainWindowView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.moleStaticSnapshotMode) private var staticSnapshotMode
    @Bindable var appState: AppState

    @State private var columnVisibility: NavigationSplitViewVisibility = .all

    var body: some View {
        let palette = MolePalette(colorScheme: colorScheme)

        ZStack(alignment: .bottom) {
            NavigationSplitView(columnVisibility: $columnVisibility) {
                sidebarContent(palette: palette)
                    .navigationSplitViewColumnWidth(min: 212, ideal: 226, max: 256)
                    .toolbar(removing: .sidebarToggle)
                    .toolbar(.hidden, for: .windowToolbar)
            } detail: {
                ZStack {
                    MoleCanvasBackground()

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
                .animation(reduceMotion ? nil : .easeOut(duration: 0.22), value: appState.selectedPage)
                .toolbar(.hidden, for: .windowToolbar)
                .navigationTitle("")
            }
            .navigationSplitViewStyle(.balanced)
            .navigationTitle("")
            .toolbar(.hidden, for: .windowToolbar)
            .toolbarBackground(.hidden, for: .windowToolbar)
            .background {
                if !staticSnapshotMode {
                    WindowChromeStabilizer()
                }
            }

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
        .onChange(of: appState.selectedPage) { _, newPage in
            handlePageEntered(newPage)
        }
    }

    // MARK: - Sidebar (DESIGN.md Section 2)

    func sidebarContent(palette: MolePalette) -> some View {
        VStack(spacing: 0) {
            // App Identity Header (leaves top room for traffic lights)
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
                    Text("可视化 Mac 清理")
                        .font(.system(size: 11))
                        .foregroundStyle(palette.textSecondary)
                }
                Spacer()
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 14)

            // Navigation items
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

            Spacer(minLength: 8)

            // Pinned Mini Disk Ring + Mole CLI version
            SidebarDiskFooter(
                disk: appState.statusStore.snapshot?.primaryDisk,
                moleVersion: appState.moleVersion
            ) {
                appState.selectedPage = .overview
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 12)
        }
        .background(.ultraThinMaterial)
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
                Spacer()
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
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(palette.accentCyan.opacity(0.14))
                            )
                    }
                }
            }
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
