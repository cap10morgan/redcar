#if os(macOS)
import Foundation
import RedcarModel

extension Engine {
    func perform(_ command: HostCommand, for client: EngineClient) async throws -> HostResult {
        let who = client.requester
        switch command {
        case .startAgent(let title, let plan, let images):
            return .agent(try startAgent(title: title, plan, images: images, by: client))
        case .reply(let id, let reply, let requestID):
            try await answer(id, reply, requestID: requestID, by: client)
        case .interrupt(let id): try session(id).stop(by: who, ending: false)
        case .stop(let id):
            let session = try session(id)
            session.stop(by: who, ending: true)
            await session.processEnds()
        case .startOver(let id, let place): return .agent(try await startOver(id, in: place, by: client))
        case .resume(let id): try await resume(id, by: client)
        case .retitle(let id, let title):
            let session = try session(id)
            let title = AgentWords.oneLine(title)
            guard !title.isEmpty else { throw HostError("Give the agent a name.") }
            let old = session.agent.title
            session.retitle(title)
            note(client, "renamed \(old) to \(title)", agent: id)
        case .setPermissionMode(let id, let mode):
            let session = try session(id)
            try await session.setPermissionMode(mode)
            note(client, "changed what \(session.agent.title) may do without asking", agent: id)
        case .setModel(let id, let model):
            let session = try session(id)
            try await session.setModel(model?.trimmed.nonEmpty)
            note(client, "changed the model of \(session.agent.title)", agent: id)
        case .setEffort(let id, let effort):
            let session = try session(id)
            try await session.setEffort(effort)
            note(client, "changed the effort of \(session.agent.title)", agent: id)
        case .unqueueMessage(let id, let text):
            let session = try session(id)
            let images = try await session.unqueue(text)
            note(client, "took back a message to \(session.agent.title)", agent: id)
            return .message(text, images: images)
        // Reading isn't recorded, not even from another device.
        case .markRead(let id): try session(id).markRead()
        case .remove(let id, let deletingWorktree): try await remove(id, deletingWorktree: deletingWorktree, by: client)
        case .openTranscript(let id):
            let session = try session(id)
            // Before loading, so that nothing said meanwhile is missed.
            client.openTranscripts.insert(id)
            return .transcript(await session.transcript.all())
        case .loadTranscriptPart(let id, let since, let before):
            let session = try session(id)
            client.openTranscripts.insert(id)
            return .transcriptPart(await session.transcript.part(since: since, before: before))
        case .closeTranscript(let id):
            client.openTranscripts.remove(id)
            releaseTranscript(id)
        case .loadChanges(let id, let scope):
            return .changes(try await git.changes(at: try agentWithFolder(id).workingPath, scope: scope))
        case .loadShipPlan(let id):
            let agent = try session(id).agent
            guard case .folder = agent.place else { return .shipPlan(ShipPlan(problem: "This agent has no project yet")) }
            let plan = try await git.shipPlan(for: agent)
            client.shownPlans[id] = plan
            return .shipPlan(plan)
        case .commit(let id, let message):
            let agent = try agentWithFolder(id)
            try await git.commit(at: agent.workingPath, message: message, asShown: client.shownPlan(id))
            note(client, "committed the changes of \(agent.title)", agent: id)
            refresh(id)
        case .push(let id):
            let agent = try agentWithFolder(id)
            try await git.push(at: agent.workingPath, asShown: client.shownPlan(id))
            note(client, "pushed \(agent.branch ?? agent.title)", agent: id)
            refresh(id)
        case .openPullRequest(let id, let title, let body, let draft):
            let session = try session(id)
            let pull = try await git.openPullRequest(at: agentWithFolder(id).workingPath, title: title, body: body, draft: draft, asShown: client.shownPlan(id))
            session.setPullRequest(pull)
            note(client, "opened pull request #\(pull.number) for \(session.agent.title)", agent: id)
        case .searchFiles(let folder, let query):
            return .files(try await git.searchFiles(in: try knownFolder(folder), query: query))
        case .listSlashCommands(let folder):
            return .slashCommands(await git.slashCommands(in: try knownFolder(folder)))

        case .draftTrigger(let text, let revising):
            guard !text.trimmed.isEmpty else { throw HostError("Describe the trigger first.") }
            return .draft(try await writer.draft(text, revising: revising, projects: state.projects, triggers: state.triggers.map(\.trigger), settings: state.settings))
        case .draftStandingAnswer(let id, let answer):
            return .draft(try await draftStandingAnswer(id, answer: answer))
        case .previewTrigger(let trigger): return .preview(await preview(trigger))
        case .saveTrigger(let trigger): try save(trigger, by: client)
        case .deleteTrigger(let id): try deleteTrigger(id, by: client)
        case .checkTriggerNow(let id):
            guard let status = state.triggers.first(where: { $0.id == id }) else { throw HostError("That trigger is gone.") }
            guard status.trigger.isOn else { throw HostError("Turn “\(status.trigger.name)” on first.") }
            note(client, "checked “\(status.trigger.name)”", trigger: id)
            await watcher.checkNow(id)

        case .writeSummaryNow:
            note(client, "asked for a morning summary")
            writeSummary()
        case .addProject(let path):
            let project = try await addProject(path)
            note(client, "added the project \(project.name)")
        case .saveProject(let project):
            guard let i = state.projects.firstIndex(where: { $0.path == project.path }) else { throw HostError("That project is gone.") }
            guard client.deviceName == nil || project.setupScript == state.projects[i].setupScript else {
                throw HostError("The setup script can only be changed at \(state.host.name) itself.")
            }
            var projects = state.projects
            projects[i] = project
            setProjects(projects)
            note(client, "changed the settings of \(project.name)")
        case .loadFolders: return .folders(await otherFolders())
        case .loadRepositories: return .repositories(try await newRepositories())
        case .removeProject(let path):
            setProjects(state.projects.filter { $0.path != path })
            note(client, "removed the project \((path as NSString).lastPathComponent)")
        case .refreshServices: await checkServices().value
        case .saveSettings(let settings): save(settings)
        case .signInToJira(let site, let email, let token):
            try await services.signInToJira(site: site, email: email, token: token)
            // Its triggers may have been told to wait a while because nobody was signed in.
            watchTriggers()
            await checkServices().value
        case .signOutOfJira:
            try await services.signOutOfJira()
            await checkServices().value
        }
        return .done
    }

    /// Records what someone did from another device. What is done on the Mac itself needs no record.
    private func note(_ client: EngineClient, _ deed: String, agent: Agent.ID? = nil, trigger: Trigger.ID? = nil) {
        guard let device = client.deviceName else { return }
        record(.device, "\(device) \(deed)", agent: agent, trigger: trigger)
    }

    // MARK: - Agents

    /// For everything that looks at an agent's files.
    private func agentWithFolder(_ id: Agent.ID) throws -> Agent {
        let agent = try session(id).agent
        guard case .folder = agent.place else { throw HostError("This agent has no project yet.") }
        return agent
    }

    private func startAgent(title: String?, _ plan: AgentPlan, images: [Data], by client: EngineClient) throws -> Agent.ID {
        guard !plan.prompt.trimmed.isEmpty || !images.isEmpty else { throw HostError("Say what the agent should do.") }
        var plan = plan
        let place = try Self.requirePlace(plan.projectPath)
        plan.projectPath = place.text
        let title = title.map(AgentWords.oneLine)?.nonEmpty ?? AgentWords.title(fromPrompt: plan.prompt)
        let id = UUID()
        if !plan.asksFirst { record(.started, "\(client.requester.name) started \(title)", agent: id) }
        launch(id: id, title: title, plan, images: images, reason: .person(device: client.deviceName), job: nil, lineage: [], to: Destination(place: place, isNamed: true))
        return id
    }

    /// Creates an agent and puts it in the queue, or has it ask first. Without a folder it asks once it has one.
    func launch(id: Agent.ID, title: String, _ plan: AgentPlan, images: [Data], reason: Agent.Reason, job: PendingWork.Job?, lineage: [Trigger.ID], to destination: Destination) {
        let folder: String? = if case .folder(let path)? = destination.place { path } else { nil }
        var agent = Agent(
            id: id, title: title, reason: reason, state: .queued, activity: AgentWords.queued(needsPlace: folder == nil),
            projectPath: destination.place?.text ?? "", projectReason: destination.reason, model: plan.model, effort: plan.effort, permissionMode: plan.permissionMode,
            createdAt: now(), updatedAt: now()
        )
        if plan.asksFirst, folder != nil {
            let request = Agent.Request(kind: .start(prompt: plan.prompt))
            agent.state = .waiting
            agent.request = request
            agent.activity = AgentWords.asking(request, in: destination.place)
        }
        let work = PendingWork(
            start: .init(
                prompt: plan.prompt, images: images, needsWorktree: plan.usesWorktree, slug: AgentWords.slug(title: title, event: job?.event),
                search: folder == nil ? .init(asksFirst: plan.asksFirst, isNamed: destination.isNamed) : nil
            ),
            lineage: lineage, queuedAt: now(), job: job
        )
        sessions[agent.id] = makeSession(SavedAgent(agent: agent, work: work), isNew: true)
        publish(.agent(agent))
        if agent.request != nil { record(.asked, "\(title) wants to start", agent: agent.id) }
        if let folder { touchProject(folder) }
        startQueued()
    }

    private func answer(_ id: Agent.ID, _ reply: Reply, requestID: String?, by client: EngineClient) async throws {
        let session = try session(id)
        let title = session.agent.title
        if let request = session.agent.request, request.id == requestID {
            switch (request.kind, reply) {
            case (.start, .allow), (.start, .allowAlways): return start(session, by: client)
            case (.start, .start(let place)), (.place, .start(let place)):
                let place = try Self.requirePlace(place.text)
                if case .start = request.kind, place == session.agent.place { return start(session, by: client) }
                return send(session, to: place, by: client)
            case (.start, .deny), (.place, .deny): return session.declineStart(by: client.requester)
            case (.start, _): throw HostError("This agent hasn’t started yet. Choose whether to start it first.")
            case (.place, _): throw HostError("This agent hasn’t started yet. Choose its project first.")
            default: break
            }
        }
        let before = session.agent.request?.id
        try session.reply(reply, requestID: requestID, from: client.requester)
        if let before, session.agent.request?.id != before {
            record(.answered, "\(client.requester.name) answered \(title)", agent: id)
        } else {
            note(client, "wrote to \(title)", agent: id)
        }
        // It may be one that was stopped before it had a project.
        startQueued()
    }

    private func start(_ session: AgentSession, by client: EngineClient) {
        session.startIsWanted()
        session.enqueue()
        record(.started, "\(client.requester.name) let \(session.agent.title) start", agent: session.agent.id)
        startQueued()
    }

    private func resume(_ id: Agent.ID, by client: EngineClient) async throws {
        let session = try session(id)
        try session.resume(by: client.requester)
        startQueued()
        note(client, "resumed \(session.agent.title)", agent: id)
    }

    /// Carries on with agents whose usage limit has ended, if the user wants that.
    func resumeAfterLimits() {
        guard state.settings.resumesAfterLimit, !isShuttingDown else { return }
        let date = now()
        for session in sessions.values where session.agent.state == .stopped && !removing.contains(session.agent.id) {
            guard let until = session.agent.limitedUntil, until <= date, session.canContinue else { continue }
            try? session.resume(by: .redcar)
        }
        startQueued()
    }

    private func remove(_ id: Agent.ID, deletingWorktree: Bool, by client: EngineClient) async throws {
        let session = try session(id)
        guard session.agent.state != .working else { throw HostError("\(session.agent.title) is still working. Stop it first.") }
        let agent = session.agent
        // Ended first, because a process that still runs there could go on writing. A question it was
        // waiting on stays open and can still be answered if the folder turns out to be needed.
        removing.insert(id)
        endSearch(for: id)
        defer { removing.remove(id) }
        await session.quit()
        var kept: String?
        if deletingWorktree, agent.workingPath != agent.projectPath {
            do {
                kept = try await git.removeWorktree(Worktree(path: agent.workingPath, branch: agent.branch ?? ""), project: agent.projectPath)
            } catch {
                sessions[id] = makeSession(SavedAgent(agent: session.agent, work: session.work), isNew: false)
                throw error
            }
        }
        sessions[id] = nil
        forgetFolder(of: id)
        disk.remove("agents/\(id.uuidString)")
        publish(.agentRemoved(id))
        for feed in feeds.values { feed.viewer.openTranscripts.remove(id) }
        note(client, "removed \(agent.title)")
        if let kept { record(.problem, kept) }
    }

    private func draftStandingAnswer(_ id: Agent.ID, answer: String) async throws -> TriggerDraft {
        let session = try session(id)
        guard !answer.trimmed.isEmpty else { throw HostError("Write the answer first.") }
        if let request = session.agent.request, request.asked() == nil {
            throw HostError("Only questions can have a standing answer. For a permission, use “Always allow”.")
        }
        guard let question = session.work.lastQuestion else {
            throw HostError("This agent hasn’t asked anything yet.")
        }
        var draft = try await writer.draftStandingAnswer(to: question, agent: session.agent, answer: answer)
        if case .agent(var condition) = draft.trigger.when, condition.example == nil {
            condition.example = question
            draft.trigger.when = .agent(condition)
        }
        return draft
    }

    // MARK: - Projects

    static func standardPath(_ path: String) -> String {
        let path = ((path.trimmed as NSString).expandingTildeInPath as NSString).standardizingPath
        return path == "." ? "" : path
    }

    @discardableResult
    private func addProject(_ path: String) async throws -> Project {
        let path = Self.standardPath(path)
        try Self.requireFolder(path)
        if let known = state.projects.first(where: { $0.path == path }) { return known }
        let project = try await git.project(at: path)
        if !state.projects.contains(where: { $0.path == project.path }) { setProjects(state.projects + [project]) }
        return project
    }

    func touchProject(_ path: String) {
        if let i = state.projects.firstIndex(where: { $0.path == path }) {
            var projects = state.projects
            projects[i].lastUsed = now()
            setProjects(projects)
        } else {
            Task { [weak self] in
                guard let self, let project = try? await self.git.project(at: path),
                      !self.state.projects.contains(where: { $0.path == path || $0.path == project.path }) else { return }
                var used = project
                used.lastUsed = self.now()
                self.setProjects(self.state.projects + [used])
            }
        }
    }

    func setProjects(_ projects: [Project]) {
        guard projects != state.projects else { return }
        let hasMore = projects.count > state.projects.count
        publish(.projects(projects))
        disk.saveList(projects, "projects.json")
        if hasMore { Task { await helpThoseThatAsk() } }
    }

    /// Completion is for projects and agents' folders, not for looking around the whole disk.
    private func knownFolder(_ folder: String) throws -> String {
        let path = Self.standardPath(folder)
        // An agent that has no project yet has no folder either.
        guard path.hasPrefix("/"), state.projects.contains(where: { $0.path == path }) || state.agents.contains(where: { $0.workingPath == path || $0.projectPath == path }) else {
            throw HostError("That folder isn’t one of Redcar’s projects.")
        }
        return path
    }

    // MARK: - Settings and services

    private func save(_ settings: HostSettings) {
        var settings = settings
        settings.maxWorkingAgents = min(max(settings.maxWorkingAgents, 1), 32)
        settings.checkEverySeconds = max(settings.checkEverySeconds, 15)
        settings.claudePath = settings.claudePath.trimmed
        settings.reviewSearch = settings.reviewSearch.trimmed
        settings.cloneFolder = settings.cloneFolder.map(Self.standardPath)?.nonEmpty
        let old = state.settings
        publish(.settings(settings))
        disk.save(settings, "settings.json")
        if settings.checkEverySeconds != old.checkEverySeconds { watchTriggers() }
        if settings.claudePath != old.claudePath { checkServices() }
        startQueued()
        resumeAfterLimits()
    }

    /// One check at a time; asking again while one runs starts another after it.
    @discardableResult
    func checkServices() -> Task<Void, Never> {
        let previous = serviceCheck
        let task = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            if self.state.services.isEmpty {
                self.publish(.services(ServiceStatus.Service.allCases.map { ServiceStatus(service: $0, condition: .checking) }))
            }
            let found = await self.services.check(claudePath: self.state.settings.claudePath)
            guard !self.isShuttingDown else { return }
            let ready = Self.ready(in: found), wasReady = Self.ready(in: self.state.services)
            if found != self.state.services { self.publish(.services(found)) }
            if !ready.isSubset(of: wasReady) { self.watchTriggers() }
            self.releaseHeldStarters()
        }
        serviceCheck = task
        return task
    }

    private static func ready(in services: [ServiceStatus]) -> Set<ServiceStatus.Service> {
        Set(services.filter { if case .ready = $0.condition { true } else { false } }.map(\.service))
    }

    private func releaseHeldStarters() {
        guard !heldStarters.isEmpty, Self.ready(in: state.services).contains(.claude) else { return }
        for var status in state.triggers where heldStarters.contains(status.id) {
            status.trigger.isOn = true
            publish(.trigger(status))
        }
        heldStarters = []
        saveHost()
        saveTriggers()
        watchTriggers()
    }
}
#endif
