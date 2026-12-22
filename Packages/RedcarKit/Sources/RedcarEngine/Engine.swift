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
    let render: Render
    let now: @Sendable () -> Date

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
    private let folderWatcher = FolderWatcher()
    private var folderChecks: FolderChecks<Agent.ID>!
    /// The folders watched for each agent, and the one it worked in when they were looked up.
    private var watchedFolders: [Agent.ID: (path: String, folders: [String])] = [:]
    /// Agents whose pull request is to be asked about after the next look at their folder.
    private var wantsPullRequest: Set<Agent.ID> = []
    /// Being taken away; nothing more may be asked of them.
    var removing: Set<Agent.ID> = []

    /// - Parameters:
    ///   - starters: Triggers for a first launch. Those that are on are held off until Claude Code is found.
    ///   - renderPrompt: The text of the trigger's action with its `{{…}}` filled in.
    public convenience init(
        storage: Storage, git: any GitWorking, watcher: any TriggerWatching, writer: any TriggerWriting,
        summaries: any SummaryWriting, services: any ServiceChecking, claude: ClaudeLauncher = .standard,
        starters: [Trigger] = [], hostName: String, appVersion: String,
        renderPrompt: @escaping Render, now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.init(storage: storage, git: git, watcher: watcher, writer: writer, summaries: summaries, services: services, claude: claude,
                  starters: starters, hostName: hostName, appVersion: appVersion, renderPrompt: renderPrompt, now: now, timing: .init(), refreshEvery: .seconds(120))
    }

    init(
        storage: Storage, git: any GitWorking, watcher: any TriggerWatching, writer: any TriggerWriting,
        summaries: any SummaryWriting, services: any ServiceChecking, claude: ClaudeLauncher,
        starters: [Trigger], hostName: String, appVersion: String,
        renderPrompt: @escaping Render, now: @escaping @Sendable () -> Date, timing: AgentSession.Timing, refreshEvery: Duration
    ) {
        disk = Disk(storage)
        self.git = git
        self.watcher = watcher
        self.writer = writer
        summaryWriter = summaries
        self.services = services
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
        watcher.onStatus = { [weak self] status in self?.adopt(status) }
        watchTriggers()
        checkServices()
        startQueued()
        background.append(Task { [weak self, refreshEvery] in
            while !Task.isCancelled {
                try? await Task.sleep(for: refreshEvery)
                guard !Task.isCancelled else { return }
                self?.resumeAfterLimits()
                // Folders on another machine don't say when they change.
                self?.state.agents.forEach { self?.folderChecks.ask($0.id) }
                await self?.refreshPullRequests()
            }
        })
        // What changed while Redcar wasn't running.
        state.agents.forEach { folderChecks.ask($0.id) }
        background.append(Task { [weak self] in await self?.refreshPullRequests() })
    }

    /// Ends every Claude process, saves, and lets viewers know this host is gone.
    public func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        for task in background + [saveRecent, summaryTask, serviceCheck].compactMap(\.self) { task.cancel() }
        watcher.stop()
        folderWatcher.stop()
        folderChecks.stop()
        await withTaskGroup(of: Void.self) { group in
            for session in sessions.values { group.addTask { await session.quit() } }
        }
        disk.save(state.recent, "recent.json")
        saveTriggers()
        disk.flush()
        for feed in feeds.values { feed.close() }
        feeds = [:]
    }

    // MARK: - Files

    private struct HostFile: Codable {
        var id: UUID
        var heldStarters: Set<Trigger.ID> = []
    }

    private func load(starters: [Trigger]) {
        let storage = disk.storage
        if let file = storage.load(HostFile.self, "host.json") {
            state.host.id = file.id
            heldStarters = file.heldStarters
        }
        trust = storage.load(Trust.self, "trust.json") ?? Trust()
        state.settings = storage.load(HostSettings.self, "settings.json") ?? HostSettings()
        state.projects = storage.load([Project].self, "projects.json") ?? []
        state.recent = Array((storage.load([Activity].self, "recent.json") ?? []).prefix(HostState.recentLimit))
        state.summaries = (storage.load([MorningSummary].self, "summaries.json") ?? []).map { summary in
            guard summary.state == .writing else { return summary }
            var summary = summary
            summary.state = .failed("Redcar quit while writing this summary.")
            return summary
        }
        if let triggers = storage.load([TriggerStatus].self, "triggers.json") {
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
    }

    func saveHost() { disk.save(HostFile(id: state.host.id, heldStarters: heldStarters), "host.json") }
    func saveTriggers() { disk.save(state.triggers, "triggers.json") }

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
    func record(_ kind: Activity.Kind, _ text: String, agent: Agent.ID? = nil, trigger: Trigger.ID? = nil, url: URL? = nil) -> Activity {
        let activity = Activity(date: now(), kind: kind, text: text, agentID: agent, triggerID: trigger, url: url?.scheme == "https" ? url : nil)
        publish(.activity(activity))
        if saveRecent == nil, !isShuttingDown {
            saveRecent = Task { [weak self] in
                try? await Task.sleep(for: .seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.saveRecent = nil
                self.disk.save(self.state.recent, "recent.json")
            }
        }
        return activity
    }

    // MARK: - The queue

    /// Starts as many queued agents as there are places, the one that has waited longest first.
    func startQueued() {
        guard isRunning, !isShuttingDown else { return }
        var free = max(1, state.settings.maxWorkingAgents) - sessions.values.count { $0.agent.state == .working }
        guard free > 0 else { return }
        let queued = sessions.values.filter { $0.agent.state == .queued && !removing.contains($0.agent.id) }
            .sorted { ($0.work.queuedAt ?? $0.agent.createdAt) < ($1.work.queuedAt ?? $1.agent.createdAt) }
        for session in queued where free > 0 {
            session.begin()
            free -= 1
        }
    }

    // MARK: - Changes and pull requests

    /// After a turn: what did it change, and is there a pull request now?
    func refresh(_ id: Agent.ID) {
        guard !isShuttingDown, sessions[id] != nil else { return }
        wantsPullRequest.insert(id)
        folderChecks.ask(id, atOnce: true)
    }

    private func lookAtFolder(of id: Agent.ID) async {
        guard let session = sessions[id], session.isInItsFolder else { return }
        let agent = session.agent, path = agent.workingPath
        // Before looking, so that no change falls in between.
        if watchedFolders[id]?.path != path {
            watchedFolders[id] = (path, await git.foldersToWatch(for: path))
            watchFolders()
        }
        let count = await git.changeCount(at: path)
        do {
            let unpushed = try await git.unpushed(at: path, branch: agent.branch)
            guard session.agent.workingPath == path else { return folderChecks.ask(id) }
            session.setUnpushed(unpushed)
        } catch {
            // What was known last stands. An agent may be in the middle of something, so this isn't worth a word.
        }
        session.setChanges(count)
        if wantsPullRequest.remove(id) != nil { Task { await refreshPullRequests(only: id) } }
    }

    private func foldersChanged(_ folders: Set<String>) {
        for (id, watched) in watchedFolders where !folders.isDisjoint(with: watched.folders) { folderChecks.ask(id) }
    }

    private func watchFolders() {
        watchedFolders = watchedFolders.filter { sessions[$0.key] != nil }
        guard !isShuttingDown else { return }
        folderWatcher.watch(Set(watchedFolders.values.flatMap(\.folders)))
    }

    func forgetFolder(of id: Agent.ID) {
        watchedFolders[id] = nil
        watchFolders()
    }

    /// Asks about agents that have a branch of their own and whose pull request, if any, isn't over.
    private func refreshPullRequests(only id: Agent.ID? = nil) async {
        let aDayAgo = now().addingTimeInterval(-24 * 3600)
        let wanted = state.agents.filter { agent in
            guard agent.branch != nil, id == nil || agent.id == id else { return false }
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
                if let branch = agent.branch, let pull = found[branch] { sessions[agent.id]?.setPullRequest(pull) }
            }
        }
    }
}

// MARK: - What sessions report

extension Engine: AgentSessionOwner {
    var claudePath: String { state.settings.claudePath }

    func agentChanged(_ agent: Agent) {
        publish(.agent(agent))
        if watchedFolders[agent.id]?.path != agent.workingPath, sessions[agent.id]?.isInItsFolder == true { folderChecks.ask(agent.id) }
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
