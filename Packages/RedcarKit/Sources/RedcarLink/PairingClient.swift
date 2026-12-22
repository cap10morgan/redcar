import Foundation
import Network
import Synchronization

/// The new device's side of pairing.
public struct PairingClient: Sendable {
    private let identity: DeviceIdentity
    private let name: String
    private let connected: Set<UUID>
    private let timing: Pairing.Timing

    /// `name` is what the Mac will call this device. The Macs in `connected` aren't paired with
    /// again, whatever address leads to them.
    public init(identity: DeviceIdentity, name: String, connected: Set<UUID>) { self.init(identity: identity, name: name, connected: connected, timing: .init()) }

    init(identity: DeviceIdentity, name: String, connected: Set<UUID> = [], timing: Pairing.Timing = .init()) {
        self.identity = identity
        self.connected = connected
        self.name = Pairing.displayName(name)
        self.timing = timing
    }

    /// Pairs with a Mac found nearby. See `pair(with:confirm:)`.
    public func pair(with mac: UUID, foundBy finder: MacFinder, confirm: @escaping ConfirmCode) async throws -> TrustStore.Mac {
        guard let endpoint = finder.pairingEndpoints(of: mac).first else { throw LinkError.nothingListening }
        return try await pair(with: endpoint, confirm: confirm)
    }

    /// Pairs with the Mac at an address a person typed. Returns the Mac to keep once both people
    /// have confirmed. Cancelling the task ends it at once, on both sides.
    public func pair(with address: MacAddress, confirm: @escaping ConfirmCode) async throws -> TrustStore.Mac {
        var mac = try await pair(with: address.endpoint(defaultPort: LinkPort.pairing), confirm: confirm)
        // The typed port was for pairing. The Mac has told us the one for the link.
        mac.address = address.host
        return mac
    }

    func pair(with endpoint: NWEndpoint, confirm: @escaping ConfirmCode) async throws -> TrustStore.Mac {
        let queue = DispatchQueue(label: "redcar.pairing.device")
        let parameters = try LinkTLS.parameters(identity: identity, queue: queue) { _ in true }
        let channel = try await LinkChannel.open(NWConnection(to: endpoint, using: parameters), on: queue, maxFrame: Pairing.maxFrame, timeout: timing.greeting)
        do {
            let mac = try await run(over: channel, confirm: confirm)
            channel.close()
            return mac
        } catch {
            // Lets a last "no" get out.
            channel.finish()
            try Task.checkCancellation()
            throw error
        }
    }

    private func run(over channel: LinkChannel, confirm: @escaping ConfirmCode) async throws -> TrustStore.Mac {
        let me = identity.fingerprint
        guard channel.peer != me else { throw LinkError.thisIsMe }
        guard !connected.contains(channel.peer.id) else { throw LinkError.alreadyConnected(channel.peer.id) }
        let (code, hostName) = try await withDeadline(timing.greeting) { [name] in
            try await channel.send(.hello(version: Pairing.version, name: name))
            guard case .offer(let hostName, let commitment) = try await channel.receivePairing() else { throw LinkError.badMessage }
            let nonce = Pairing.newNonce()
            try await channel.send(.nonce(nonce))
            guard case .nonce(let hostNonce) = try await channel.receivePairing() else { throw LinkError.badMessage }
            // Otherwise the host could have picked its nonce after seeing ours, trying values
            // until the code came out as it wanted.
            guard hostNonce.count == Pairing.nonceSize, commitment == Pairing.commitment(host: channel.peer, device: me, hostNonce: hostNonce) else { throw LinkError.cheated }
            return (Pairing.code(host: channel.peer, device: me, hostNonce: hostNonce, deviceNonce: nonce, hostName: hostName, deviceName: name), hostName)
        }
        let shownName = Pairing.displayName(hostName)
        let saidYes = Mutex(false)
        return try await withDeadline(timing.comparing) {
            try await withThrowingTaskGroup(of: TrustStore.Mac?.self) { group in
                group.addTask {
                    let isMatch = await confirm(code, shownName)
                    try Task.checkCancellation()
                    if isMatch { saidYes.withLock { $0 = true } }
                    try await channel.send(.answer(isMatch))
                    guard isMatch else { throw LinkError.declinedHere }
                    return nil
                }
                group.addTask {
                    while true {
                        switch try await channel.receivePairing() {
                        case .answer(true): continue
                        case .answer(false): throw LinkError.declinedThere
                        case .done(_, let port, let addresses):
                            // Pinning needs our own person's yes, whatever the other side says.
                            guard saidYes.withLock({ $0 }) else { throw LinkError.cheated }
                            return TrustStore.Mac(key: channel.peer, name: shownName, knownAddresses: addresses, port: port)
                        default: throw LinkError.badMessage
                        }
                    }
                }
                defer { group.cancelAll() }
                while let result = try await group.next() { if let mac = result { return mac } }
                throw LinkError.closed
            }
        }
    }
}
