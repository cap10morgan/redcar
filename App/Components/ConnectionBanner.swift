import RedcarModel
import SwiftUI

extension View {
    /// Says above a screen which Macs can't be reached, so stale rows aren't mistaken for news.
    func connectionBanner() -> some View { safeAreaInset(edge: .top, spacing: 0) { ConnectionBanner() } }
}

extension AppModel {
    /// Nothing has answered yet, so there is nothing true to show.
    var isStillConnecting: Bool { !hosts.isEmpty && hosts.allSatisfy { $0.connection == .connecting } }
}

struct ConnectingView: View {
    @Environment(AppModel.self) private var model
    @State private var isSlow = false

    var body: some View {
        ContentUnavailableView {
            ProgressView()
        } description: {
            Text("Connecting to \(model.hosts.map(\.state.host.name).formatted(.list(type: .and)))…")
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

    var body: some View {
        let troubled = model.isStillConnecting ? [] : model.hosts.filter { $0.connection != .connected }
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
                                Text("\(reason). This is what it last said. Redcar keeps trying.").foregroundStyle(.secondary)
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
            .overlay(alignment: .bottom) { Divider() }
            .accessibilityElement(children: .combine)
        }
    }
}
