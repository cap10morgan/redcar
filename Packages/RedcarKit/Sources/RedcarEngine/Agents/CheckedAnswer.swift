#if os(macOS)
import Foundation
import RedcarModel

/// A reply checked against what was asked.
enum CheckedAnswer: Hashable, Sendable {
    case yes(always: Bool)
    case no(reason: String?)
    case words(String, [Data])
    case choices([String: String])

    init(_ reply: Reply, to request: Agent.Request) throws {
        switch (request.kind, reply) {
        case (.permission(let permission), .allowAlways) where permission.alwaysRule == nil:
            throw HostError("Claude Code offers no rule for this, so it can’t always be allowed. Allow it once instead.")
        case (.permission, .allowAlways): self = .yes(always: true)
        case (.permission, .allow), (.plan, .allow), (.plan, .allowAlways): self = .yes(always: false)
        case (.permission, .deny(let reason)), (.plan, .deny(let reason)), (.questions, .deny(let reason)):
            self = .no(reason: reason?.trimmed.nonEmpty)
        case (.message, .allow), (.message, .allowAlways): self = .words("Yes.", [])
        case (.message, .deny(let reason)): self = .words(reason?.trimmed.nonEmpty ?? "No.", [])
        case (.questions(let questions), .answers(let given)):
            self = .choices(try Self.choices(given, for: questions))
        case (.message, .answers(let given)):
            self = .words(given.values.flatMap(\.self).joined(separator: "\n"), [])
        case (.questions, .text(let text, let images)), (.message, .text(let text, let images)),
             (.permission, .text(let text, let images)), (.plan, .text(let text, let images)):
            guard !text.trimmed.isEmpty || !images.isEmpty else { throw HostError("Write an answer first.") }
            self = .words(text, images)
        case (.start, _), (.place, _), (_, .start), (.questions, .allow), (.questions, .allowAlways), (.permission, .answers), (.plan, .answers):
            throw HostError("That isn’t an answer to what this agent asked.")
        }
    }

    /// Claude Code silently drops answers it can't match to a question, so check here.
    private static func choices(_ given: [String: [String]], for questions: [Agent.Question]) throws -> [String: String] {
        var answers: [String: String] = [:]
        for question in questions {
            let chosen = (given[question.text] ?? []).map(\.trimmed).filter { !$0.isEmpty }
            guard !chosen.isEmpty else { throw HostError("Answer every question, or write a message instead.") }
            answers[question.text] = chosen.joined(separator: ", ")
        }
        return answers
    }

    /// Whether the person said more than yes or no.
    var hasOwnWords: Bool {
        switch self {
        case .yes, .no(nil): false
        case .no, .words, .choices: true
        }
    }

    var images: [Data] { if case .words(_, let images) = self { images } else { [] } }

    var words: String {
        switch self {
        case .yes: "Yes."
        case .no(let reason): reason ?? "No."
        case .words(let text, _): text
        case .choices(let answers): answers.count == 1 ? answers.values.joined() : answers.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: "\n")
        }
    }

    /// The answer as a message that stands by itself, for a Claude that no longer remembers asking.
    func repeating(_ request: Agent.Request) -> String {
        switch request.kind {
        case .questions(let questions):
            let asked = questions.map { question in
                let options = question.options.map(\.label).joined(separator: " / ")
                let reply = if case .choices(let answers) = self { " My answer: \(answers[question.text] ?? "none")." } else { "" }
                return "“\(question.text)”" + (options.isEmpty ? "" : " (\(options))") + "." + reply
            }
            let whole = if case .choices = self { "" } else { " My answer: \(words)" }
            return "You asked me with AskUserQuestion: \(asked.joined(separator: " "))\(whole) Continue."
        case .permission(let permission):
            let what = "You asked to use \(permission.tool):\n\n\(permission.detail)\n\n"
            return if case .yes = self {
                what + "My answer: yes. The session was restarted in between, so it has not run. Do it now, even if you have to ask again."
            } else {
                what + "My answer: \(words) It has not run. Carry on without it."
            }
        case .plan(let plan):
            return if case .yes = self {
                "You asked me to approve this plan:\n\n\(plan)\n\nI approve it. Start on it now."
            } else {
                "You asked me to approve this plan:\n\n\(plan)\n\nNot yet. My answer: \(words)"
            }
        case .message, .start, .place:
            return words
        }
    }
}
#endif
