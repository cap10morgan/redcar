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
        /// Whether someone there chose to add a device, so that pairing can work right now.
        var acceptsPairing = true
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
        /// There was nothing to do.
        case alreadyConnected(name: String)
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
    /// What someone is typing to add a Mac. Emptied once it has led to one.
    var address = ""
    // Only on a Mac:
    var allowed: [AllowedDevice] = []
    var incoming: Incoming?
    /// Names and addresses other devices can use to reach this Mac.
    var addresses: [String] = []
    /// Whether this Mac takes new devices right now.
    var isAcceptingDevices = false
    // Everywhere:
    var problem: String?
    /// Set while nothing works until the person agrees to try again.
    var tryAgain: (() -> Void)?

    /// The screens showing all this. A Mac can have two: its window and Settings.
    @ObservationIgnored private var screens: Set<UUID> = []

    func appeared(_ screen: UUID) {
        screens.insert(screen)
        setLookingForMacs(true)
    }

    func disappeared(_ screen: UUID) {
        screens.remove(screen)
        guard screens.isEmpty else { return }
        setLookingForMacs(false)
        setAcceptingDevices(false)
    }

    // Set by `LinkController`, or by the demo, which makes up what they lead to.
    /// True while a screen shows `found`.
    var setLookingForMacs: (Bool) -> Void = { _ in }
    var setAcceptingDevices: (Bool) -> Void = { _ in }
    var pair: (FoundMac) -> Void = { _ in }
    var pairWithAddress: (String) -> Void = { _ in }
    var confirmCode: () -> Void = {}
    var cancelPairing: () -> Void = {}
    var forgetMac: (UUID) -> Void = { _ in }
    var answerIncoming: (_ approve: Bool) -> Void = { _ in }
    var removeDevice: (UUID) -> Void = { _ in }
}
