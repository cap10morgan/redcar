import Foundation
import RedcarModel
import Synchronization

/// What waits to be sent to one device.
///
/// Answers always go out. Updates are held back only up to a limit: a device on a bad connection
/// that falls further behind gets the whole current state once it catches up, not a long history
/// of things that are no longer true.
final class Outbox: Sendable {
    struct Limits: Sendable {
        var updates = 300
        var bytes = 1024 * 1024
    }

    private enum Item {
        case update(Data)
        case answer(Data)
    }

    private struct State {
        var items: [Item] = []
        var updates = 0
        var bytes = 0
        /// The state as this device should see it, kept up to date for when it falls behind.
        var latest: HostState?
        var fellBehind = false
        var isClosed = false
    }

    private let state = Mutex(State())
    private let limits: Limits
    private let signal = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))

    init(limits: Limits = Limits()) { self.limits = limits }

    func send(_ update: HostUpdate) throws {
        let isBehind = state.withLock { state in
            if case .state(let new) = update { state.latest = new } else { state.latest?.apply(update) }
            // The state still to be sent will include this. A transcript isn't part of it, but
            // viewers load their open transcripts again whenever a whole state arrives.
            return state.fellBehind
        }
        guard !isBehind else { return }
        let frame: Data
        if case .state(let new) = update { frame = try Self.frame(new) } else { frame = try Wire.encode(HostMessage.update(update)) }
        // One huge entry in a transcript isn't worth the connection.
        guard frame.count <= LinkChannel.maxFrame else { return }
        state.withLock { state in
            guard !state.fellBehind, !state.isClosed else { return }
            let isFull = state.updates >= limits.updates || state.bytes + frame.count > limits.bytes
            if isFull, state.updates > 0, state.latest != nil {
                state.items.removeAll { if case .update = $0 { true } else { false } }
                state.updates = 0
                state.bytes = 0
                state.fellBehind = true
            } else {
                state.items.append(.update(frame))
                state.updates += 1
                state.bytes += frame.count
            }
        }
        signal.continuation.yield()
    }

    private static func frame(_ whole: HostState) throws -> Data {
        let frame = try Wire.encode(HostMessage.update(.state(whole)))
        guard frame.count > LinkChannel.maxFrame else { return frame }
        // Better without its history than not at all.
        var short = whole
        short.recent = []
        short.summaries = []
        return try Wire.encode(HostMessage.update(.state(short)))
    }

    func answer(_ message: HostMessage) throws {
        let frame = try Wire.encode(message)
        guard frame.count <= LinkChannel.maxFrame else { throw LinkError.frameTooLarge }
        state.withLock { if !$0.isClosed { $0.items.append(.answer(frame)) } }
        signal.continuation.yield()
    }

    /// The next message to send, or nil once closed or cancelled. For one sender.
    func next() async throws -> Data? {
        while true {
            enum Next { case frame(Data), whole(HostState), nothing, closed }
            let next: Next = state.withLock { state in
                if state.isClosed { return .closed }
                if !state.items.isEmpty {
                    switch state.items.removeFirst() {
                    case .answer(let frame): return .frame(frame)
                    case .update(let frame):
                        state.updates -= 1
                        state.bytes -= frame.count
                        return .frame(frame)
                    }
                }
                if state.fellBehind, let latest = state.latest {
                    // From here on updates queue up again, on top of exactly this state.
                    state.fellBehind = false
                    return .whole(latest)
                }
                return .nothing
            }
            switch next {
            case .frame(let frame): return frame
            case .whole(let latest): return try Self.frame(latest)
            case .closed: return nil
            case .nothing:
                var waiting = signal.stream.makeAsyncIterator()
                guard await waiting.next() != nil else { return nil }
            }
        }
    }

    func close() {
        state.withLock { state in
            state.isClosed = true
            state.items = []
            state.latest = nil
        }
        signal.continuation.finish()
    }
}
