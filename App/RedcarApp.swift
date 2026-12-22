import RedcarModel
import SwiftUI

@main
struct RedcarApp: App {
    @State private var model: AppModel
    @State private var devices: DevicesModel
    @State private var shell: ShellModel
    @State private var notifier: Notifier
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #endif

    init() {
        #if os(macOS)
        // Otherwise the "agents" in `--screen agents` is taken for a file to open, and no window appears.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        #endif
        let model = AppModel(), devices = DevicesModel(), shell = ShellModel()
        let notices = SystemNotices()
        let notifier = Notifier(model: model, center: notices)
        notices.onResponse = { [weak notifier] in await notifier?.respond($0, to: $1) }
        notices.takeResponses()
        notifier.showWindow = { shell.showWindow() }
        _model = State(initialValue: model)
        _devices = State(initialValue: devices)
        _shell = State(initialValue: shell)
        _notifier = State(initialValue: notifier)
        Self.start(model)
        // The demo's made-up work shouldn't ask for permission or reach the notification centre.
        if LaunchOptions.current.demo == nil { notifier.start() }
    }

    var body: some Scene {
        mainWindow
            .commands { RedcarCommands(model: model, shell: shell) }
        #if os(macOS)
        Settings {
            SettingsScreen()
                .environment(model)
                .environment(devices)
        }
        MenuBarItem(model: model, shell: shell)
        #endif
    }

    private var mainWindow: some Scene {
        #if os(macOS)
        // One window: where the user is in the app is shared, so a second would only mirror it.
        Window("Redcar", id: ShellModel.windowID) { root }
            .defaultSize(width: 1180, height: 780)
        #else
        WindowGroup(id: ShellModel.windowID) { root }
        #endif
    }

    private var root: some View {
        RootView()
            .environment(model)
            .environment(devices)
            .environment(shell)
    }

    private static func start(_ model: AppModel) {
        let options = LaunchOptions.current
        // Until the engine is wired in, everything runs on the demo.
        let demo = options.demo == .empty ? DemoHost.empty() : DemoHost()
        model.add(HostModel(info: DemoHost.sampleState().host, isLocal: true, client: demo))
        if let screen = options.screen { model.screen = screen }
        if options.opensAgent { model.open(DemoHost.reviewAgent, on: DemoHost.sampleState().host.id) }
    }
}

#if os(macOS)
/// Redcar keeps watching with its window closed.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}
#endif
