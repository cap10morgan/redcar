import Foundation
import Observation
import RedcarModel

// What someone is writing belongs to the host, not to the views that show it. So changing screens,
// a failed send or a lost connection loses none of it.

/// The message being written to one agent.
@MainActor
@Observable
final class MessageModel {
    var draft: AgentDraft { didSet { saveSoon() } }
    var problem: String?
    /// On its way, and kept until the host has it.
    private var sending: AgentDraft?
    var isSending: Bool { sending != nil }
    /// Whether a composer is there to show `problem`.
    @ObservationIgnored var isOnScreen = false

    @ObservationIgnored private let agent: Agent.ID
    @ObservationIgnored private let host: UUID
    @ObservationIgnored private let storage: DraftStorage
    @ObservationIgnored private var saving: Task<Void, Never>?

    init(agent: Agent.ID, host: UUID, storage: DraftStorage = .standard) {
        self.agent = agent
        self.host = host
        self.storage = storage
        draft = storage.load(host: host, agent: agent)
    }

    /// Adds to the end of what is there. Kept at once, because it may exist nowhere else by now.
    func add(_ more: AgentDraft) {
        draft = draft.followed(by: more)
        save()
    }

    /// `requestID` is the question this answers, if it answers one.
    @discardableResult
    func send(answering requestID: String?, on host: HostModel) -> Task<Void, Never>? {
        guard !draft.isEmpty, !isSending else { return nil }
        let message = draft.withoutUnfinished
        sending = message
        problem = nil
        draft = AgentDraft(unfinished: draft.unfinished)
        return Task {
            defer { save() }
            do {
                _ = try await host.perform(.reply(agent, .text(message.message, images: message.images.map(\.data)), requestID: requestID))
                sending = nil
            } catch {
                sending = nil
                draft = message.followed(by: draft)
                problem = error.localizedDescription
                if !isOnScreen {
                    host.problem = "Your message to “\(host.agent(agent)?.title ?? "the agent")” wasn’t sent. It is back in its message box. \(error.localizedDescription)"
                }
            }
        }
    }

    func save() {
        saving?.cancel()
        saving = nil
        storage.save(sending?.followed(by: draft) ?? draft, host: host, agent: agent)
    }

    private func saveSoon() {
        saving?.cancel()
        saving = Task {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { save() }
        }
    }
}

/// The answer being given to one request.
@MainActor
@Observable
final class AnswerModel {
    var choices = QuestionAnswers()
    /// A plain answer, the reason for a no, or what to change in a plan.
    var words = ""
    private(set) var isSending = false
    private(set) var problem: String?
    /// How many cards show this, and with it `problem`.
    @ObservationIgnored var cards = 0

    @ObservationIgnored let agent: Agent.ID
    @ObservationIgnored let request: String

    init(agent: Agent.ID, request: String) {
        self.agent = agent
        self.request = request
    }

    /// Everything typed, without the choices. Nil if there is nothing.
    var typed: String? {
        let all = (choices.words.values + [words]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }

    func clear() {
        choices = QuestionAnswers()
        words = ""
    }

    @discardableResult
    func send(_ reply: Reply, on host: HostModel) -> Task<Void, Never>? {
        guard !isSending else { return nil }
        isSending = true
        problem = nil
        return Task {
            defer { isSending = false }
            do {
                try await deliver(reply, on: host)
                // Normally the request goes away now. If it doesn't, let the person try again.
                try? await Task.sleep(for: .seconds(3))
            } catch {
                problem = error.localizedDescription
                if !host.isOpen(self) || cards == 0 {
                    host.problem = "Your answer to “\(host.agent(agent)?.title ?? "the agent")” wasn’t sent. \(error.localizedDescription)"
                }
            }
        }
    }

    /// For the sheet that sends the answer and shows any failure itself.
    func sendNow(_ reply: Reply, on host: HostModel) async throws {
        isSending = true
        defer { isSending = false }
        try await deliver(reply, on: host)
    }

    private func deliver(_ reply: Reply, on host: HostModel) async throws {
        do {
            _ = try await host.perform(.reply(agent, reply, requestID: request))
            clear()
        } catch {
            if !host.isOpen(self) { host.keepWords(of: self) }
            throw error
        }
    }
}
