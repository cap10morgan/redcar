#if os(macOS)
import Foundation
import RedcarModel

/// Redcar on this Mac: watches for events, runs agents, and tells every viewer what is going on.
///
/// Everything a person can do arrives as a `HostCommand` through a client; everything there is to see
/// is in `HostState`. This Mac's own window is just another client.
///
/// How many agents work at once: an agent holds a place while its state is `.working`, which includes
/// making its worktree and waiting for its subagents. One that waits for a person holds none. New
/// starts and Resume wait in the queue for a place; an answer or message to an agent never does, so
/// the number can briefly go over the limit rather than make someone wait after they have replied.
/// One whose project isn't known yet keeps its place in the queue while `Engine+Places` finds it.
@MainActor
public final class Engine {
    /// Fills in a trigger's prompt or text for what happened.
    public typealias Render = @Sendable (Trigger, TriggerEvent) -> String

    /// For triggers that say "notify". Called once each, with the entry just added to Recent.
    public var onNotify: ((Activity) -> Void)?

    /// Replies one agent may get from triggers before a person has to look.
    static let automaticAnswerLimit = 3

    var state: HostState
    /// This Mac, as its viewers know it.
    public var info: HostInfo { state.host }
    let disk: Disk
    let git: any GitWorking
    let watcher: any TriggerWatching
    let writer: any TriggerWriting
    let summaryWriter: any SummaryWriting
    let services: any ServiceChecking
    let repositories: any RepositoryKeeping
    let finder: ProjectFinder
    /// The user's home folder, where the folder to clone into is looked for.
    let home: String
    /// How long to wait before each new try when Claude or GitHub can't be reached.
    let patience: [Duration]
    let render: Render
    let now: @Sendable () -> Date

    /// On the folder in `disk`, until everything is written.
    var lock: FolderLock?
    private let launcher: ClaudeLauncher
    private let timing: AgentSession.Timing
    private let refreshEvery: Duration
    var sessions: [Agent.ID: AgentSession] = [:]
    var feeds: [UUID: Feed] = [:]
    private var isRunning = false
    private(set) var isShuttingDown = false
    private var background: [Task<Void, Never>] = []
    private var saveRecent: Task<Void, Never>?
    var summaryTask: Task<Void, Never>?
    var serviceCheck: Task<Void, Never>?
    /// Starters to turn on once Claude Code is known to work.
    var heldStarters: Set<Trigger.ID> = []
    var trust = Trust()
    /// Where people had agents work, newest first.
    var choices: [PlaceChoice] = []
    var searches = PlaceSearches()
    private let folderWatcher = FolderWatcher()
    private var folderChecks: FolderChecks<Agent.ID>!
    private var watchedFolders: [Agent.ID: (path: String, watched: WatchedFolder)] = [:]
    /// By the folder in which git keeps them.
    private var knownRefs: [String: [String: String]] = [:]
    private var readingRefs: Set<String> = []
    /// Agents of which more than the commits may have changed.
    private var wantsFiles: Set<Agent.ID> = []
    /// Agents whose branch may be gone from its remote.
    private var doubtsRemote: Set<Agent.ID> = []
    private var failedLooks: [Agent.ID: Int] = [:]
    private var searching: Set<Agent.ID> = []
    /// Looks going on, so that nothing one says on the way arrives after its answer.
    private var openLooks: [Agent.ID: UUID] = [:]
    /// Agents whose pull request is to be asked about after the next look at their folder.
    private var wantsPullRequest: Set<Agent.ID> = []
    /// Being taken away; nothing more may be asked of them.
    var removing: Set<Agent.ID> = []

    /// - Parameters:
    ///   - starters: Triggers for a first launch. Those that are on are held off until Claude Code is found.
    ///   - renderPrompt: The text of the trigger's action with its `{{…}}` filled in.
    convenience init(
        storage: Storage, git: any GitWorking, watcher: any TriggerWatching, writer: any TriggerWriting,
        summaries: any SummaryWriting, services: any ServiceChecking, repositories: any RepositoryKeeping, finder: ProjectFinder,
        claude: ClaudeLauncher = .standard,
        starters: [Trigger] = [], hostName: String, appVersion: String,
        renderPrompt: @escaping Render, now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.init(storage: storage, git: git, watcher: watcher, writer: writer, summaries: summaries, services: services,
                  repositories: repositories, finder: finder, home: NSHomeDirectory(), patience: [.seconds(5), .seconds(10), .seconds(20)], claude: claude,
                  starters: starters, hostName: hostName, appVersion: appVersion, renderPrompt: renderPrompt, now: now, timing: .init(), refreshEvery: .seconds(120))
    }

    init(
        storage: Storage, git: any GitWorking, watcher: any TriggerWatching, writer: any TriggerWriting,
        summaries: any SummaryWriting, services: any ServiceChecking, repositories: any RepositoryKeeping, finder: ProjectFinder,
        home: String, patience: [Duration], claude: ClaudeLauncher,
        starters: [Trigger], hostName: String, appVersion: String,
        renderPrompt: @escaping Render, now: @escaping @Sendable () -> Date, timing: AgentSession.Timing, refreshEvery: Duration
    ) {
        disk = Disk(storage)
        self.git = git
        self.watcher = watcher
        self.writer = writer
        summaryWriter = summaries
        self.services = services
        self.repositories = repositories
        self.finder = finder
        self.home = home
        self.patience = patience
        launcher = claude
        render = renderPrompt
        self.now = now
        self.timing = timing
        self.refreshEvery = refreshEvery
        state = HostState(host: HostInfo(id: UUID(), name: hostName, appVersion: appVersion))
        folderChecks = FolderChecks { [weak self] in await self?.lookAtFolder(of: $0) }
        folderWatcher.onChange = { [weak self] in self?.foldersChanged($0) }
        load(starters: starters)
    }

    /// Begins watching and working. Clients can connect before this and see the saved state.
    public func start() {
        guard !isRunning, !isShuttingDown else { return }
        isRunning = true
        disk.onProblem { [weak self] words in
            Task { @MainActor in self?.record(.problem, words) }
        }
        watcher.onFire = { [weak self] trigger, event in self?.fire(trigger.id, event) }
        watcher.willFire = { [weak self] in await self?.findAuthors(for: $1, $0) }
        watcher.onStatus = { [weak self] status in self?.adopt(status) }
        watchTriggers()
        checkServices()
        for session in Array(sessions.values) { session.passOnErrands() }
        startQueued()
        background.append(Task { [weak self] in await self?.helpThoseThatAsk() })
        background.append(Task { [weak self, refreshEvery] in
            while !Task.isCancelled {
                try? await Task.sleep(for: refreshEvery)
                guard !Task.isCancelled else { return }
                self?.resumeAfterLimits()
                self?.lookWhereNothingTells()
                await self?.refreshPullRequests()
            }
        })
        // What changed while Redcar wasn't running.
        for agent in state.agents {
            wantsFiles.insert(agent.id)
            folderChecks.ask(agent.id)
        }
        background.append(Task { [weak self] in
            await self?.refreshPullRequests()
            // One at a time, because it reads whole folders.
            for agent in self?.state.agents ?? [] {
                guard !Task.isCancelled else { return }
                await self?.searchInside(agent.id)
            }
        })
    }

    /// Ends every Claude process, saves, and lets viewers know this host is gone.
    public func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        for task in background + [saveRecent, summaryTask, serviceCheck].compactMap(\.self) { task.cancel() }
        watcher.stop()
        folderWatcher.stop()
        folderChecks.stop()
        let clones = endSearches()
        await withTaskGroup(of: Void.self) { group in
            // A clone that is cut off is taken away again, or found the next time if it was done.
            for clone in clones { group.addTask { await clone.wait(atMost: .seconds(15)) } }
            for session in sessions.values { group.addTask { await session.quit() } }
        }
        disk.saveList(state.recent, "recent.json")
        saveTriggers()
        disk.flush()
        for feed in feeds.values { feed.close() }
        feeds = [:]
        lock = nil
    }

    // MARK: - Files

    struct HostFile: Codable {
        var id: UUID
        var heldStarters: Set<Trigger.ID> = []
    }

    private func load(starters: [Trigger]) {
        let storage = disk.storage, setAside = storage.setAside()
        if let file = storage.load(HostFile.self, "host.json") {
            state.host.id = file.id
            heldStarters = file.heldStarters
        }
        trust = storage.load(Trust.self, "trust.json") ?? Trust()
        choices = storage.load([PlaceChoice].self, "choices.json") ?? []
        state.settings = storage.load(HostSettings.self, "settings.json") ?? HostSettings()
        state.projects = storage.loadList(Project.self, "projects.json") ?? []
        // Newest first, also when some of them could be read again only now.
        state.recent = Array((storage.loadList(Activity.self, "recent.json") ?? []).sorted { $0.date > $1.date }.prefix(HostState.recentLimit))
        state.summaries = (storage.loadList(MorningSummary.self, "summaries.json") ?? []).sorted { $0.date > $1.date }.map { summary in
            guard summary.state == .writing else { return summary }
            var summary = summary
            summary.state = .failed("Redcar quit while writing this summary.")
            return summary
        }
        if let triggers = storage.loadList(TriggerStatus.self, "triggers.json") {
            state.triggers = triggers.map {
                var status = $0
                status.nextCheck = nil
                status.problem = nil
                return status
            }
        } else {
            state.triggers = starters.map { starter in
                var trigger = starter
                trigger.isOn = false
                return TriggerStatus(trigger: trigger)
            }
            heldStarters = Set(starters.filter(\.isOn).map(\.id))
            saveTriggers()
        }
        saveHost()
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: storage.url("agents").path)) ?? []
        let saved = folders.compactMap(UUID.init(uuidString:)).compactMap { storage.load(SavedAgent.self, SavedAgent.path($0)) }
        for agent in saved.sorted(by: { $0.agent.createdAt < $1.agent.createdAt }) {
            state.agents.append(agent.agent)
            sessions[agent.agent.id] = makeSession(agent, isNew: false)
        }
        tellOfUnreadable(storage.setAside().subtracting(setAside))
    }

    /// Nothing may just be missing one morning.
    private func tellOfUnreadable(_ files: Set<String>) {
        let agents = files.count { $0.hasPrefix("agents/") }
        let kept = "Nothing was deleted, and Redcar tries again each time it opens."
        if agents > 0 { record(.problem, "Redcar can’t read \(agents == 1 ? "1 saved agent" : "\(agents) saved agents"). \(kept)") }
        for (file, name) in [("triggers", "your triggers"), ("projects", "your projects"), ("settings", "your settings"), ("summaries", "the earlier morning summaries"), ("recent", "what happened recently"), ("trust", "which folders you trust"), ("choices", "where you had agents work")] {
            if files.contains(where: { $0.hasPrefix(file + ".json" + Storage.partly) }) {
                record(.problem, "Redcar can’t read some of \(name). \(kept)")
            } else if files.contains(where: { $0.hasPrefix(file + ".json.") }) {
                record(.problem, "Redcar can’t read \(name), and began afresh. The old file is still in its folder.")
            }
        }
    }

    func saveHost() { disk.save(HostFile(id: state.host.id, heldStarters: heldStarters), "host.json") }
    func saveTriggers() { disk.saveList(state.triggers, "triggers.json") }

    func makeSession(_ saved: SavedAgent, isNew: Bool) -> AgentSession {
        AgentSession(saved, isNew: isNew, disk: disk, launcher: launcher, timing: timing, now: now, owner: self)
    }

    func session(_ id: Agent.ID) throws -> AgentSession {
        guard let session = sessions[id], !removing.contains(id) else { throw HostError("That agent is gone.") }
        return session
    }

    // MARK: - Telling viewers

    func publish(_ update: HostUpdate) {
        state.apply(update)
        for feed in feeds.values { feed.push(update) }
    }

    @discardableResult
    func record(_ kind: Activity.Kind, _ text: String, agent: Agent.ID?, trigger: Trigger.ID?) -> Activity {
        record(kind, text, agent: agent, trigger: trigger, url: nil)
    }

    @discardableResult
    func record(_ kind: Activity.Kind, _ text: String, agent: Agent.ID? = nil, trigger: Trigger.ID? = nil, url: URL? = nil, needsYou: Bool? = nil) -> Activity {
        let activity = Activity(date: now(), kind: kind, text: text, agentID: agent, triggerID: trigger, url: url?.scheme == "https" ? url : nil, needsYou: needsYou)
        publish(.activity(activity))
        if saveRecent == nil, !isShuttingDown {
            saveRecent = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.saveRecent = nil
                self.disk.saveList(self.state.recent, "recent.json")
            }
        }
        return activity
    }

    // MARK: - The queue

    /// The one that has waited longest first.
    var queued: [AgentSession] {
        sessions.values.filter { $0.agent.state == .queued && !removing.contains($0.agent.id) }
            .sorted { ($0.work.queuedAt ?? $0.agent.createdAt) < ($1.work.queuedAt ?? $1.agent.createdAt) }
    }

    /// Starts as many queued agents as there are places, and has the projects found of those that have none yet.
    func startQueued() {
        guard isRunning, !isShuttingDown else { return }
        findPlaces()
        var free = max(1, state.settings.maxWorkingAgents) - sessions.values.count { $0.agent.state == .working }
        guard free > 0 else { return }
        for session in queued where free > 0 && !session.needsPlace {
            session.begin()
            free -= 1
        }
    }

    // MARK: - Changes and pull requests

    /// After a turn: what did it change, and is there a pull request now?
    func refresh(_ id: Agent.ID) {
        guard !isShuttingDown, sessions[id] != nil else { return }
        wantsPullRequest.insert(id)
        wantsFiles.insert(id)
        folderChecks.ask(id, atOnce: true)
        Task { await searchInside(id) }
    }

    private func lookAtFolder(of id: Agent.ID) async {
        guard !isShuttingDown, let session = sessions[id], session.isInItsFolder else { return }
        let agent = session.agent, path = agent.workingPath, wasFull = wantsFiles.remove(id) != nil || agent.unpushed == nil
        // Before looking, so that no change falls in between. A folder can become a repository at any time.
        let watched = await git.folderToWatch(for: path)
        if watchedFolders[id]?.watched != watched || watchedFolders[id]?.path != path {
            watchedFolders[id] = (path, watched)
            watchFolders()
        }
        let question = UnpushedQuestion(path: path, project: agent.projectPath, branch: agent.branch, since: agent.createdAt, known: agent.unpushed,
                                        onlyCommits: !wasFull, doubtsRemote: doubtsRemote.remove(id) != nil)
        let look = UUID()
        openLooks[id] = look
        defer { openLooks[id] = nil }
        do {
            let unpushed = try await git.unpushed(question) { [weak self] news in
                Task { @MainActor in
                    switch news {
                    case .early(let unpushed): if self?.openLooks[id] == look { session.setUnpushed(unpushed) }
                    case .lookAgain: self?.folderChecks.ask(id, isFirst: true)
                    }
                }
            }
            guard session.agent.workingPath == path else { return folderChecks.ask(id, isFirst: true) }
            failedLooks[id] = nil
            openLooks[id] = nil
            // The search inside goes on by itself, also in a folder that isn't a repository.
            let inside = session.agent.unpushed?.inside ?? 0
            var found = unpushed ?? (inside > 0 ? .init(files: 0, commits: 0) : nil)
            found?.inside = inside
            session.setUnpushed(found)
        } catch {
            // An agent may be in the middle of something, so what was known stands for a moment.
            failedLooks[id, default: 0] += 1
            if wasFull { wantsFiles.insert(id) }
            if failedLooks[id] ?? 0 < 3 {
                folderChecks.ask(id)
            } else {
                var unsure = session.agent.unpushed ?? .init(files: 0, commits: 0)
                unsure.isUnsure = true
                session.setUnpushed(unsure)
            }
        }
        if wasFull { session.setChanges(await git.changeCount(at: path)) }
        if wantsPullRequest.remove(id) != nil { Task { await refreshPullRequests(only: id) } }
    }

    /// Looks for repositories inside an agent's folder, which takes too long to do at each change.
    private func searchInside(_ id: Agent.ID) async {
        guard !isShuttingDown, let session = sessions[id], session.isInItsFolder, searching.insert(id).inserted else { return }
        defer { searching.remove(id) }
        let path = session.agent.workingPath
        guard let count = try? await git.repositoriesWithWork(in: path), session.agent.workingPath == path, !isShuttingDown else { return }
        var unpushed = session.agent.unpushed ?? .init(files: 0, commits: 0)
        guard unpushed.inside != count else { return }
        unpushed.inside = count
        session.setUnpushed(unpushed)
    }

    /// Folders on another machine don't say when they change, and what git couldn't tell it may tell now.
    private func lookWhereNothingTells() {
        for agent in state.agents where sessions[agent.id]?.isInItsFolder == true {
            let isLocal = (try? URL(filePath: agent.workingPath).resourceValues(forKeys: [.volumeIsLocalKey]).volumeIsLocal) ?? false
            if !isLocal || failedLooks[agent.id] != nil {
                wantsFiles.insert(agent.id)
                folderChecks.ask(agent.id)
            }
        }
    }

    private func foldersChanged(_ changes: [(path: String, below: Bool)]) {
        var moved: Set<String> = []
        for (id, (_, watched)) in watchedFolders {
            let touches = changes.map { watched.isTouched(at: $0.path, below: $0.below) }
            if touches.contains(where: \.own) {
                wantsFiles.insert(id)
                folderChecks.ask(id, isFirst: true)
            }
            if let shared = watched.shared, touches.contains(where: \.shared) { moved.insert(shared) }
        }
        for shared in moved { Task { await refsMayHaveMoved(in: shared) } }
    }

    /// Something changed in what the checkouts of a repository share. Only a push, a fetch or a stash concerns those that did nothing.
    private func refsMayHaveMoved(in shared: String) async {
        guard !isShuttingDown, readingRefs.insert(shared).inserted else { return }
        defer { readingRefs.remove(shared) }
        guard let now = await git.refs(in: shared) else { return }
        let before = knownRefs.updateValue(now, forKey: shared)
        let changed = Set(now.keys).union(before?.keys ?? [:].keys).filter { before?[$0] != now[$0] }
        guard !changed.isEmpty else { return }
        let concernsAll = before == nil || changed.contains { $0.hasPrefix("refs/remotes/") || $0 == "refs/stash" }
        for agent in state.agents where watchedFolders[agent.id]?.watched.shared == shared {
            if concernsAll || agent.branch.map({ changed.contains("refs/heads/" + $0) }) ?? false { folderChecks.ask(agent.id) }
        }
    }

    private func watchFolders() {
        watchedFolders = watchedFolders.filter { sessions[$0.key] != nil }
        guard !isShuttingDown else { return }
        folderWatcher.watch(Set(watchedFolders.values.flatMap { [$0.watched.folder, $0.watched.own, $0.watched.shared].compactMap(\.self) }))
    }

    func forgetFolder(of id: Agent.ID) {
        watchedFolders[id] = nil
        failedLooks[id] = nil
        wantsFiles.remove(id)
        watchFolders()
    }

    /// Finds out which agents made the pull requests that a trigger is about to act on. Redcar looks at pull requests
    /// only now and then, and only at the branches it made. An agent may be on another one of its own by now.
    func findAuthors(for events: [TriggerEvent], _ trigger: Trigger) async {
        guard trigger.tellsAuthor != nil else { return }
        let unknown = Set(events.filter { author(of: $0) == nil }.compactMap { $0.url.flatMap(PullRequestAddress.init) })
        guard !unknown.isEmpty else { return }
        let looking = Task { await lookForPullRequests(unknown) }
        // GitHub answers in a second or two, or not at all. A new agent does it then.
        await looking.wait(atMost: .seconds(30))
        looking.cancel()
    }

    private func lookForPullRequests(_ wanted: Set<PullRequestAddress>) async {
        for repository in Set(wanted.map(\.repository)) {
            // Also finds one that has been renamed since it was cloned.
            let clone = await checkout(of: repository)
            for (project, agents) in Dictionary(grouping: state.agents.filter { sessions[$0.id]?.canGoBack == true }, by: \.projectPath) {
                let names = await Set(git.repositories(at: project).map { $0.lowercased() })
                guard project == clone || names.contains(repository) else { continue }
                await lookForPullRequests(wanted.filter { $0.repository == repository }, among: agents, in: project, knownAs: names)
                guard !isShuttingDown, !Task.isCancelled else { return }
            }
        }
    }

    private func lookForPullRequests(_ wanted: Set<PullRequestAddress>, among agents: [Agent], in project: String, knownAs names: Set<String>) async {
        // The same one, under a name that the repository had before.
        for agent in agents {
            for old in sessions[agent.id]?.pullRequests ?? [] where names.contains(old.repository) {
                for one in wanted where one.number == old.number && !names.contains(one.repository) { sessions[agent.id]?.remember(pullRequest: one) }
            }
        }
        var branches: [(agent: Agent.ID, name: String)] = []
        for agent in agents.sorted(by: { $0.updatedAt > $1.updatedAt }) where agent.workingPath != agent.projectPath {
            for name in await Set([agent.branch, git.ownBranch(at: agent.workingPath, since: agent.createdAt)].compactMap(\.self)) { branches.append((agent.id, name)) }
        }
        // As many as one question may hold.
        for start in stride(from: 0, to: branches.count, by: 100) {
            let some = branches[start..<min(start + 100, branches.count)]
            let found = await git.pullRequests(project: project, branches: Array(Set(some.map(\.name))).sorted())
            guard !isShuttingDown, !Task.isCancelled else { return }
            for (id, name) in some {
                if let one = found[name].flatMap({ PullRequestAddress($0.url) }), wanted.contains(one) { sessions[id]?.remember(pullRequest: one) }
            }
        }
    }

    /// Git goes on listing a branch that was deleted on its remote.
    func pullRequestChanged(_ id: Agent.ID, from old: Agent.PullRequest.State?, to new: Agent.PullRequest.State) {
        guard new == .closed, old != .closed else { return }
        doubtsRemote.insert(id)
        folderChecks.ask(id)
    }

    /// Asks about agents that have a branch of their own and whose pull request, if any, isn't over.
    private func refreshPullRequests(only id: Agent.ID? = nil) async {
        let aDayAgo = now().addingTimeInterval(-24 * 3600)
        let wanted = state.agents.filter { agent in
            guard agent.branch != nil, case .folder = agent.place, id == nil || agent.id == id else { return false }
            switch agent.pullRequest?.state {
            case .draft, .open: return true
            case .merged, .closed: return false
            case nil: return id != nil || agent.updatedAt > aDayAgo
            }
        }
        for (project, agents) in Dictionary(grouping: wanted, by: \.projectPath) {
            let found = await git.pullRequests(project: project, branches: Array(Set(agents.compactMap(\.branch))).sorted())
            guard !isShuttingDown else { return }
            for agent in agents {
                guard let branch = agent.branch, let pull = found[branch] else { continue }
                sessions[agent.id]?.setPullRequest(pull)
                pullRequestChanged(agent.id, from: agent.pullRequest?.state, to: pull.state)
            }
        }
    }
}

// MARK: - What sessions report

extension Engine: AgentSessionOwner {
    var claudePath: String { state.settings.claudePath }

    func agentChanged(_ agent: Agent) {
        publish(.agent(agent))
        if watchedFolders[agent.id]?.path != agent.workingPath, sessions[agent.id]?.isInItsFolder == true { folderChecks.ask(agent.id, isFirst: true) }
    }

    func transcriptChanged(_ id: Agent.ID, _ items: [TranscriptItem]) {
        for feed in feeds.values where feed.viewer.openTranscripts.contains(id) { feed.push(.transcript(id, items)) }
    }

    func makeWorktree(for agent: Agent, slug: String) async throws -> Worktree? {
        try Self.requireFolder(agent.projectPath)
        var project = state.projects.first { $0.path == agent.projectPath }
        if project?.isGitRepository != true {
            let found = try await git.project(at: agent.projectPath)
            project = Project(path: agent.projectPath, isGitRepository: found.isGitRepository, setupScript: project?.setupScript ?? found.setupScript)
        }
        guard let project, project.isGitRepository else { return nil }
        return try await git.makeWorktree(for: project, name: slug)
    }

    func agentPaused(_ session: AgentSession) {
        if session.agent.state == .stopped { endSearch(for: session.agent.id) }
        startQueued()
        refresh(session.agent.id)
    }

    func processEnded(_ session: AgentSession) { releaseTranscript(session.agent.id) }

    /// A long conversation is only kept in memory while it is running or being read.
    func releaseTranscript(_ id: Agent.ID) {
        guard let session = sessions[id], !session.isLive, !feeds.values.contains(where: { $0.viewer.openTranscripts.contains(id) }) else { return }
        session.transcript.unload()
    }

    static func requireFolder(_ path: String) throws {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), isFolder.boolValue else {
            throw HostError(path.isEmpty ? "Choose a project folder first." : "There is no folder at \((path as NSString).abbreviatingWithTildeInPath).")
        }
    }
}
#endif
