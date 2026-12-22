#if os(macOS)
import Foundation

/// Decides when to look at agents' folders again. An agent at work changes files all the time and looking
/// takes git a moment, so each gets a rest in between, and only a few are looked at at once.
@MainActor
final class FolderChecks<ID: Hashable & Sendable> {
    private let look: @MainActor (ID) async -> Void
    private let rest: Duration
    private var waiting: [ID] = []
    private var running: Set<ID> = []
    private var resting: [ID: ContinuousClock.Instant] = [:]
    private var alarm: Task<Void, Never>?
    private var isStopped = false
    private static var most: Int { 3 }

    init(rest: Duration = .seconds(1), look: @escaping @MainActor (ID) async -> Void) {
        self.rest = rest
        self.look = look
    }

    /// Looks at `id` soon, and once more if it is being looked at already: things may have changed since.
    /// With `isFirst` it goes before others, and with `atOnce` it doesn't wait for the rest to be over either.
    func ask(_ id: ID, isFirst: Bool = false, atOnce: Bool = false) {
        guard !isStopped else { return }
        if atOnce { resting[id] = nil }
        if isFirst || atOnce {
            waiting.removeAll { $0 == id }
            waiting.insert(id, at: 0)
        } else if !waiting.contains(id) {
            waiting.append(id)
        }
        next()
    }

    func stop() {
        isStopped = true
        waiting = []
        alarm?.cancel()
    }

    private func next() {
        let now = ContinuousClock.now
        resting = resting.filter { $0.value > now }
        while running.count < Self.most, let i = waiting.firstIndex(where: { !running.contains($0) && resting[$0] == nil }) {
            let id = waiting.remove(at: i)
            running.insert(id)
            Task {
                let started = ContinuousClock.now
                await look(id)
                running.remove(id)
                let ended = ContinuousClock.now
                // A folder that takes long to look at is looked at less often.
                resting[id] = ended + max(rest, (ended - started) * 4)
                next()
            }
        }
        alarm?.cancel()
        guard let first = waiting.compactMap({ resting[$0] }).min(), !isStopped else { return }
        alarm = Task { [weak self] in
            try? await Task.sleep(until: first)
            if !Task.isCancelled { self?.next() }
        }
    }
}
#endif
