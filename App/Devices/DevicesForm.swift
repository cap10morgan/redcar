import RedcarModel
import SwiftUI

/// Everything about connecting this device with others. Used by the Devices screen and,
/// on a Mac, by Settings.
struct DevicesForm: View {
    @Environment(AppModel.self) private var model
    @Environment(DevicesModel.self) private var devices
    @State private var id = UUID()
    @State private var isLookingLong = false
    @State private var forgetting: DevicesModel.PairedMac?
    @State private var removing: DevicesModel.AllowedDevice?

    var body: some View {
        @Bindable var devices = devices
        Form {
            if let problem = devices.problem {
                Section {
                    ProblemLabel(problem)
                    if let tryAgain = devices.tryAgain { Button("Try Again", action: tryAgain) }
                }
            }
            if devices.tryAgain == nil {
                #if os(macOS)
                if let incoming = devices.incoming { Section { IncomingPairing(incoming: incoming) } }
                if let host = model.localHost { thisMac(host) }
                #endif
                if !devices.macs.isEmpty { pairedMacs }
                nearby
                byAddress($devices.address)
            }
        }
        .formStyle(.grouped)
        .sheet(isPresented: Binding { devices.pairing != nil } set: { if !$0, devices.pairing != nil { devices.cancelPairing() } }) {
            PairingSheet()
        }
        .confirmationDialog("Forget \(forgetting?.name ?? "this Mac")?", isPresented: Binding { forgetting != nil } set: { if !$0 { forgetting = nil } }, titleVisibility: .visible, presenting: forgetting) { mac in
            Button("Forget", role: .destructive) { devices.forgetMac(mac.id) }
        } message: { _ in
            Text("Its agents carry on, but you won’t see them here until you pair again.")
        }
        .onAppear {
            if let demo = LaunchOptions.current.demo { devices.playDemo(demo) }
            devices.appeared(id)
        }
        .onDisappear { devices.disappeared(id) }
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
                        CopyButton(text: address, name: address)
                    }
                }
            } header: {
                Text("Addresses")
            } footer: {
                footer("Devices on the same network find this Mac by themselves. From anywhere else, connect both to Tailscale and add this Mac by its Tailscale name or address.")
            }
        }
        if host.state.settings.allowsDevices || !devices.allowed.isEmpty {
            Section {
                ForEach(devices.allowed) { device in
                    LabeledContent {
                        Button("Remove…") { removing = device }
                    } label: {
                        Text(device.name)
                        Text(device.isConnected ? "Connected now" : device.lastSeen.map { "Last seen \(TimeWords.ago($0))" } ?? "Never connected")
                    }
                }
                if host.state.settings.allowsDevices { addDevice }
            } header: {
                Text("Allowed devices")
            }
            .confirmationDialog("Remove \(removing?.name ?? "this device")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { device in
                Button("Remove", role: .destructive) { devices.removeDevice(device.id) }
            } message: { _ in
                Text("It is cut off at once. To connect again it has to be approved again.")
            }
        }
    }
    #endif

    #if os(macOS)
    /// Strangers can talk to this Mac only while this is on.
    private var addDevice: some View {
        LabeledContent {
            if devices.isAcceptingDevices {
                Button("Stop") { devices.setAcceptingDevices(false) }
            } else {
                Button("Add a Device…") { devices.setAcceptingDevices(true) }
            }
        } label: {
            if devices.isAcceptingDevices {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for a device…")
                }
                Text("Open Redcar on it and choose this Mac under Devices. Keep this window open.")
            } else {
                Text(devices.allowed.isEmpty ? "No devices yet" : "Add another")
                Text("Your iPhone, iPad or another Mac with Redcar on it.")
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
        case .notAllowed(let reason): (reason, "lock")
        case nil: ("Not connected", "wifi.slash")
        }
    }

    private var nearby: some View {
        Section {
            let macs = devices.found.filter { !$0.isPaired }
            if macs.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Looking for Macs…")
                    }
                    if isLookingLong, devices.found.isEmpty {
                        Text("None found yet. Check that Redcar is on in \(localNetworkSetting), or add the Mac by address.").font(.callout)
                    }
                }
                .foregroundStyle(.secondary)
                .task {
                    isLookingLong = false
                    isLookingLong = (try? await Task.sleep(for: .seconds(8))) != nil
                }
            }
            ForEach(macs) { mac in
                LabeledContent {
                    Button("Pair…") { devices.pair(mac) }
                        .accessibilityLabel("Pair with \(mac.name)")
                        .disabled(!mac.acceptsPairing)
                } label: {
                    Text(mac.name)
                    if !mac.acceptsPairing { Text("Choose Devices › Add a Device on that Mac first.") }
                }
            }
        } header: {
            Text("Nearby")
        } footer: {
            footer("Macs on this network with Redcar open and “Let my other devices connect” turned on.")
        }
    }

    private var localNetworkSetting: String {
        #if os(macOS)
        "System Settings › Privacy & Security › Local Network"
        #else
        "Settings › Privacy & Security › Local Network"
        #endif
    }

    private func byAddress(_ address: Binding<String>) -> some View {
        Section {
            HStack {
                TextField("Name or address", text: address, prompt: Text(verbatim: "my-mac.example.ts.net"))
                    .labelsHidden()
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onSubmit(connect)
                Button("Connect", action: connect).disabled(devices.address.withoutPadding.isEmpty)
            }
        } header: {
            Text("Add by address")
        } footer: {
            footer("For a Mac on Tailscale. Redcar on that Mac lists its addresses under Devices.")
        }
    }

    private func connect() {
        guard !devices.address.withoutPadding.isEmpty else { return }
        devices.pairWithAddress(devices.address.withoutPadding)
    }

    private func footer(_ text: String) -> some View {
        Text(text).frame(maxWidth: .infinity, alignment: .leading)
    }
}
