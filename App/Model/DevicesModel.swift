import Foundation
import Observation
import RedcarModel

/// Finding and pairing with other devices, as the UI sees it. `LinkController` drives it.
@MainActor
@Observable
final class DevicesModel {
    /// A Mac running Redcar that was found on the network or added by address.
    struct FoundMac: Identifiable, Hashable {
        var id: String
        var name: String
        var isPaired: Bool
    }

    /// A Mac this device is paired with.
    struct PairedMac: Identifiable, Hashable {
        var id: UUID
        var name: String
        /// A name or address to use when it isn't found nearby, for example over Tailscale.
        var address: String?
    }

    /// A device allowed to control this Mac.
    struct AllowedDevice: Identifiable, Hashable {
        var id: UUID
        var name: String
        var lastSeen: Date?
        var isConnected: Bool
    }

    enum Pairing: Equatable {
        case connecting(name: String)
        /// Both screens show `code`; the person checks that they match.
        case compare(name: String, code: String)
        case waitingForMac(name: String)
        case failed(String)
    }

    /// Someone wants to pair with this Mac.
    struct Incoming: Identifiable, Hashable {
        var id: UUID
        var name: String
        var code: String
    }

    var found: [FoundMac] = []
    var macs: [PairedMac] = []
    var pairing: Pairing?
    // Only on a Mac:
    var allowed: [AllowedDevice] = []
    var incoming: Incoming?
    /// Names and addresses other devices can use to reach this Mac.
    var addresses: [String] = []
    var problem: String?

    // Set by `LinkController`; the demo leaves them doing nothing.
    var pair: (FoundMac) -> Void = { _ in }
    var pairWithAddress: (String) -> Void = { _ in }
    var confirmCode: () -> Void = {}
    var cancelPairing: () -> Void = {}
    var forgetMac: (UUID) -> Void = { _ in }
    var answerIncoming: (_ approve: Bool) -> Void = { _ in }
    var removeDevice: (UUID) -> Void = { _ in }
}
