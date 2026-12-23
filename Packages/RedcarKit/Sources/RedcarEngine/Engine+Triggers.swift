#if os(macOS)
import Foundation
import RedcarModel

extension Engine {
    // MARK: - The list

    func watchTriggers() {
        guard !isShuttingDown else { return }
        watcher.watch(state.triggers.map(\.trigger), everySeconds: state.settings.checkEverySeconds)
    }

    /// The watcher knows how checking goes; the engine knows the trigger itself and when it last did something.
    func adopt(_ status: TriggerStatus) {
        guard let old = state.triggers.first(where: { $0.id == status.id }) else { return }
        var new = status
        new.trigger = old.trigger
        new.lastFired = [old.lastFired, status.lastFired].compactMap(\.self).max()
        if !old.trigger.isOn { new.nextCheck = nil }
        guard new != old else { return }
        publish(.trigger(new))
        saveTriggers()
    }

    func save(_ trigger: Trigger, by client: EngineClient) throws {
        var trigger = trigger
        trigger.name = AgentWords.oneLine(trigger.name)
        if case .startAgent(var plan) = trigger.then {
            plan.projectPath = Self.place(plan.projectPath)?.text ?? Self.standardPath(plan.projectPath)
            trigger.then = .startAgent(plan)
        }
        try Self.validate(trigger)
        let old = state.triggers.first { $0.id == trigger.id }
        // A script runs again and again with nobody asked, and would outlast the device that wrote it.
        if client.deviceName != nil, trigger.isOn, case .command = trigger.when, old?.trigger.isOn != true || old?.trigger.when != trigger.when {
            throw HostError("A trigger with a script can only be turned on at \(state.host.name) itself. Save it turned off, then turn it on there.")
        }
        var status = old ?? TriggerStatus(trigger: trigger)
        status.trigger = trigger
        if old?.trigger.when != trigger.when || !trigger.isOn {
            // What the last check found was about something else.
            status.matchCount = nil
            status.nextCheck = nil
            status.problem = nil
        }
        heldStarters.remove(trigger.id)
        publish(.trigger(status))
        saveTriggers()
        saveHost()
        watchTriggers()
        if let device = client.deviceName {
            let deed = old == nil ? "added" : old?.trigger.isOn == trigger.isOn ? "changed" : trigger.isOn ? "turned on" : "turned off"
            record(.device, "\(device) \(deed) “\(trigger.name)”", trigger: trigger.id)
        }
    }

    func deleteTrigger(_ id: Trigger.ID, by client: EngineClient) throws {
        guard let status = state.triggers.first(where: { $0.id == id }) else { throw HostError("That trigger is gone.") }
        heldStarters.remove(id)
        publish(.triggerRemoved(id))
        saveTriggers()
        saveHost()
        watchTriggers()
        disk.remove("triggers/\(id.uuidString).json")
        if let device = client.deviceName { record(.device, "\(device) deleted “\(status.trigger.name)”") }
    }

    /// An unfinished trigger can be saved, but not turned on.
    static func validate(_ trigger: Trigger) throws {
        guard !trigger.name.isEmpty else { throw HostError("Give the trigger a name.") }
        if case .reply = trigger.then {
            guard case .agent = trigger.when else { throw HostError("Only a trigger about an agent can reply to it.") }
        }
        guard trigger.isOn else { return }
        switch trigger.when {
        case .jira(let query), .github(let query):
            guard !query.trimmed.isEmpty else { throw HostError("Say what to look for before turning this on.") }
        case .command(let script, _):
            guard !script.trimmed.isEmpty else { throw HostError("Write the script before turning this on.") }
        case .schedule(let schedule):
            guard (0..<24).contains(schedule.hour), (0..<60).contains(schedule.minute) else { throw HostError("Choose a time of day.") }
            guard !schedule.weekdays.isEmpty else { throw HostError("Choose at least one day.") }
        case .agent: break
        }
        switch trigger.then {
        case .startAgent(let plan):
            guard !plan.prompt.trimmed.isEmpty else { throw HostError("Say what the agent should do before turning this on.") }
            // Without one, Redcar finds the project each time.
            if !plan.projectPath.isEmpty { _ = try requirePlace(plan.projectPath) }
        case .reply(let text):
            guard !text.trimmed.isEmpty else { throw HostError("Write the answer before turning this on.") }
        case .notify(let text):
            guard !text.trimmed.isEmpty else { throw HostError("Write the notification before turning this on.") }
        case .morningSummary: break
        }
    }

    // MARK: - Firing

    /// Something out there set a trigger off. The watcher has already recorded it as seen.
    func fire(_ id: Trigger.ID, _ event: TriggerEvent) {
        guard !isShuttingDown, let trigger = state.triggers.first(where: { $0.id == id })?.trigger, trigger.isOn else { return }
        act(trigger, event, lineage: [])
    }

    private func act(_ trigger: Trigger, _ event: TriggerEvent, lineage: [Trigger.ID]) {
        markFired(trigger.id)
        switch trigger.then {
        case .startAgent(var plan):
            let template = plan.prompt
            plan.prompt = render(trigger, event)
            let job = PendingWork.Job(plan: plan, template: template, event: event)
            if trigger.tellsAuthor != nil, let session = author(of: event) { return sendBack(session, job, trigger) }
            launch(job, for: trigger, lineage: lineage)
        case .notify:
            let activity = record(.fired, render(trigger, event), agent: event.agentID, trigger: trigger.id, url: event.url)
            onNotify?(activity)
        case .morningSummary:
            record(.fired, event.summary, agent: event.agentID, trigger: trigger.id)
            writeSummary(waitsForNetwork: true)
        case .reply: break
        }
    }

    private func launch(_ job: PendingWork.Job, for trigger: Trigger, lineage: [Trigger.ID]) {
        let id = UUID(), event = job.event, destination = destination(of: job.plan, trigger, event)
        record(.fired, event.summary, agent: id, trigger: trigger.id, url: event.url)
        var title = AgentWords.title(for: event)
        // Two agents with the same name would be hard to tell apart.
        if event.agentID != nil { title = AgentWords.short("\(trigger.name): \(title)", 80) }
        let reason = Agent.Reason.trigger(id: trigger.id, name: trigger.name, event: event.summary, url: event.url)
        launch(id: id, title: title, job.plan, images: [], reason: reason, job: job, lineage: lineage, to: destination)
    }

    // MARK: - Back to the agent that made it

    /// The agent that made the pull request this is about, if it can go on. The first of them, should others have
    /// worked on it since.
    func author(of event: TriggerEvent) -> AgentSession? {
        // What an agent did is about that agent, not about its pull request.
        guard event.agentID == nil, let address = event.url.flatMap(PullRequestAddress.init) else { return nil }
        return sessions.values.filter { !removing.contains($0.agent.id) && $0.pullRequests.contains(address) && $0.canGoBack }.min { $0.agent.createdAt < $1.agent.createdAt }
    }

    /// Why a person has to see to it, if so.
    func whyLeft(_ session: AgentSession, by trigger: Trigger.ID) -> String? {
        let title = session.agent.title
        if session.isHeld { return "“\(title)” made it, but was stopped by you." }
        if session.timesSentBack(by: trigger) >= Self.automaticAnswerLimit { return "“\(title)” made it, and has been sent back to it \(Self.automaticAnswerLimit) times without a word from you." }
        return nil
    }

    private func sendBack(_ session: AgentSession, _ job: PendingWork.Job, _ trigger: Trigger) {
        let agent = session.agent, event = job.event
        if let why = whyLeft(session, by: trigger.id) {
            let activity = record(.fired, "\(event.summary) is left to you. \(why)", agent: agent.id, trigger: trigger.id, url: event.url, needsYou: true)
            session.note("\(event.summary). “\(trigger.name)” left it to you.")
            onNotify?(activity)
            return
        }
        record(.fired, event.summary, agent: agent.id, trigger: trigger.id, url: event.url)
        session.sendBack(for: .init(trigger: trigger.id, name: trigger.name, job: job))
        startQueued()
    }

    func hasNoConversation(_ session: AgentSession, for errands: [PendingWork.Errand]) -> Bool {
        guard !isShuttingDown else { return false }
        session.note(errands.count == 1 ? "A new agent does it instead." : "New agents do it instead.")
        for errand in errands {
            // It may have been changed or deleted since. What was asked still counts.
            let trigger = Trigger(id: errand.trigger, name: errand.name, when: .github(query: ""), then: .startAgent(errand.job.plan))
            launch(errand.job, for: trigger, lineage: [])
        }
        return true
    }

    private func markFired(_ id: Trigger.ID) {
        guard var status = state.triggers.first(where: { $0.id == id }) else { return }
        status.lastFired = now()
        publish(.trigger(status))
        saveTriggers()
    }

    // MARK: - Moments in an agent's life

    func agentAsked(_ session: AgentSession, requestID: String, text: String) -> Bool {
        respond(to: session, .asks, text: text, requestID: requestID)
    }

    func agentEnded(_ session: AgentSession, _ moment: Trigger.AgentCondition.Moment, text: String) {
        respond(to: session, moment, text: text, requestID: nil)
    }

    /// Finds the trigger that fits, if any, and does what it says. Returns false if there is none to choose from.
    @discardableResult
    private func respond(to session: AgentSession, _ moment: Trigger.AgentCondition.Moment, text: String, requestID: String?) -> Bool {
        guard !isShuttingDown else { return false }
        let candidates = candidates(for: moment, session)
        guard !candidates.isEmpty else { return false }
        let agent = session.agent, turn = session.turnNumber
        Task { [weak self] in
            guard let self else { return }
            let match = await self.watcher.match(moment, text: text, agent: agent, among: candidates)
            // Whatever comes of it, the question is the person's again unless it is answered right here.
            defer { if let requestID { session.answerWasSought(requestID: requestID) } }
            guard let match, !self.isShuttingDown, self.sessions[agent.id] === session,
                  // Deciding can take seconds. It may have been turned off or changed meanwhile.
                  let trigger = self.state.triggers.first(where: { $0.id == match.id })?.trigger, trigger.isOn, trigger == match
            else { return }
            // The person was quicker: what they said counts.
            if let requestID, session.agent.request?.id != requestID { return }

            if case .reply(let answer) = trigger.then {
                guard requestID != nil || session.turnNumber == turn else { return }
                self.reply(to: session, with: answer, trigger, requestID: requestID)
            } else {
                let event = TriggerEvent(
                    id: "\(agent.id.uuidString)-\(turn)-\(moment.rawValue)", title: agent.title,
                    url: agent.pullRequest?.url ?? agent.eventURL, fields: ["details": text],
                    summary: "\(agent.title) \(moment.inWords)", agentID: agent.id
                )
                self.act(trigger, event, lineage: session.work.lineage + [trigger.id])
            }
        }
        return true
    }

    private func candidates(for moment: Trigger.AgentCondition.Moment, _ session: AgentSession) -> [Trigger] {
        let origin: Trigger.ID? = if case .trigger(let id, _, _, _) = session.agent.reason { id } else { nil }
        let hasHadEnough = session.work.automaticAnswers >= Self.automaticAnswerLimit
        var held = false
        let found = state.triggers.map(\.trigger).filter { trigger in
            guard trigger.isOn, case .agent(let condition) = trigger.when, condition.moment == moment,
                  condition.fromTrigger == nil || condition.fromTrigger == origin,
                  // An agent this trigger brought about, directly or through others, must not set it off again.
                  !session.work.lineage.contains(trigger.id) else { return false }
            guard case .reply = trigger.then else { return true }
            if session.work.repliers?.contains(trigger.id) == true { return false }
            if hasHadEnough {
                held = true
                return false
            }
            return true
        }
        if held, moment == .asks {
            session.note("Answered automatically \(Self.automaticAnswerLimit) times in a row, so this one is for you.")
        }
        return found
    }

    private func reply(to session: AgentSession, with text: String, _ trigger: Trigger, requestID: String?) {
        do {
            try session.reply(.text(text), requestID: requestID, from: .trigger(id: trigger.id, name: trigger.name))
        } catch {
            // Answered or withdrawn in the last instant. It stays with the person.
            return
        }
        session.countAutomaticAnswer(by: trigger.id)
        markFired(trigger.id)
        record(.answeredAutomatically, "Answered \(session.agent.title) for you: \(AgentWords.short(text, 100))", agent: session.agent.id, trigger: trigger.id)
    }
}

private extension Trigger.AgentCondition.Moment {
    var inWords: String {
        switch self {
        case .asks: "asked something"
        case .finishes: "finished"
        case .fails: "failed"
        }
    }
}

private extension Agent {
    var eventURL: URL? { if case .trigger(_, _, _, let url) = reason { url } else { nil } }
}

// MARK: - Morning summary

extension Engine {
    /// Writes one now, unless one is being written already.
    func writeSummary(waitsForNetwork: Bool = false) {
        guard summaryTask == nil, !isShuttingDown else { return }
        let date = now()
        var summary = MorningSummary(date: date, since: Self.previousWorkingDay(before: date), state: .writing)
        keep(summary)
        summaryTask = Task { [weak self] in
            guard let self else { return }
            do {
                var written = try await self.summaryWriter.write(since: summary.since, agents: self.state.agents, recent: self.state.recent, waitsForNetwork: waitsForNetwork)
                written.id = summary.id
                // After time off it may go back further than the last working day.
                written.since = min(written.since, summary.since)
                written.date = self.now()
                written.state = .ready
                summary = written
            } catch {
                summary.state = .failed(error is CancellationError ? "It was cut off before it was done." : error.localizedDescription)
            }
            self.summaryTask = nil
            self.keep(summary)
            if summary.state == .ready {
                self.record(.summary, "Morning summary is ready")
            } else {
                self.record(.problem, "The morning summary couldn’t be written")
            }
        }
    }

    private func keep(_ summary: MorningSummary) {
        publish(.summary(summary))
        let oldest = now().addingTimeInterval(-30 * 24 * 3600)
        if state.summaries.contains(where: { $0.date < oldest }) {
            var state = state
            state.summaries.removeAll { $0.date < oldest }
            publish(.state(state))
        }
        disk.saveList(state.summaries, "summaries.json")
    }

    /// The start of the last day before this one that people usually work: on a Monday, Friday.
    nonisolated static func previousWorkingDay(before date: Date, calendar: Calendar = .current) -> Date {
        var day = calendar.startOfDay(for: date)
        repeat {
            guard let earlier = calendar.date(byAdding: .day, value: -1, to: day) else { return day }
            day = earlier
        } while !Trigger.Schedule.workdays.contains(calendar.component(.weekday, from: day))
        return day
    }
}
#endif
