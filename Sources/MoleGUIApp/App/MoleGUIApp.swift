import AppKit
import SwiftUI

final class MoleAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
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
                    await appState.bootstrap()
                }
        }
        .defaultSize(width: 1180, height: 760)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {}
        }
    }
}
