import Foundation

extension DevicesModel {
    /// Pairing that plays out as a real one does, and for the full demo made-up devices.
    func playDemo(_ demo: LaunchOptions.Demo) {
        if demo == .full { fillWithDemo() }
        #if os(macOS)
        addresses = ["mac-studio.example.ts.net", "192.168.1.20"]
        setAcceptingDevices = { [weak self] isOn in
            self?.isAcceptingDevices = isOn
            guard isOn else { return }
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.isAcceptingDevices, self.incoming == nil else { return }
                self.incoming = Self.visitor()
            }
        }
        #endif
        pair = { [weak self] mac in self?.playPairing(with: mac.name) }
        pairWithAddress = { [weak self] address in self?.playPairing(with: address) }
        cancelPairing = { [weak self] in self?.pairing = nil }
        confirmCode = { [weak self] in
            guard let self, case .compare(let name, _) = pairing else { return }
            pairing = .waitingForMac(name: name)
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard self.pairing == .waitingForMac(name: name) else { return }
                self.pairing = nil
                self.address = ""
                self.macs.append(PairedMac(id: UUID(), name: name, address: nil))
                self.found = self.found.map { $0.name == name ? FoundMac(id: $0.id, name: name, isPaired: true) : $0 }
            }
        }
        forgetMac = { [weak self] id in self?.macs.removeAll { $0.id == id } }
        removeDevice = { [weak self] id in self?.allowed.removeAll { $0.id == id } }
        answerIncoming = { [weak self] approve in
            guard let self, let incoming else { return }
            if approve { allowed.append(AllowedDevice(id: incoming.id, name: incoming.name, lastSeen: .now, isConnected: true)) }
            self.incoming = nil
            isAcceptingDevices = false
        }
    }

    private func fillWithDemo() {
        guard found.isEmpty, macs.isEmpty, allowed.isEmpty else { return }
        found = [FoundMac(id: "studio", name: "Mac Studio", isPaired: true), FoundMac(id: "book", name: "Sam’s MacBook Air", isPaired: false)]
        macs = [PairedMac(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000C2") ?? UUID(), name: "Office Mac mini", address: "office-mini.example.ts.net")]
        #if os(macOS)
        allowed = [
            AllowedDevice(id: UUID(), name: "Sam’s iPhone", lastSeen: .now, isConnected: true),
            AllowedDevice(id: UUID(), name: "Sam’s iPad", lastSeen: .now.addingTimeInterval(-90_000), isConnected: false),
        ]
        isAcceptingDevices = true
        incoming = Self.visitor()
        #endif
    }

    private static func visitor() -> Incoming { Incoming(id: UUID(), name: "Alex’s iPad", code: "482913") }

    private func playPairing(with name: String) {
        pairing = .connecting(name: name)
        Task {
            try? await Task.sleep(for: .seconds(1))
            guard pairing == .connecting(name: name) else { return }
            pairing = .compare(name: name, code: "605217")
        }
    }
}
