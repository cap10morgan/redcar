import RedcarModel
import SwiftUI

@main
struct RedcarApp: App {
    @State private var model = AppModel()
    @State private var devices = DevicesModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .environment(devices)
                .task { start() }
        }
        #if os(macOS)
        Settings {
            SettingsScreen()
                .environment(model)
                .environment(devices)
        }
        #endif
    }

    private func start() {
        guard model.hosts.isEmpty else { return }
        let options = LaunchOptions.current
        // Until the engine is wired in, everything runs on the demo.
        let demo = options.demo == .empty ? DemoHost.empty() : DemoHost()
        model.add(HostModel(info: DemoHost.sampleState().host, isLocal: true, client: demo))
        if let screen = options.screen { model.screen = screen }
        if options.opensAgent { model.open(DemoHost.reviewAgent, on: DemoHost.sampleState().host.id) }
    }
}
