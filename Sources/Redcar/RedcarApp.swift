import SwiftUI

@main
struct RedcarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup("Redcar") {
            ContentView()
                .frame(minWidth: 640, minHeight: 400)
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
