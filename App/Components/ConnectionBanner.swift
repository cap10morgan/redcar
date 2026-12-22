import RedcarModel
import SwiftUI

extension View {
    /// Says beside a screen which Macs can't be reached, so stale rows aren't mistaken for news.
    /// It goes at the bottom where a large title needs the top.
    func connectionBanner(edge: VerticalEdge = .top) -> some View {
        safeAreaInset(edge: edge, spacing: 0) { ConnectionBanner(edge: edge) }
    }
}

extension HostModel {
    /// Whether there is anything true to show, even if it may be out of date by now.
    var hasSaidSomething: Bool {
        connection == .connected || !(state.agents.isEmpty && state.triggers.isEmpty && state.projects.isEmpty && state.services.isEmpty)
    }
}

extension AppModel {
    /// There are Macs, but none has answered since the app was opened.
    var hasHeardNothing: Bool { !hosts.isEmpty && !hosts.contains(where: \.hasSaidSomething) }
}

/// Stands in for a screen until the first Mac answers.
struct NotConnectedView: View {
    @Environment(AppModel.self) private var model
    @State private var isSlow = false

    var body: some View {
        let names = model.hosts.map(\.state.host.name).formatted(.list(type: .or))
        let reasons = model.hosts.compactMap { if case .lost(let reason) = $0.connection { reason } else { nil } }
        Group {
            if reasons.count == model.hosts.count, let reason = reasons.first {
                ContentUnavailableView {
                    Label("Can’t reach \(names)", systemImage: "wifi.exclamationmark")
                } description: {
                    Text("\(reason). Check that Redcar is open there and that it is on the same network. Redcar keeps trying.")
                } actions: {
                    if model.screen != .devices { Button("Go to Devices") { model.screen = .devices } }
                }
            } else {
                ContentUnavailableView {
                    ProgressView()
                } description: {
                    Text("Connecting to \(names)…")
                }
            }
        }
        // Usually over before anyone could read it.
        .opacity(isSlow ? 1 : 0)
        .task {
            try? await Task.sleep(for: .milliseconds(400))
            withAnimation { isSlow = true }
        }
    }
}

private struct ConnectionBanner: View {
    @Environment(AppModel.self) private var model
    let edge: VerticalEdge

    var body: some View {
        let troubled = model.hasHeardNothing ? [] : model.hosts.filter { $0.connection != .connected }
        if !troubled.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(troubled) { host in
                    switch host.connection {
                    case .connected: EmptyView()
                    case .connecting:
                        Label { Text("Connecting to \(host.state.host.name)…") } icon: { ProgressView().controlSize(.small) }
                    case .lost(let reason):
                        Label {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Can’t reach \(host.state.host.name)").fontWeight(.medium)
                                Text(host.hasSaidSomething ? "\(reason). This is what it last said. Redcar keeps trying." : "\(reason). Redcar keeps trying.").foregroundStyle(.secondary)
                            }
                        } icon: {
                            Image(systemName: "wifi.exclamationmark").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(.bar)
            .overlay(alignment: edge == .top ? .bottom : .top) { Divider() }
            .accessibilityElement(children: .combine)
        }
    }
}
