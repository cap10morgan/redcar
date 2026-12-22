import RedcarModel
import SwiftUI

@main
struct RedcarApp: App {
    @State private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
                .task {
                    let demo = HostState(host: DemoHost.sampleState().host)
                    model.add(HostModel(info: demo.host, isLocal: true, client: DemoHost()))
                }
        }
    }
}
