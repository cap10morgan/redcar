#if os(macOS)
import Foundation
import RedcarModel

/// Finds the folder for each agent that was made without one. Such an agent is queued, but holds no place among
/// those that work and is passed by until it has its folder, or asks a person for it.
@MainActor
struct PlaceSearches {
    /// How many are looked for at once. Each may ask Claude; cloning doesn't count.
    static let most = 3

    struct Search {
        /// Whatever comes of another one is out of date.
        var id = UUID()
        var task: Task<Void, Never>?
        var isCloning = false
    }

    struct Clone {
        var id = UUID()
        var task: Task<Void, any Error>
        /// The agents that need it. Without any it ends.
        var agents: Set<Agent.ID>
        var isCancelled = false
    }

    var running: [Agent.ID: Search] = [:]
    /// By lowercase name.
    var clones: [String: Clone] = [:]
    let folders = Lately<[String], [LocalClone]>(keeps: .seconds(10))
    let facts = Lately<String, RepositoryFacts>(keeps: .seconds(300))
    /// What GitHub calls repositories now, by the lowercase name they were cloned under.
    let names = Lately<String, String>(keeps: .seconds(600))
}

/// Where an agent is to work, as far as that is known when it is made.
struct Destination {
    var place: Place?
    /// A person named it, so a repository may be cloned whoever owns it.
    var isNamed = false
    var reason: String?
}

extension Engine {
    // MARK: - What can be told at once

    /// The folder or repository someone wrote, chose or pasted. Nil for anything that is neither.
    static func place(_ text: String) -> Place? {
        let text = text.trimmed
        if text.contains(/^(https?:\/\/|git@)/), let repository = Place.repositories(linkedIn: text).first { return .repository(repository) }
        return Place(standardPath(text))
    }

    /// Throws unless an agent can be sent there.
    static func requirePlace(_ text: String) throws -> Place {
        guard let place = place(text) else {
            throw HostError(text.trimmed.isEmpty ? "Choose a project first." : "Choose a folder, or a GitHub repository such as acme/tools.")
        }
        if case .folder(let path) = place { try requireFolder(path) }
        return place
    }

    static func isFolder(_ path: String) -> Bool { path.hasPrefix("/") && (try? requireFolder(path)) != nil }

    func destination(of plan: AgentPlan, _ trigger: Trigger, _ event: TriggerEvent) -> Destination {
        if let place = Self.place(plan.projectPath) { return Destination(place: place, isNamed: true) }
        if let repository = event.repository { return Destination(place: .repository(repository)) }
        if let id = event.agentID, case .folder(let path)? = sessions[id]?.agent.place { return Destination(place: .folder(path)) }
        // Nothing happened that could make it another project this time, unless its task is another one now.
        if case .schedule = trigger.when, let place = choices.first(where: { $0.trigger == trigger.id && $0.task == plan.prompt })?.place.flatMap(Place.init) {
            let reason = "It’s the one you picked for this trigger before."
            switch place {
            case .folder(let path): if Self.isFolder(path) { return Destination(place: place, reason: reason) }
            case .repository: return Destination(place: place, isNamed: true, reason: reason)
            }
        }
        return Destination()
    }

    // MARK: - Finding

    /// Looks for the places of queued agents that have none, the one that has waited longest first.
    func findPlaces() {
        let free = PlaceSearches.most - searches.running.values.count { !$0.isCloning }
        guard free > 0 else { return }
        let waiting = queued.filter { $0.needsPlace && searches.running[$0.agent.id] == nil }
        for session in waiting.prefix(free) {
            let search = PlaceSearches.Search()
            searches.running[session.agent.id] = search
            searches.running[session.agent.id]?.task = Task { [weak self] in await self?.findPlace(for: session, search.id) }
        }
    }

    /// It was stopped or removed. Nothing that is still found out for it counts.
    func endSearch(for id: Agent.ID) {
        searches.running.removeValue(forKey: id)?.task?.cancel()
        for (name, clone) in searches.clones where clone.agents.contains(id) {
            searches.clones[name]?.agents.remove(id)
            guard clone.agents.count == 1 else { continue }
            searches.clones[name]?.isCancelled = true
            clone.task.cancel()
        }
    }

    /// For when Redcar quits. The agents stay queued and go on the next time.
    func endSearches() -> [Task<Void, Never>] {
        for search in searches.running.values { search.task?.cancel() }
        searches.running = [:]
        return searches.clones.values.map { clone in
            clone.task.cancel()
            return Task { _ = await clone.task.result }
        }
    }

    private func findPlace(for session: AgentSession, _ search: UUID) async {
        let id = session.agent.id
        func isOver() -> Bool { isShuttingDown || searches.running[id]?.id != search }
        defer {
            if searches.running[id]?.id == search {
                searches.running[id] = nil
                startQueued()
            }
        }
        var reason = session.agent.projectReason, name: String
        if case .repository(let known)? = session.agent.place {
            name = known
        } else {
            let answer = await choosePlace(for: session)
            guard !isOver() else { return }
            switch answer {
            case .ask(let question): return ask(session, question)
            case .found(let place, let why):
                session.note("Redcar chose \(place.name): \(why)")
                reason = why
                switch place {
                case .folder(let path): return arrive(session, at: path, because: why)
                case .repository(let found): name = found
                }
                // So that nobody has to be asked again after a restart.
                session.setPlace(place, because: why, search: session.work.start?.search)
            }
        }

        if let path = await checkout(of: name) {
            return isOver() ? () : arrive(session, at: path, because: reason)
        }
        let facts: RepositoryFacts
        do {
            facts = try await patiently { [name] in try await self.facts(of: name) }
        } catch {
            return isOver() ? () : ask(session, again(name, "Redcar can’t clone \(name). \(Self.words(error))", for: session), at: name)
        }
        guard !isOver() else { return }
        if facts.name.lowercased() != name.lowercased(), Place.isRepository(facts.name) {
            name = facts.name
            if let path = await checkout(of: name) {
                return isOver() ? () : arrive(session, at: path, because: reason)
            }
            guard !isOver() else { return }
        }
        guard facts.isTheUsers || session.work.start?.search?.isNamed == true else {
            // It is read on other devices too.
            let why = "\(name) isn’t on \(info.name), and it isn’t one of yours. Clone it?"
            let folder = (try? await cloneFolder()).map { " into \(Self.shown($0))" } ?? ""
            return isOver() ? () : ask(session, .init(prompt: prompt(of: session), why: why, suggestions: [.init(.repository(name), detail: "Clones it\(folder), then starts")]), at: name)
        }
        session.setPlace(.repository(name), because: reason, search: session.work.start?.search)
        if session.work.start?.search?.asksFirst == true { return session.askToStart() }

        searches.running[id]?.isCloning = true
        session.showSearch("Cloning \(name)")
        findPlaces()
        do {
            try await clone(name, for: id)
        } catch {
            guard !isOver() else { return }
            ask(session, again(name, "Redcar couldn’t clone \(name). \(Self.words(error))", for: session), at: name)
        }
    }

    /// It has its folder. All that is left is its turn, and a yes if it was told to ask for one.
    private func arrive(_ session: AgentSession, at path: String, because reason: String?) {
        guard Self.isFolder(path) else {
            return ask(session, .init(prompt: prompt(of: session), why: "There is no folder at \(Self.shown(path)) any more."))
        }
        let asksFirst = session.work.start?.search?.asksFirst == true
        session.setPlace(.folder(path), because: reason)
        touchProject(path)
        if asksFirst { session.askToStart() }
    }

    /// `name` is the repository it waits for, if that is all there is to ask about.
    private func ask(_ session: AgentSession, _ question: Agent.PlaceQuestion, at name: String? = nil) {
        session.setPlace(name.map(Place.repository), because: name == nil ? nil : session.agent.projectReason, search: session.work.start?.search)
        session.askWhere(question)
    }

    private func again(_ name: String, _ why: String, for session: AgentSession) -> Agent.PlaceQuestion {
        .init(prompt: prompt(of: session), why: why, suggestions: [.init(.repository(name), detail: "Try again")])
    }

    private func prompt(of session: AgentSession) -> String { session.work.start?.prompt ?? "" }

    private func choosePlace(for session: AgentSession) async -> ProjectFinder.Answer {
        guard let job = session.work.job, case .trigger(let trigger, let triggerName, _, _) = session.agent.reason else {
            return .ask(.init(prompt: prompt(of: session), why: "Redcar can’t tell which project this belongs in."))
        }
        async let onThisMac = checkouts()
        var gap: String?, reachable: [Repository] = []
        do {
            reachable = try await patiently { try await repositories.reachable() }
        } catch {
            gap = "GitHub couldn’t say which repositories you have. \(Self.words(error))"
        }
        let about = Dictionary(reachable.map { ($0.name.lowercased(), $0.about) }) { first, _ in first }
        let here = await onThisMac
        if let elsewhere = job.event.repositoryElsewhere, let path = Self.path(of: elsewhere, in: here) {
            return .found(.folder(path), because: "It’s a checkout of \(elsewhere).")
        }
        let known = Set(here.flatMap(\.repositories).map { $0.lowercased() })
        // Not before GitHub could be reached at all.
        async let mentioning = gap == nil ? repositoriesMentioning(job.event) : [:]
        let work = Dictionary((gap == nil ? await repositories.recentWork() : [:]).map { ($0.key.lowercased(), $0.value) }) { $0 + $1 }
        let readmes = await Self.readmes(in: here.map(\.path))
        var question = ProjectFinder.Question(
            triggerName: triggerName, job: job,
            candidates: here.map { checkout in
                let origin = checkout.repositories.first?.lowercased() ?? ""
                return .init(place: .folder(checkout.path), repositories: checkout.repositories, about: about[origin] ?? "", readme: readmes[checkout.path] ?? "", recentWork: work[origin] ?? [])
            } + reachable.filter { !known.contains($0.name.lowercased()) && Place.isRepository($0.name) }.map {
                .init(place: .repository($0.name), repositories: [$0.name], about: $0.about, recentWork: work[$0.name.lowercased()] ?? [])
            },
            choices: choices, trigger: trigger, gap: gap
        )
        question.mentioning = await mentioning
        do {
            return try await patiently(evenIfToldWhy: true) { [finder, question] in try await finder.find(question) }
        } catch {
            return .ask(ProjectFinder.withoutClaude(question, because: Self.words(error)))
        }
    }

    private func facts(of name: String) async throws -> RepositoryFacts {
        try await searches.facts.ask(name.lowercased()) { [repositories] in try await repositories.facts(name) }
    }

    /// Those that work on the same ticket has been done in.
    private func repositoriesMentioning(_ event: TriggerEvent) async -> [String: Int] {
        guard event.jiraProject != nil, let key = event.fields["key"] else { return [:] }
        return await repositories.mentioning(key)
    }

    /// Tries again for a moment: the Mac may have just woken and not be online yet. An error that says in words what
    /// is wrong is final, except that Claude Code says everything in words.
    private func patiently<T: Sendable>(evenIfToldWhy: Bool = false, _ work: () async throws -> T) async throws -> T {
        let started = ContinuousClock.now
        for pause in patience {
            do {
                return try await work()
            } catch {
                let mayPass = (error as? CheckFailure)?.isOffline ?? (evenIfToldWhy || !(error is HostError))
                // One that took this long wasn't for want of a network.
                guard mayPass, !Task.isCancelled, ContinuousClock.now - started < .seconds(60) else { throw error }
                try await Task.sleep(for: pause)
            }
        }
        return try await work()
    }

    /// Not on the main thread.
    @concurrent private static func readmes(in folders: [String]) async -> [String: String] {
        Dictionary(folders.map { ($0, Readme.beginning(in: $0)) }) { first, _ in first }
    }

    static func words(_ error: any Error) -> String {
        ((error as? CheckFailure)?.message ?? error.localizedDescription).replacing(/\ Redcar will [a-z ]+\./, with: "")
    }

    private static func shown(_ path: String) -> String { (path as NSString).abbreviatingWithTildeInPath }

    // MARK: - What is on this Mac

    struct Checkout: Sendable {
        var path: String
        /// Those of its remotes, origin first, as `GitWorking.repositories(at:)` names them. Empty without any, or without git.
        var repositories: [String]
    }

    /// Everything an agent could work in without cloning: the projects, the last used first, and then other clones beside them.
    func checkouts() async -> [Checkout] {
        let projects = state.projects.filter { Self.isFolder($0.path) }.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) }
        async let clones = clonesNearby()
        var found: [Checkout] = []
        for project in projects {
            found.append(Checkout(path: project.path, repositories: project.isGitRepository ? await git.repositories(at: project.path) : []))
        }
        let known = Set(projects.map(\.path.realPath))
        return await found + clones.filter { !known.contains($0.path.realPath) }.map { Checkout(path: $0.path, repositories: $0.repositories) }
    }

    /// The folder on this Mac that is a checkout of the repository: a project, or else a clone where those usually are.
    func checkout(of repository: String) async -> String? {
        let here = await checkouts()
        if let path = Self.path(of: repository, in: here) { return path }
        // The repository or its owner may have been renamed since it was cloned.
        let names = await currentNames(of: here)
        return here.first { names[$0.path]?.lowercased() == repository.lowercased() }?.path
    }

    /// What GitHub calls the repositories of those that are from there now, by path. Asks about several at once, and not twice at a time.
    private func currentNames(of checkouts: [Checkout]) async -> [String: String] {
        let known = searches.names, git = git
        var left = checkouts.compactMap { one in one.repositories.first.flatMap { Place.isRepository($0) ? (path: one.path, origin: $0.lowercased()) : nil } }[...]
        var names: [String: String] = [:]
        await withTaskGroup(of: (String, String?).self) { group in
            func next() {
                guard let (path, origin) = left.popFirst() else { return }
                group.addTask {
                    (path, try? await known.ask(origin) {
                        guard let name = await git.currentRepository(at: path) else { throw HostError("GitHub can’t say.") }
                        return name
                    })
                }
            }
            for _ in 0..<8 { next() }
            for await (path, name) in group {
                names[path] = name
                next()
            }
        }
        return names
    }

    /// By origin first and then by other remotes.
    private static func path(of repository: String, in checkouts: [Checkout]) -> String? {
        func isIt(_ name: String) -> Bool { name.lowercased() == repository.lowercased() }
        return (checkouts.first { $0.repositories.first.map(isIt) ?? false } ?? checkouts.first { $0.repositories.contains(where: isIt) })?.path
    }

    /// The clones in the folder that Redcar clones into, in those that hold a project, and where people usually keep them.
    private func clonesNearby() async -> [LocalClone] {
        var folders = projectFolders
        if let folder = try? await cloneFolder(), !folders.contains(folder), Self.isFolder(folder) { folders.insert(folder, at: 0) }
        folders += usualFolders.filter { !folders.contains($0) && Self.isFolder($0) }
        guard !folders.isEmpty else { return [] }
        return (try? await searches.folders.ask(folders) { [repositories, folders] in await repositories.clones(in: folders) })?.filter { Self.isFolder($0.path) } ?? []
    }

    /// The folders that projects are in, the one with most of them first. Never the home folder itself: looking
    /// through that would have macOS ask about Documents, Desktop and more.
    private var projectFolders: [String] {
        let left = [home, home.realPath, "/", "/Users", "/Volumes"]
        let parents = Dictionary(grouping: state.projects) { ($0.path as NSString).deletingLastPathComponent }
            .filter { !left.contains($0.key) && Self.isFolder($0.key) }
        func lastUsed(_ projects: [Project]) -> Date { projects.compactMap(\.lastUsed).max() ?? .distantPast }
        return parents.sorted { ($0.value.count, lastUsed($0.value), $1.key) > ($1.value.count, lastUsed($1.value), $0.key) }.map(\.key)
    }

    // MARK: - Cloning

    private var usualFolders: [String] {
        ["dev", "Developer", "Projects", "projects", "Code", "code", "src", "repos", "git", "workspace"].map { "\(home)/\($0)" }
    }

    /// Where a repository is cloned to.
    func cloneFolder() async throws -> String {
        if let chosen = state.settings.cloneFolder?.nonEmpty {
            guard Self.isFolder(chosen) else { throw HostError("There is no folder at \(Self.shown(chosen)). Choose in Settings where to clone to.") }
            return chosen
        }
        if let folder = projectFolders.first { return folder }
        return await Self.firstWithRepository(usualFolders) ?? "\(home)/Developer"
    }

    @concurrent private static func firstWithRepository(_ folders: [String]) async -> String? {
        folders.first { folder in
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return names.contains { FileManager.default.fileExists(atPath: "\(folder)/\($0)/.git") }
        }
    }

    /// Clones it, or waits for the clone that another agent needs too. After that each of them has its folder.
    private func clone(_ name: String, for id: Agent.ID) async throws {
        let key = name.lowercased()
        if let clone = searches.clones[key], !clone.isCancelled {
            searches.clones[key]?.agents.insert(id)
            return try await clone.task.value
        }
        // One that was given up is still cleaning up after itself.
        let previous = searches.clones[key]?.task, mine = UUID()
        let task = Task {
            defer { if searches.clones[key]?.id == mine { searches.clones[key] = nil } }
            _ = await previous?.result
            // One may have got done while this agent was still looking.
            let known = Self.path(of: name, in: await checkouts())
            try Task.checkCancellation()
            let path = if let known { known } else { try await makeClone(name, for: id) }
            // All at once, so that they begin in the order in which they were waiting.
            for session in queued where !isShuttingDown && searches.clones[key]?.agents.contains(session.agent.id) == true {
                if known == nil { session.note("Cloned \(name) into \(Self.shown(path))") }
                arrive(session, at: path, because: session.agent.projectReason)
            }
        }
        searches.clones[key] = .init(id: mine, task: task, agents: [id])
        try await task.value
    }

    /// The clone is one of the projects from then on.
    private func makeClone(_ name: String, for id: Agent.ID) async throws -> String {
        do {
            let folder = try await cloneFolder()
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
            let path = try await repositories.clone(name, into: folder)
            let project = (try? await git.project(at: path)) ?? Project(path: path, isGitRepository: true)
            // An earlier folder of that name may be gone. What it was allowed, and its setup script, aren't for this one.
            let isInIt = { (old: String) in (old.realPath + "/").hasPrefix(path.realPath + "/") }
            if trust.projects.contains(where: isInIt) {
                trust.projects = trust.projects.filter { !isInIt($0) }
                // Nobody can tell from these which folder they are about. What other projects' branches bring is asked about once more.
                trust.files = []
            }
            trust.clones = (trust.clones ?? []).union([path, project.path])
            disk.save(trust, "trust.json")
            searches.folders.forget()
            setProjects(state.projects.filter { !isInIt($0.path) })
            setProjects(state.projects + [project])
            record(.cloned, "Cloned \(name) into \(Self.shown(project.path))", agent: id)
            return project.path
        } catch {
            if !Task.isCancelled { record(.problem, "Couldn’t clone \(name)", agent: id) }
            throw error
        }
    }

    // MARK: - What a person says

    /// Sends an agent that hasn't started where a person wants it.
    func send(_ session: AgentSession, to place: Place, by client: EngineClient) {
        let before = session.agent.projectReason == nil ? nil : session.agent.place
        remember(place, for: session, insteadOf: before)
        // Only what a trigger asked for can be started over.
        let reason = place == session.agent.place ? session.agent.projectReason : nil, chosen = session.work.job == nil ? nil : Self.chosen(by: client)
        if case .folder(let path) = place {
            session.setPlace(place, because: reason ?? chosen)
            touchProject(path)
        } else {
            session.setPlace(place, because: reason ?? chosen, search: .init(isNamed: true))
        }
        session.enqueue()
        record(.answered, "\(client.requester.name) chose \(place.name) for \(session.agent.title)", agent: session.agent.id)
        startQueued()
    }

    private static func chosen(by client: EngineClient) -> String { "\(client.requester.name) chose it." }

    /// Only what became of triggers can help to tell the next time. `new` is the agent that takes over from this one.
    private func remember(_ place: Place, for session: AgentSession, insteadOf old: Place?, startedOverAs new: Agent.ID? = nil) {
        guard case .trigger(let trigger, _, _, _) = session.agent.reason else { return }
        let event = session.work.job?.event
        var choice = PlaceChoice(date: now(), agent: new ?? session.agent.id, trigger: trigger, key: event?.fields["key"], title: event?.title ?? session.agent.title,
                                 jiraProject: event?.jiraProject, place: place.text, insteadOf: old == place ? nil : old?.text, task: session.work.job?.template)
        // What a person takes back must not count any more.
        if let i = choices.firstIndex(where: { $0.agent == session.agent.id }) {
            let earlier = choices.remove(at: i)
            if let wrong = earlier.insteadOf, wrong != choice.place { choice.insteadOf = wrong }
        }
        choices = Array(([choice] + choices).prefix(PlaceChoice.most))
        disk.save(choices, "choices.json")
    }

    /// The same job somewhere else, for an agent that Redcar or a person put in the wrong project.
    func startOver(_ id: Agent.ID, in place: Place, by client: EngineClient) async throws -> Agent.ID {
        let place = try Self.requirePlace(place.text)
        let folder: String? = if case .repository(let name) = place { await checkout(of: name) } else { place.text }
        let old = try session(id), agent = old.agent
        guard agent.projectReason != nil, let job = old.work.job else {
            throw HostError("This agent can’t be started over in another project. Start a new agent instead.")
        }
        guard place != agent.place, folder != agent.projectPath else { throw HostError("It already works in \(place.name). Choose another project.") }
        let new = UUID()
        remember(place, for: old, insteadOf: agent.place, startedOverAs: new)
        // The person just said where and when.
        var plan = job.plan
        plan.asksFirst = false
        record(.started, "\(client.requester.name) started \(agent.title) over in \(place.name)", agent: new)
        old.note("Started over in \(place.name)")
        old.wasStartedOver()
        launch(id: new, title: agent.title, plan, images: [], reason: agent.reason, job: job, lineage: old.work.lineage, to: Destination(place: place, isNamed: true, reason: Self.chosen(by: client)))
        old.stop(by: client.requester, ending: true)
        await old.processEnds()
        return new
    }

    /// What an agent asks about may be here by now: added as a project, or cloned by hand while Redcar wasn't running.
    func helpThoseThatAsk() async {
        for session in Array(sessions.values) {
            let id = session.agent.id
            guard session.needsPlace, session.agent.state == .waiting, let request = session.agent.request, case .repository(let name)? = session.agent.place,
                  let path = await checkout(of: name), !isShuttingDown,
                  // Asking takes a moment. Someone may have answered, stopped or removed it.
                  sessions[id] === session, !removing.contains(id), session.agent.request?.id == request.id else { continue }
            let asksFirst = session.work.start?.search?.asksFirst == true
            session.setPlace(.folder(path), because: session.agent.projectReason)
            guard case .place = request.kind else { continue }
            if asksFirst { session.askToStart() } else { session.enqueue() }
        }
        startQueued()
    }

    /// The folders it knows of that aren't projects yet.
    func otherFolders() async -> [String] {
        let here = await checkouts(), projects = Set(state.projects.map(\.path))
        return here.map(\.path).filter { !projects.contains($0) }
    }

    /// The repositories that aren't on this Mac yet.
    func newRepositories() async throws -> [Repository] {
        do {
            async let all = repositories.reachable()
            let known = Set(await checkouts().flatMap(\.repositories).map { $0.lowercased() })
            return try await all.filter { !known.contains($0.name.lowercased()) }
        } catch {
            throw HostError(Self.words(error))
        }
    }

    // MARK: - Previews

    func preview(_ trigger: Trigger) async -> TriggerPreview {
        var preview = await watcher.preview(trigger)
        guard case .startAgent(let plan) = trigger.then, !preview.matches.isEmpty else { return preview }
        let pinned = Self.place(plan.projectPath)
        if trigger.tellsAuthor != nil {
            let events = preview.matches.map { TriggerEvent(id: $0.id, title: $0.title, url: $0.url, summary: "") }
            await findAuthors(for: events, trigger)
            for (i, event) in events.enumerated() {
                guard let session = author(of: event) else { continue }
                preview.matches[i].author = session.agent.title
                if let why = whyLeft(session, by: trigger.id) { preview.matches[i].note = "Redcar would leave this one to you. \(why)" }
            }
        }
        for i in preview.matches.indices {
            preview.matches[i].place = pinned ?? preview.matches[i].place ?? preview.matches[i].url.flatMap(Place.repositoryName).map(Place.repository)
        }
        // Each repository once, however many matches there are.
        var names: [String] = []
        for case .repository(let name)? in preview.matches.map(\.place) where !names.contains(name) { names.append(name) }
        guard !names.isEmpty else { return preview }
        let here = await checkouts()
        let folders = names.reduce(into: [String: String]()) { $0[$1] = Self.path(of: $1, in: here) }
        let facts = pinned == nil ? await factsAtOnce(names.filter { folders[$0] == nil }) : [:]
        for i in preview.matches.indices {
            guard case .repository(let name)? = preview.matches[i].place, preview.matches[i].author == nil else { continue }
            if let path = folders[name] ?? facts[name].flatMap({ Self.path(of: $0.name, in: here) }) {
                preview.matches[i].place = .folder(path)
            } else if facts[name]?.isTheUsers == false {
                preview.matches[i].note = "Redcar would ask before cloning \(name)"
            }
        }
        return preview
    }

    /// What GitHub says about these within a few seconds.
    private func factsAtOnce(_ names: [String]) async -> [String: RepositoryFacts] {
        var found: [String: RepositoryFacts] = [:]
        let each = names.prefix(20).map { name in Task { found[name] = try? await facts(of: name) } }
        let asking = Task { for one in each { await one.value } }
        await asking.wait(atMost: .seconds(5))
        return found
    }
}
#endif
