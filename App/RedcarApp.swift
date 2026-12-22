import RedcarLink
import RedcarModel
import SwiftUI

@main
struct RedcarApp: App {
    @State private var model: AppModel
    @State private var devices: DevicesModel
    @State private var shell: ShellModel
    @State private var notifier: Notifier
    @State private var link: LinkController
    #if os(macOS)
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    #endif

    init() {
        #if os(macOS)
        // Otherwise the "agents" in `--screen agents` is taken for a file to open, and no window appears.
        UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
        #endif
        let model = AppModel(), devices = DevicesModel(), shell = ShellModel()
        let support = LaunchOptions.current.supportFolder
        let keys: any IdentityStore = LaunchOptions.current.dataFolder == nil ? KeychainIdentityStore() : FileIdentityStore(file: support.appending(path: "device-key"))
        let link = LinkController(identityStore: keys, file: support.appending(path: "devices.json"))
        let notices = SystemNotices()
        let notifier = Notifier(model: model, center: notices)
        notices.onResponse = { [weak notifier] in await notifier?.respond($0, to: $1) }
        notices.takeResponses()
        notifier.showWindow = { shell.showWindow() }
        _model = State(initialValue: model)
        _devices = State(initialValue: devices)
        _shell = State(initialValue: shell)
        _notifier = State(initialValue: notifier)
        _link = State(initialValue: link)
        let options = LaunchOptions.current
        guard !options.isTesting else { return }
        if let demo = options.demo {
            // The demo's made-up work shouldn't ask for permission or reach the notification centre.
            Self.show(demo, options, in: model)
        } else {
            Self.start(model, devices: devices, link: link)
            notifier.start()
        }
        if let screen = options.screen { model.screen = screen }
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
            // Someone who opens Redcar wants to see it, even if it was closed when it last quit.
            .defaultLaunchBehavior(.presented)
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

    private static func start(_ model: AppModel, devices: DevicesModel, link: LinkController) {
        #if os(macOS)
        let engine = LocalEngine.start()
        model.add(HostModel(info: engine.info, isLocal: true, client: engine.client(deviceName: nil)))
        link.start(app: model, devices: devices, localClient: { EngineViewer(deviceName: $0) }, info: engine.info)
        #else
        let info = HostInfo(id: UUID(), name: UIDevice.current.name, appVersion: Bundle.main.version)
        link.start(app: model, devices: devices, localClient: nil, info: info)
        #endif
    }

    private static func show(_ demo: LaunchOptions.Demo, _ options: LaunchOptions, in model: AppModel) {
        let client = demo == .empty ? DemoHost.empty() : DemoHost()
        model.add(HostModel(info: DemoHost.sampleState().host, isLocal: true, client: client))
        if options.opensAgent { model.open(DemoHost.reviewAgent, on: DemoHost.sampleState().host.id) }
    }
}

extension Bundle {
    var version: String { infoDictionary?["CFBundleShortVersionString"] as? String ?? "" }
}

#if os(macOS)
/// Redcar keeps watching with its window closed.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Agents are told to stop and everything is written down before Redcar goes.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard LocalEngine.isRunning else { return .terminateNow }
        Task {
            await LocalEngine.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
#endif
