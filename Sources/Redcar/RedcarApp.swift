import RedcarCore
import SwiftUI

@main
struct RedcarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var engine = RedcarEngine()

    var body: some Scene {
        WindowGroup("Redcar") {
            ContentView()
                .environment(engine)
                .frame(minWidth: 760, minHeight: 460)
                .task { engine.start() }
        }
        Settings {
            SettingsView()
        }
    }
}

/// Makes the app a regular foreground app when launched with `swift run`,
/// where there is no app bundle to say so.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
}
