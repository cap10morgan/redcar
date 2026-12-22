import Foundation
import RedcarModel
import Synchronization

/// Remembers one device's commands, so that a command sent again because the connection broke
/// before its answer arrived is answered again and not carried out again.
final class CommandLedger: Sendable {
    final class Entry: Sendable {
        let answer = Promise<HostMessage>()
        fileprivate let task = Mutex<Task<Void, Never>?>(nil)
        fileprivate func cancel() { task.withLock { $0 }?.cancel() }
    }

    private struct State {
        var entries: [UUID: Entry] = [:]
        var order: [UUID] = []
        var isClosed = false
    }

    private let state = Mutex(State())
    /// A device sends a command again within seconds, so this is far more than it can need.
    private static let limit = 1000

    /// The entry for `id`, starting `work` if it is new. Nil once the device was removed.
    func entry(for id: UUID, work: @escaping @Sendable () async -> HostMessage) -> Entry? {
        let entry = Entry()
        let known: Entry? = state.withLock { state in
            if state.isClosed { return nil }
            if let known = state.entries[id] { return known }
            state.entries[id] = entry
            state.order.append(id)
            if state.order.count > Self.limit { state.entries[state.order.removeFirst()] = nil }
            return entry
        }
        guard let known, known === entry else { return known }
        // Started at once, so that commands reach the host in the order they arrived.
        let task = Task.immediate { entry.answer.finish(.success(await work())) }
        entry.task.withLock { $0 = task }
        if state.withLock({ $0.isClosed }) { entry.cancel() }
        return entry
    }

    func cancel(_ id: UUID) { state.withLock { $0.entries[id] }?.cancel() }

    /// The device was removed: stop what it started and take nothing more from it.
    func close() {
        let entries = state.withLock { state in
            state.isClosed = true
            defer { state.entries = [:] }
            return Array(state.entries.values)
        }
        for entry in entries { entry.cancel() }
    }

    var isClosed: Bool { state.withLock(\.isClosed) }
}
