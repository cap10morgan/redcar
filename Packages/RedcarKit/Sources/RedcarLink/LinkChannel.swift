import Foundation
import Network
import Synchronization

/// Whole messages over one authenticated connection: a 4-byte big-endian length, then that many
/// bytes. A channel exists only once the peer has proved its key.
final class LinkChannel: Sendable {
    static let maxFrame = 16 * 1024 * 1024

    let peer: Fingerprint
    private let connection: NWConnection
    private let maxFrame: Int
    private let heard = Mutex(ContinuousClock.now)
    private let busyUntil = Mutex(ContinuousClock.now)

    private init(_ connection: NWConnection, peer: Fingerprint, maxFrame: Int) {
        self.connection = connection
        self.peer = peer
        self.maxFrame = maxFrame
    }

    /// Finishes the handshake, or throws and leaves the connection closed.
    static func open(_ connection: NWConnection, on queue: DispatchQueue, maxFrame: Int = LinkChannel.maxFrame, timeout: Duration) async throws -> LinkChannel {
        let ready = Promise<Void>()
        connection.stateUpdateHandler = { [weak connection] state in
            switch state {
            case .ready: ready.finish(.success(()))
            // Network would sit in `waiting` until the network changes; callers have their own
            // way of trying again.
            case .waiting(let error):
                let denied = connection?.currentPath?.unsatisfiedReason == .localNetworkDenied
                ready.finish(.failure(denied ? LinkError.localNetworkDenied : LinkError(error)))
            case .failed(let error): ready.finish(.failure(LinkError(error)))
            case .cancelled: ready.finish(.failure(LinkError.closed))
            default: break
            }
        }
        do {
            connection.start(queue: queue)
            try await withDeadline(timeout) { try await ready.value() }
            guard let peer = LinkTLS.peer(of: connection) else { throw LinkError.wrongKey }
            connection.stateUpdateHandler = nil
            return LinkChannel(connection, peer: peer, maxFrame: maxFrame)
        } catch {
            connection.stateUpdateHandler = nil
            connection.forceCancel()
            throw error
        }
    }

    /// When there was last a sign that the peer is there: something arrived from it, part of a
    /// large message included, or it took in part of a large message from us.
    var lastHeard: ContinuousClock.Instant { heard.withLock { $0 } }

    /// Since when the peer has had no reason to be silent. After a large message that is later than `lastHeard`: the last
    /// part of it is still on its way when the system has taken it, and nothing comes back before the peer has it all.
    var silentSince: ContinuousClock.Instant { max(lastHeard, busyUntil.withLock { $0 }) }

    /// Returns once the system took the data, so a slow peer slows its sender down. Call from one
    /// task at a time.
    func send(_ frame: Data) async throws {
        guard frame.count <= maxFrame else { throw LinkError.frameTooLarge }
        var rest = withUnsafeBytes(of: UInt32(frame.count).bigEndian) { Data($0) } + frame
        let start = ContinuousClock.now
        while rest.count > Self.piece {
            try await sendRaw(rest.prefix(Self.piece))
            rest = rest.dropFirst(Self.piece)
            // Photos can take a minute on a slow connection, and the peer has nothing to say until
            // it has all of them. More goes out only as it takes data in, so that counts. A small
            // message doesn't: the system takes those even if nobody is there any more.
            let now = ContinuousClock.now
            heard.withLock { $0 = now }
            // What is still on its way goes no slower than what came before it, and is less.
            busyUntil.withLock { $0 = now + min(start.duration(to: now), Self.longestTail) }
        }
        try await sendRaw(rest)
    }

    private static let piece = 256 * 1024
    /// So that a peer that is gone is noticed at some point.
    private static let longestTail = Duration.seconds(60)

    func sendRaw(_ bytes: Data) async throws {
        let sent = Promise<Void>()
        connection.send(content: bytes, completion: .contentProcessed { error in
            sent.finish(error.map { .failure(LinkError($0)) } ?? .success(()))
        })
        try await sent.value()
    }

    /// The next whole message. Call from one task at a time. Cancelling it ends the channel,
    /// because part of a message may have been read already.
    func receive() async throws -> Data {
        let length = try await read(atLeast: 4, atMost: 4).reduce(0) { $0 << 8 | Int($1) }
        guard length > 0, length <= maxFrame else {
            close()  // Nothing after a header like that can be trusted to line up.
            throw length > 0 ? LinkError.frameTooLarge : LinkError.badMessage
        }
        // The length is only a claim: memory grows with what arrives, not with what is announced.
        var frame = Data()
        while frame.count < length {
            frame.append(try await read(atLeast: 1, atMost: min(length - frame.count, Self.piece)))
        }
        return frame
    }

    private func read(atLeast: Int, atMost: Int) async throws -> Data {
        let arrived = Promise<Data>()
        connection.receive(minimumIncompleteLength: atLeast, maximumLength: atMost) { data, _, _, error in
            if let data, data.count >= atLeast { arrived.finish(.success(data)) }
            else { arrived.finish(.failure(error.map { LinkError($0) } ?? .closed)) }
        }
        do {
            let data = try await arrived.value()
            heard.withLock { $0 = .now }
            return data
        } catch {
            // Not `close()`: a last message, such as a "no" while pairing, may still be on its way.
            if error is CancellationError { finish() }
            throw error
        }
    }

    /// Ends the connection now. Anything still waiting to be sent is dropped.
    func close() { connection.forceCancel() }

    /// Ends the connection after what was already sent, so that a last message isn't lost.
    func finish() {
        connection.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [connection] _ in
            connection.cancel()
        })
        // A peer that stopped reading must not keep this open.
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) { [connection] in connection.forceCancel() }
    }
}
