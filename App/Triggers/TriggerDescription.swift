import Observation
import RedcarModel

/// A trigger described in words, and Claude writing it.
@MainActor
@Observable
final class TriggerDescription {
    var text = ""
    private(set) var problem: String?
    /// What Claude wrote, until it is on screen to be reviewed.
    private(set) var draft: TriggerDraft?
    private var writing: Task<Void, Never>?

    var isWriting: Bool { writing != nil }

    func write(on host: HostModel) {
        let sentence = text.withoutPadding
        guard !sentence.isEmpty, writing == nil else { return }
        problem = nil
        writing = Task {
            do {
                let result = try await host.perform(.draftTrigger(sentence, revising: nil))
                guard !Task.isCancelled else { return }
                if case .draft(let written) = result { draft = written }
            } catch {
                guard !Task.isCancelled else { return }
                problem = error.localizedDescription
            }
            writing = nil
        }
    }

    func cancel() {
        writing?.cancel()
        writing = nil
    }

    /// Hands over the draft and starts afresh.
    func takeDraft() -> TriggerDraft? {
        guard let draft else { return nil }
        self.draft = nil
        text = ""
        return draft
    }
}
