import Foundation
import Network
import Security

/// Why a connection or a pairing didn't work.
public enum LinkError: Error, Equatable, Sendable {
    /// Both sides speak, but not the same version. Whoever is older has to update.
    public enum Outdated: Equatable, Sendable { case thisDevice, thatMac }

    case closed
    case timedOut
    /// The name doesn't exist, or the Mac isn't on this network.
    case notFound
    /// Something is at that address, but Redcar isn't listening there.
    case nothingListening
    case unreachable
    /// The system blocks this app from the local network.
    case localNetworkDenied
    /// The Mac finished its half of the handshake and then refused this device's key.
    case notAllowed
    /// Whoever answered doesn't hold the key this device pinned when pairing.
    case wrongKey
    case outdated(Outdated)
    case frameTooLarge
    case badMessage
    /// The key can't be used, or can't be read from the Keychain. In words.
    case identity(String)

    // Pairing only.
    case declinedHere
    case declinedThere
    case busy
    case tooManyAttempts
    /// The other side broke the pairing rules, which an honest Redcar never does.
    case cheated
    case thisIsMe
    /// Pairing would only start over with a Mac that this device is using.
    case alreadyConnected(UUID)

    init(_ error: any Error) {
        switch error {
        case let error as LinkError: self = error
        case is DecodingError: self = .badMessage
        case let error as NWError: self.init(network: error)
        default: self = .closed
        }
    }

    private init(network error: NWError) {
        switch error {
        // In TLS 1.3 the server judges the client's key last, so this alert means that it proved
        // who it is and then turned us away. See `LinkTLS`.
        case .tls(errSSLPeerBadCert): self = .notAllowed
        case .posix(.ECONNREFUSED): self = .nothingListening
        case .posix(.ENETDOWN), .posix(.ENETUNREACH), .posix(.EHOSTUNREACH), .posix(.EHOSTDOWN), .posix(.EADDRNOTAVAIL): self = .unreachable
        case .posix(.ETIMEDOUT): self = .timedOut
        case .dns(Self.dnsPolicyDenied): self = .localNetworkDenied
        case .dns: self = .notFound
        default: self = .closed
        }
    }

    /// kDNSServiceErr_PolicyDenied: the person turned off Local Network for this app.
    static let dnsPolicyDenied: DNSServiceErrorType = -65570

    /// When several routes to a Mac fail, the one that says most about what to do wins.
    var weight: Int {
        switch self {
        case .notAllowed: 9
        case .outdated: 8
        case .identity: 7
        case .localNetworkDenied: 6
        case .wrongKey: 5
        case .nothingListening: 4
        case .badMessage, .frameTooLarge: 3
        case .timedOut, .closed: 2
        case .unreachable: 1
        default: 0
        }
    }

    /// Ready to show. `mac` is what the person calls the other side.
    public func words(for mac: String) -> String {
        switch self {
        case .closed: "The connection to \(mac) ended."
        case .timedOut: "\(mac) didn’t answer."
        case .notFound: "Couldn’t find \(mac). It may be asleep, or on another network."
        case .nothingListening: "\(mac) is there, but Redcar isn’t accepting connections on it."
        case .unreachable: "Can’t reach \(mac) from this network."
        case .localNetworkDenied: Self.localNetworkWords
        case .notAllowed: "\(mac) no longer allows this device. Pair again to use it."
        case .wrongKey: "Something else answered in place of \(mac). If you reset Redcar on that Mac, pair again."
        case .outdated(.thisDevice): "\(mac) has a newer Redcar. Update Redcar on this device."
        case .outdated(.thatMac): "\(mac) has an older Redcar. Update Redcar there."
        case .frameTooLarge: "That is too large to send."
        case .badMessage: "\(mac) sent something Redcar doesn’t understand."
        case .identity(let words): words
        case .declinedHere: "You said the numbers don’t match, so nothing was paired."
        case .declinedThere: "Pairing was declined on \(mac)."
        case .busy: "\(mac) is pairing with another device. Try again in a moment."
        case .tooManyAttempts: "Too many devices tried to pair, so pairing was turned off. Turn it on again if you still want to add one."
        case .cheated: "\(mac) didn’t follow the pairing steps, so nothing was paired. Someone may be interfering with this network."
        case .thisIsMe: "That is this Mac."
        case .alreadyConnected: "\(mac) is already connected."
        }
    }

    /// The same while pairing, where the way out is often a different one.
    public func pairingWords(for mac: String) -> String {
        switch self {
        case .nothingListening: "\(mac) isn’t taking new devices right now. On that Mac, open Devices and choose to add a device, then try again."
        case .closed: "\(mac) stopped pairing. Try again."
        case .timedOut: "Nobody answered on \(mac) in time. Try again."
        case .badMessage: "\(mac) answered, but not like Redcar does."
        default: words(for: mac)
        }
    }

    static var localNetworkWords: String {
        #if os(macOS)
        "Redcar isn’t allowed to use your local network. Turn it on in System Settings › Privacy & Security › Local Network."
        #else
        "Redcar isn’t allowed to use your local network. Turn it on in Settings › Privacy & Security › Local Network."
        #endif
    }
}
