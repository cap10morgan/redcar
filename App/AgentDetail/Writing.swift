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
    /// What nobody knows yet, or ever, whether it arrived.
    private(set) var unconfirmed: [Unconfirmed]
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
        unconfirmed = storage.loadUnconfirmed(host: host, agent: agent)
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
        let copies = host.count(of: { $0 == message.message }, saidTo: agent, since: .now) + unconfirmed.count { $0.draft.message == message.message }
        let aside = Unconfirmed(draft: message, copies: copies)
        return Task {
            do {
                _ = try await host.perform(.reply(agent, .text(message.message, images: message.images.map(\.data)), requestID: requestID))
                sending = nil
                save()
            } catch let error as UnconfirmedError {
                sending = nil
                await settle(aside, on: host, outcome: error.outcome)
            } catch {
                sending = nil
                takeBack(message, because: error, on: host)
            }
        }
    }

    private func takeBack(_ message: AgentDraft, because error: any Error, on host: HostModel) {
        draft = message.followed(by: draft)
        save()
        problem = error.localizedDescription
        if !isOnScreen {
            host.problem = "Your message to “\(title(on: host))” wasn’t sent. It is back in its message box. \(error.localizedDescription)"
        }
    }

    private func title(on host: HostModel) -> String { host.agent(agent)?.title ?? "the agent" }

    // MARK: Not known whether it arrived

    /// Keeps a message aside until the host says what became of it. Returns why it isn't there now: another
    /// `UnconfirmedError` if nobody can tell.
    @discardableResult
    func settle(_ message: Unconfirmed, on host: HostModel, outcome: () async throws -> HostResult) async -> (any Error)? {
        unconfirmed.append(message)
        save()
        do {
            _ = try await outcome()
            discard(message.id)
            return nil
        } catch let error as UnconfirmedError {
            await look(for: message, on: host)
            return unconfirmed.contains { $0.id == message.id } ? error : nil
        } catch {
            discard(message.id)
            takeBack(message.draft, because: error, on: host)
            return error
        }
    }

    /// The host can't say any more, so sees whether the message is there.
    private func look(for message: Unconfirmed, on host: HostModel) async {
        guard let found = await host.recount(of: { $0 == message.draft.message }, saidTo: agent, since: message.sent) else { return }
        guard found <= message.copies else { return discard(message.id) }
        guard let i = unconfirmed.firstIndex(where: { $0.id == message.id }) else { return }
        unconfirmed[i].needsDecision = true
        save()
        if !isOnScreen {
            host.reportDoubt("Nobody can tell whether your message to “\(title(on: host))” arrived. It is kept beside its message box.")
        }
    }

    /// Those from before Redcar was last closed. There is nothing left to ask the host about.
    func lookForUnconfirmed(on host: HostModel) {
        for message in unconfirmed where !message.needsDecision { Task { await look(for: message, on: host) } }
    }

    /// For what a person has to decide about.
    func setAside(_ draft: AgentDraft) {
        unconfirmed.append(Unconfirmed(draft: draft, needsDecision: true))
        save()
    }

    func putBack(_ message: Unconfirmed) {
        discard(message.id)
        add(message.draft)
    }

    func discard(_ id: Unconfirmed.ID) {
        unconfirmed.removeAll { $0.id == id }
        save()
    }

    // MARK: Saving

    func save() {
        saving?.cancel()
        saving = nil
        storage.save(sending?.followed(by: draft) ?? draft, host: host, agent: agent)
        storage.save(unconfirmed, host: host, agent: agent)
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
    /// Where it should start, if someone chose that.
    var place: Place?
    private(set) var isSending = false
    /// The connection went, and nobody knows yet whether the answer arrived. It still counts as being sent.
    private(set) var isUnsure = false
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
        place = nil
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
                if !host.isOpen(self) || cards == 0 { tell(error, on: host) }
            }
        }
    }

    /// For the sheet that sends the answer and shows any failure itself. Goes on if the sheet is closed.
    func sendNow(_ reply: Reply, on host: HostModel) async throws {
        isSending = true
        defer { isSending = false }
        try await Task { try await deliver(reply, on: host) }.value
    }

    /// For when nothing on screen shows it.
    func tell(_ error: any Error, on host: HostModel) {
        host.problem = "Your answer to “\(host.agent(agent)?.title ?? "the agent")” wasn’t sent. \(error.localizedDescription)"
    }

    private func deliver(_ reply: Reply, on host: HostModel) async throws {
        let sent = Date.now, parts = reply.parts
        func isIt(_ text: String) -> Bool { !parts.isEmpty && parts.allSatisfy(text.contains) }
        let copies = host.count(of: isIt, saidTo: agent, since: sent)
        defer { isUnsure = false }
        do {
            _ = try await host.perform(.reply(agent, reply, requestID: request)) { isUnsure = true }
            clear()
        } catch is UnconfirmedError {
            // Nobody knows and nobody ever will, but how things are now says a lot.
            guard let found = await host.recount(of: isIt, saidTo: agent, since: sent) else { return }
            if host.isOpen(self) { throw HostError("It didn’t arrive before the connection was lost. Send it again.") }
            // The sheet's words may have been changed there.
            if let typed = if case .text(let text, _) = reply { text } else { typed }, found <= copies {
                host.message(to: agent).setAside(AgentDraft(text: typed))
                host.leftovers[agent] = .init(words: typed, isUnconfirmed: true)
            }
            clear()
        } catch {
            if !host.isOpen(self) { host.keepWords(of: self) }
            throw error
        }
    }
}

private extension Reply {
    /// What the conversation shows of it. Nothing for a plain yes or no.
    var parts: [String] {
        switch self {
        case .text(let text, _): [text]
        case .answers(let answers): answers.values.flatMap(\.self)
        case .deny(let reason): reason.map { [$0] } ?? []
        case .allow, .allowAlways, .start: []
        }
    }
}
