import RedcarModel
import SwiftUI

/// Shows one host's part of a screen. With several Macs, a menu in the toolbar chooses which.
/// `RootView` covers having none, and says when one can't be reached.
struct HostScope<Content: View>: View {
    @ViewBuilder let content: (HostModel) -> Content

    @Environment(AppModel.self) private var model
    @AppStorage("chosenHost", store: .redcar) private var chosen = ""

    var body: some View {
        if let host = model.hosts.first(where: { $0.id.uuidString == chosen }) ?? model.hosts.first {
            Group {
                if host.connection == .connecting {
                    ProgressView("Connecting to \(host.state.host.name)…")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    // Another Mac's screen starts afresh.
                    content(host).id(host.id)
                }
            }
            .onChange(of: model.shownTrigger, initial: true) { _, ref in if let ref { chosen = ref.host.uuidString } }
            .toolbar {
                if model.hosts.count > 1 {
                    ToolbarItem(placement: .automatic) { picker(host) }
                }
            }
        }
    }

    private func picker(_ host: HostModel) -> some View {
        Picker("Mac", selection: Binding { host.id } set: { chosen = $0.uuidString }) {
            ForEach(model.hosts) { Text($0.state.host.name).tag($0.id) }
        }
        .pickerStyle(.menu)
        .help("Choose which Mac to show")
    }
}

extension HostModel {
    /// What a service needs, in words. Nil when it is ready or still being checked.
    func trouble(with service: ServiceStatus.Service) -> String? {
        switch condition(of: service) {
        case .needsSetup(let text), .problem(let text): text
        case .ready, .checking: nil
        }
    }
}
