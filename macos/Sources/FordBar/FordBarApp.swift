import AppKit
import FordKit
import SwiftUI

@main
struct FordBarApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuContent(model: model)
        } label: {
            Image(systemName: model.activeSessions.isEmpty
                ? "point.3.connected.trianglepath.dotted" : "point.3.filled.connected.trianglepath.dotted")
            .accessibilityLabel("ford")
        }
        .menuBarExtraStyle(.window)

        Window("ford Rules", id: "rules") {
            RulesView(model: model)
                .frame(minWidth: 760, minHeight: 520)
        }
        .defaultSize(width: 880, height: 620)

        Settings {
            SettingsView(model: model)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep the app out of the Dock when launched without the bundle's LSUIElement setting (for example `swift run`).
        NSApp.setActivationPolicy(.accessory)
    }
}
