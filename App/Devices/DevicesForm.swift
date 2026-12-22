import RedcarModel
import SwiftUI

/// Everything about connecting this device with others. Used by the Devices screen and,
/// on a Mac, by Settings.
struct DevicesForm: View {
    @Environment(AppModel.self) private var model
    @Environment(DevicesModel.self) private var devices
    @State private var address = ""
    @State private var forgetting: DevicesModel.PairedMac?
    @State private var removing: DevicesModel.AllowedDevice?

    var body: some View {
        Form {
            if let problem = devices.problem {
                Section { Label(problem, systemImage: "exclamationmark.triangle").symbolRenderingMode(.multicolor) }
            }
            #if os(macOS)
            if let incoming = devices.incoming { Section { IncomingPairing(incoming: incoming) } }
            if let host = model.localHost { thisMac(host) }
            #endif
            if !devices.macs.isEmpty { pairedMacs }
            nearby
            byAddress
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding { devices.pairing != nil } set: { if !$0, devices.pairing != nil { devices.cancelPairing() } }) {
            PairingSheet()
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "this Mac")?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }, presenting: forgetting) { mac in
            Button("Forget", role: .destructive) { devices.forgetMac(mac.id) }
        } message: { _ in
            Text("Its agents carry on, but you won’t see them here until you pair again.")
        }
        .onAppear { if LaunchOptions.current.demo == .full { devices.fillWithDemo() } }
    }

    // MARK: This Mac

    #if os(macOS)
    @ViewBuilder private func thisMac(_ host: HostModel) -> some View {
        Section("This Mac") {
            Toggle(isOn: host.setting(\.allowsDevices)) {
                Text("Let my other devices connect")
                Text("Your iPhone, iPad and other Macs can see, start and answer this Mac’s agents, once you approve each one here.")
            }
        }
        if host.state.settings.allowsDevices {
            Section {
                if devices.addresses.isEmpty {
                    Text("This Mac isn’t on a network.").foregroundStyle(.secondary)
                }
                ForEach(devices.addresses, id: \.self) { address in
                    HStack {
                        Text(address).textSelection(.enabled)
                        Spacer()
                        CopyTextButton(text: address)
                    }
                }
            } header: {
                Text("Addresses")
            } footer: {
                footer("Devices on the same network find this Mac by themselves. From anywhere else, connect both to Tailscale and add this Mac by its Tailscale name or address.")
            }
        }
        if host.state.settings.allowsDevices || !devices.allowed.isEmpty {
            Section("Allowed devices") {
                if devices.allowed.isEmpty {
                    Text("None yet. Open Redcar on your iPhone, iPad or other Mac and choose this Mac under Devices.").foregroundStyle(.secondary)
                }
                ForEach(devices.allowed) { device in
                    LabeledContent {
                        Button("Remove…") { removing = device }
                    } label: {
                        Text(device.name)
                        Text(device.isConnected ? "Connected now" : device.lastSeen.map { "Last seen \($0.ago)" } ?? "Never connected")
                    }
                }
            }
            .confirmationDialog("Remove \(removing?.name ?? "this device")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, presenting: removing) { device in
                Button("Remove", role: .destructive) { devices.removeDevice(device.id) }
            } message: { _ in
                Text("It is cut off at once. To connect again it has to be approved again.")
            }
        }
    }
    #endif

    // MARK: Other Macs

    private var pairedMacs: some View {
        Section(macsTitle) {
            ForEach(devices.macs) { mac in
                LabeledContent {
                    Button("Forget…") { forgetting = mac }
                } label: {
                    Text(mac.name)
                    let state = connection(of: mac)
                    Text("\(Image(systemName: state.symbol)) \(state.words)").accessibilityLabel(state.words)
                    if let address = mac.address { Text(address) }
                }
            }
        }
    }

    private var macsTitle: String {
        #if os(macOS)
        "Other Macs I control"
        #else
        "My Macs"
        #endif
    }

    private func connection(of mac: DevicesModel.PairedMac) -> (words: String, symbol: String) {
        switch model.host(mac.id)?.connection {
        case .connected: ("Connected", "checkmark.circle")
        case .connecting: ("Connecting", "circle.dotted")
        case .lost(let reason): ("Can’t reach it. \(reason)", "wifi.slash")
        case nil: ("Not connected", "wifi.slash")
        }
    }

    private var nearby: some View {
        Section {
            let macs = devices.found.filter { !$0.isPaired }
            if macs.isEmpty {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Looking for Macs…").foregroundStyle(.secondary)
                }
            }
            ForEach(macs) { mac in
                LabeledContent(mac.name) {
                    Button("Pair…") { devices.pair(mac) }.accessibilityLabel("Pair with \(mac.name)")
                }
            }
        } header: {
            Text("Nearby")
        } footer: {
            footer("A Mac appears here when it is on the same network, Redcar is open on it, and “Let my other devices connect” is on. \(permission)")
        }
    }

    private var permission: String {
        #if os(macOS)
        "If yours doesn’t, check that Redcar is on in System Settings › Privacy & Security › Local Network, or add it by address."
        #else
        "If yours doesn’t, check that Local Network is on in Settings › Apps › Redcar, or add it by address."
        #endif
    }

    private var byAddress: some View {
        Section {
            HStack {
                TextField("Name or address", text: $address, prompt: Text(verbatim: "my-mac.example.ts.net"))
                    .labelsHidden()
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onSubmit(connect)
                Button("Connect", action: connect).disabled(address.trimmed.isEmpty)
            }
        } header: {
            Text("Add by address")
        } footer: {
            footer("For a Mac on Tailscale. Redcar on that Mac lists its addresses under Devices.")
        }
    }

    private func connect() {
        guard !address.trimmed.isEmpty else { return }
        devices.pairWithAddress(address.trimmed)
    }

    private func footer(_ text: String) -> some View {
        Text(text).frame(maxWidth: .infinity, alignment: .leading)
    }
}
