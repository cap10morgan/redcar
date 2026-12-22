import Foundation
import Synchronization

/// A value that arrives once, from anywhere, and that any number of tasks can wait for.
/// A cancelled waiter returns at once, whatever became of the work it waited for. That is what
/// keeps callback APIs and lost connections from hanging anyone.
final class Promise<Value: Sendable>: Sendable {
    private struct State {
        var result: Result<Value, any Error>?
        var waiters: [UUID: CheckedContinuation<Value, any Error>] = [:]
    }

    private let state = Mutex(State())

    /// Only the first result counts.
    func finish(_ result: Result<Value, any Error>) {
        let waiters = state.withLock { state in
            guard state.result == nil else { return [CheckedContinuation<Value, any Error>]() }
            state.result = result
            defer { state.waiters = [:] }
            return Array(state.waiters.values)
        }
        for waiter in waiters { waiter.resume(with: result) }
    }

    var isFinished: Bool { state.withLock { $0.result != nil } }

    func value() async throws -> Value {
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let ready: Result<Value, any Error>? = state.withLock { state in
                    if let result = state.result { return result }
                    // Checked under the lock: `onCancel` either ran already or will find us.
                    if Task.isCancelled { return .failure(CancellationError()) }
                    state.waiters[id] = continuation
                    return nil
                }
                if let ready { continuation.resume(with: ready) }
            }
        } onCancel: {
            state.withLock { $0.waiters.removeValue(forKey: id) }?.resume(throwing: CancellationError())
        }
    }
}

/// A yes or no that a person still has to give. See `ConfirmCode`.
public final class Decision: Sendable {
    private let promise = Promise<Bool>()
    public init() {}
    public func decide(_ yes: Bool) { promise.finish(.success(yes)) }
    /// No if nobody decided before the surrounding task was cancelled.
    public func value() async -> Bool { (try? await promise.value()) ?? false }
}

/// Runs `work`, cancelling it after `limit`. `work` must end when cancelled.
func withDeadline<T: Sendable>(_ limit: Duration, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await work() }
        group.addTask {
            try await Task.sleep(for: limit)
            return nil
        }
        defer { group.cancelAll() }
        guard let first = try await group.next(), let value = first else { throw LinkError.timedOut }
        return value
    }
}
