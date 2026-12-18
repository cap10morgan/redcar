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
                .task {
                    installBundledPlugins()
                    engine.start()
                }
        }
        WindowGroup("Chat", id: ChatWindow.id, for: ChatSession.ID.self) { $chatID in
            ChatWindow(chatID: chatID)
                .environment(engine)
        }
        Settings {
            SettingsView()
        }
    }

    private func installBundledPlugins() {
        guard let source = Bundle.module.url(forResource: "BundledPlugins", withExtension: nil) else { return }
        do {
            try BundledPlugins.install(from: source, into: engine.paths.plugins)
        } catch {
            // Not fatal: the app still works with whatever plugins are installed.
            NSLog("Redcar: couldn't install bundled plugins: \(error)")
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
