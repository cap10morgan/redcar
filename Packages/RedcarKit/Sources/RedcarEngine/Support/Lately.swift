#if os(macOS)
/// Answers to slow questions, kept for a moment, so that ten agents that need the same one ask once.
@MainActor
final class Lately<Question: Hashable & Sendable, Answer: Sendable> {
    private var known: [Question: (answer: Task<Answer, any Error>, at: ContinuousClock.Instant)] = [:]
    private let keeps: Duration

    init(keeps: Duration) { self.keeps = keeps }

    /// Goes on asking also if whoever asked first doesn't need it any more. A failure isn't kept.
    func ask(_ question: Question, _ find: @escaping @Sendable () async throws -> Answer) async throws -> Answer {
        if let known = known[question], known.at + keeps > .now { return try await known.answer.value }
        let answer = Task { try await find() }
        known[question] = (answer, .now)
        do {
            return try await answer.value
        } catch {
            if known[question]?.answer == answer { known[question] = nil }
            throw error
        }
    }

    func forget() { known = [:] }
}
#endif
