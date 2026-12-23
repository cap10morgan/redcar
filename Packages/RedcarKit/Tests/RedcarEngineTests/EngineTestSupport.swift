#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Synchronization
import Testing

/// An engine in a folder of its own, with a stand-in for `claude` and for everything outside.
@MainActor
final class TestHost {
    let root: URL
    let project: String
    let git = FakeGit()
    let watcher = FakeWatcher()
    let writer = FakeWriter()
    let summaries = FakeSummaries()
    let services = FakeServices()
    let repositories: FakeRepositories
    let chooser = FakeChooser()
    private(set) var engine: Engine
    let client: any HostClient
    private let build: @MainActor () -> Engine

    init(
        starters: [Trigger] = [], idleLimit: Duration = .seconds(60), stopPatience: Duration = .seconds(5),
        claude: ClaudeLauncher? = nil, now: @escaping @Sendable () -> Date = { .now }, starting: Bool = true,
        reusing old: TestHost? = nil, realGit box: GitSandbox? = nil, realRepositories: GitHubRepositories? = nil,
        realChooser: ClaudeOneShot? = nil, in folder: URL = FileManager.default.temporaryDirectory
    ) throws {
        let root = old?.root ?? folder.appending(path: "redcar-engine-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        self.root = root
        repositories = FakeRepositories(git: git)
        project = box?.shop ?? root.appending(path: "shop").path
        for folder in [root.path, project] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true) }
        let launcher = try claude ?? Self.fakeClaude(in: root)
        let git: any GitWorking = box?.worker ?? git, watcher = watcher, writer = writer, summaries = summaries, services = services, repositories: any RepositoryKeeping = realRepositories ?? repositories, chooser: any ClaudeAnswering = realChooser ?? chooser
        build = {
            Engine(
                storage: Storage(root: root.appending(path: "store")), git: git, watcher: watcher, writer: writer, summaries: summaries, services: services,
                repositories: repositories, finder: ProjectFinder(claude: chooser), home: root.appending(path: "home").path, patience: [.milliseconds(5), .milliseconds(5)], claude: launcher, starters: starters, hostName: "Test Mac", appVersion: "1.0",
                renderPrompt: { trigger, event in
                    let template = switch trigger.then {
                    case .startAgent(let plan): plan.prompt
                    case .reply(let text), .notify(let text): text
                    case .morningSummary: ""
                    }
                    return template.replacingOccurrences(of: "{{title}}", with: event.title).replacingOccurrences(of: "{{details}}", with: event.fields["details"] ?? "")
                },
                now: now, timing: .init(idleLimit: idleLimit, stopPatience: stopPatience, controlPatience: .seconds(5)), refreshEvery: .seconds(3600)
            )
        }
        engine = build()
        client = engine.client(deviceName: nil)
        if starting { engine.start() }
    }

    static func fakeClaude(in root: URL) throws -> ClaudeLauncher {
        let script = root.appending(path: "claude")
        let log = root.appending(path: "claude.log").path
        let source = try #require(Bundle.module.url(forResource: "fake-claude", withExtension: "pl", subdirectory: "Fixtures/claude"))
        if !FileManager.default.fileExists(atPath: script.path) {
            try FileManager.default.copyItem(at: source, to: script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        }
        return ClaudeLauncher(locate: { $0 == "missing" ? nil : script.path }, environment: { ["PATH": "/usr/bin:/bin", "FAKE_LOG": log, "FAKE_CAPTURES": source.deletingLastPathComponent().path] })
    }

    /// Everything the stand-in was started with and told, oldest first.
    var log: [JSONValue] {
        let text = (try? String(contentsOf: root.appending(path: "claude.log"), encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { JSONValue(data: Data($0.utf8)) }
    }

    var launches: [[String]] { log.compactMap { $0["args"]?.array?.compactMap(\.string) } }
    var processIDs: [pid_t] { log.compactMap { $0["pid"]?.integer.map(pid_t.init) } }
    /// The texts of user messages Claude was sent.
    var said: [String] {
        log.compactMap { line in
            let content = line["message"]?["content"]
            return content?.string ?? content?.array?.compactMap { $0["text"]?.string }.joined()
        }
    }
    /// Decisions on questions and permissions.
    var decisions: [JSONValue] { log.compactMap { $0["response"]?["response"] } }

    // MARK: Doing things

    @discardableResult
    func start(_ prompt: String, asksFirst: Bool = false, worktree: Bool = false, mode: PermissionMode = .acceptEdits) async throws -> Agent.ID {
        let result = try await client.perform(.startAgent(title: nil, AgentPlan(prompt: prompt, projectPath: project, permissionMode: mode, usesWorktree: worktree, asksFirst: asksFirst)))
        guard case .agent(let id) = result else { throw HostError("No agent") }
        return id
    }

    func reply(_ id: Agent.ID, _ reply: Reply) async throws {
        _ = try await client.perform(.reply(id, reply, requestID: agent(id).request?.id))
    }

    func say(_ id: Agent.ID, _ text: String) async throws { _ = try await client.perform(.reply(id, .text(text), requestID: nil)) }

    func agent(_ id: Agent.ID) -> Agent {
        engine.state.agents.first { $0.id == id } ?? Agent(title: "Gone", reason: .person(device: nil), state: .stopped, activity: "", projectPath: "")
    }

    /// A folder that is a checkout of these repositories. It isn't one of the projects.
    @discardableResult
    func checkout(_ path: String, _ repositories: String...) throws -> String {
        let path = root.appending(path: path).path
        try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
        git.set { $0.repositories[path] = repositories }
        self.repositories.set { $0.clones.append(LocalClone(path: path, repositories: repositories)) }
        return path
    }

    func session(_ id: Agent.ID) throws -> AgentSession { try engine.session(id) }

    func transcript(_ id: Agent.ID) async throws -> [TranscriptItem] { try await session(id).transcript.all() }

    /// Waits for something to become true, and says what the agents look like if it doesn't.
    func wait(_ what: String, seconds: Double = 60, location: SourceLocation = #_sourceLocation, for condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(seconds)
        while !condition() {
            if ContinuousClock.now > end {
                let agents = engine.state.agents.map { "\($0.title): \($0.state) – \($0.activity)" }.joined(separator: "; ")
                Issue.record("Gave up waiting for: \(what). Agents: \(agents)", sourceLocation: location)
                throw HostError("Timed out")
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    func wait(_ id: Agent.ID, _ state: Agent.State, location: SourceLocation = #_sourceLocation) async throws {
        try await wait("\(state)", location: location) { agent(id).state == state }
    }

    @discardableResult
    func add(_ trigger: Trigger) async throws -> Trigger {
        _ = try await client.perform(.saveTrigger(trigger))
        return trigger
    }

    /// Ends this engine as quitting does and opens the same files again.
    func restarted(starting: Bool = true) async throws -> TestHost {
        await engine.shutdown()
        return try TestHost(starting: starting, reusing: self)
    }

    /// Ends every process and removes every file. A process that is left over is a failure.
    func close() async {
        await engine.shutdown()
        for pid in processIDs {
            for _ in 0..<200 where kill(pid, 0) == 0 { await sleepRegardless(.milliseconds(10)) }
            #expect(kill(pid, 0) != 0, "claude \(pid) was left running")
        }
        try? FileManager.default.removeItem(at: root)
    }
}

/// Runs a test against a host and cleans up whatever happens.
@MainActor
func withHost(_ host: TestHost, _ body: (TestHost) async throws -> Void) async throws {
    do {
        try await body(host)
    } catch {
        await host.close()
        throw error
    }
    await host.close()
}

/// Sleeps also in a task that was cancelled. `Task.sleep` returns at once there, so a loop around it never lets go of
/// its thread, and a Mac with few cores has few of those.
func sleepRegardless(_ duration: Duration) async {
    try? await Task.detached { try await Task.sleep(for: duration) }.value
}

func asking(_ about: String? = nil, example: String? = nil, from trigger: Trigger.ID? = nil) -> Trigger.Condition {
    .agent(.init(moment: .asks, about: about, example: example, fromTrigger: trigger))
}

final class FakeGit: GitWorking {
    struct Behaviour {
        var isRepository = true
        var worktreeProblem: String?
        var removalProblem: String?
        var delay = Duration.zero
        var asked = 0
        var made: [String] = []
        var removed: [String] = []
        var kept: String?
        /// What was pushed, committed or opened, as the person saw it.
        var shipped: [ShipPlan] = []
        var pulls: [String: Agent.PullRequest] = [:]
        /// Nil when git can't tell.
        var unpushed: Agent.Unpushed? = .init(files: 0, commits: 0)
        var pullCalls = 0
        /// What each folder brings, and what of that is new on its branch.
        var runnable: (all: [RunnableFile], changed: [RunnableFile]) = ([], [])
        /// What is checked out, by folder.
        var branches: [String: String] = [:]
        /// By project path.
        var repositories: [String: [String]] = [:]
        var currentRepositories: [String: String] = [:]
        /// Projects whose name on GitHub was asked for, and how many at once.
        var named: [String] = []
        var naming = 0
        var mostNaming = 0
        /// Every folder it was to look at.
        var folders: Set<String> = []
    }

    private let state = Mutex(Behaviour())
    var behaviour: Behaviour { state.withLock { $0 } }
    func set(_ change: (inout Behaviour) -> Void) { state.withLock { change(&$0) } }
    private func look(_ path: String) { set { $0.folders.insert(path) } }

    func project(at path: String) async throws -> Project { look(path); return Project(path: path, isGitRepository: behaviour.isRepository) }
    func makeWorktree(for project: Project, name: String) async throws -> Worktree {
        set { $0.asked += 1 }
        // Like a git that is too far along to be stopped.
        await sleepRegardless(behaviour.delay)
        if let problem = behaviour.worktreeProblem { throw HostError(problem) }
        let path = "\(project.path)-\(name)"
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        set { $0.made.append(name) }
        return Worktree(path: path, branch: "redcar/\(name)")
    }
    func removeWorktree(_ worktree: Worktree, project: String) async throws -> String? {
        if let problem = behaviour.removalProblem { throw HostError(problem) }
        set { $0.removed.append(worktree.path) }
        try FileManager.default.removeItem(atPath: worktree.path)
        return behaviour.kept
    }
    func runnableFiles(in folder: String, changedOnly: Bool) async -> [RunnableFile] { look(folder); return changedOnly ? behaviour.runnable.changed : behaviour.runnable.all }
    func repositories(at path: String) async -> [String] { look(path); return behaviour.repositories[path] ?? [] }
    func currentRepository(at path: String) async -> String? {
        set { $0.named.append(path); $0.naming += 1; $0.mostNaming = max($0.mostNaming, $0.naming) }
        defer { set { $0.naming -= 1 } }
        try? await Task.sleep(for: .milliseconds(20))
        return behaviour.currentRepositories[path]
    }
    func changeCount(at path: String) async -> Agent.ChangeCount? { look(path); return .init(files: 1, added: 2, removed: 3) }
    func unpushed(_ question: UnpushedQuestion, tell: @escaping @Sendable (UnpushedNews) -> Void) async throws -> Agent.Unpushed? {
        look(question.path)
        guard let unpushed = behaviour.unpushed else { throw HostError("Another git process seems to be running.") }
        return unpushed
    }
    func repositoriesWithWork(in path: String) async throws -> Int { look(path); return 0 }
    func folderToWatch(for path: String) async -> WatchedFolder { look(path); return WatchedFolder(folder: path.realPath) }
    func refs(in folder: String) async -> [String: String]? { nil }
    func changes(at path: String, scope: Changes.Scope) async throws -> Changes { look(path); return Changes(base: path) }
    func shipPlan(for agent: Agent) async throws -> ShipPlan { ShipPlan(branch: agent.branch ?? "") }
    func commit(at path: String, message: String, asShown plan: ShipPlan) async throws { set { $0.shipped.append(plan) } }
    func push(at path: String, asShown plan: ShipPlan) async throws { set { $0.shipped.append(plan) } }
    func openPullRequest(at path: String, title: String, body: String, draft: Bool, asShown plan: ShipPlan) async throws -> Agent.PullRequest {
        set { $0.shipped.append(plan) }
        return .init(number: 7, url: try #require(URL(string: "https://example.com/7")), state: draft ? .draft : .open)
    }
    func pullRequests(project: String, branches: [String]) async -> [String: Agent.PullRequest] {
        look(project)
        set { $0.pullCalls += 1 }
        return behaviour.pulls
    }
    func ownBranch(at path: String, since date: Date) async -> String? { look(path); return behaviour.branches[path] }
    func searchFiles(in folder: String, query: String) async throws -> [String] { [query] }
    func slashCommands(in folder: String) async -> [SlashCommand] { [] }
}

/// GitHub, and the clones on this Mac, as a test sets them.
final class FakeRepositories: RepositoryKeeping {
    struct Behaviour {
        var clones: [LocalClone] = []
        /// The user's own.
        var reachable: [Repository] = []
        /// Everyone's, by the name asked for.
        var others: [String: RepositoryFacts] = [:]
        var mentioning: [String: [String: Int]] = [:]
        var recentWork: [String: [String]] = [:]
        /// How many questions to GitHub fail because nobody answers.
        var offline = 0
        var cloneProblem: String?
        /// Clones take until this is false.
        var isHeld = false
        /// A look at the folders takes until this is false, and misses what comes meanwhile.
        var isLooking = false
        var searched: [[String]] = []
        var asked: [String] = []
        var cloned: [String] = []
        var cancelled = 0
    }

    private let state = Mutex(Behaviour())
    private let git: FakeGit
    init(git: FakeGit) { self.git = git }
    var behaviour: Behaviour { state.withLock { $0 } }
    func set(_ change: (inout Behaviour) -> Void) { state.withLock { change(&$0) } }

    private func reach() throws {
        try state.withLock { state in
            guard state.offline > 0 else { return }
            state.offline -= 1
            throw CheckFailure("Couldn’t reach GitHub. Redcar will keep trying.", isOffline: true)
        }
    }

    func clones(in folders: [String]) async -> [LocalClone] {
        set { $0.searched.append(folders) }
        let found = behaviour.clones.filter { folders.contains(($0.path as NSString).deletingLastPathComponent) }
        while behaviour.isLooking { await sleepRegardless(.milliseconds(5)) }
        return found
    }

    func reachable() async throws -> [Repository] {
        try reach()
        return behaviour.reachable
    }

    func facts(_ name: String) async throws -> RepositoryFacts {
        set { $0.asked.append(name) }
        try reach()
        if let known = behaviour.others[name] { return known }
        guard let mine = behaviour.reachable.first(where: { $0.name.lowercased() == name.lowercased() }) else { throw HostError("GitHub has no \(name), or your account can’t see it.") }
        return RepositoryFacts(name: mine.name, about: mine.about, isTheUsers: true)
    }

    func mentioning(_ text: String) async -> [String: Int] { behaviour.mentioning[text] ?? [:] }
    func recentWork() async -> [String: [String]] { behaviour.recentWork }

    func clone(_ name: String, into folder: String) async throws -> String {
        set { $0.cloned.append(name) }
        do {
            while behaviour.isHeld { try await Task.sleep(for: .milliseconds(5)) }
        } catch {
            set { $0.cancelled += 1 }
            throw error
        }
        if let problem = behaviour.cloneProblem { throw HostError(problem) }
        let path = "\(folder)/\((name as NSString).lastPathComponent)"
        try FileManager.default.createDirectory(atPath: path + "/.git", withIntermediateDirectories: true)
        git.set { $0.repositories[path] = [name] }
        set { $0.clones.append(LocalClone(path: path, repositories: [name])) }
        return path
    }
}

/// Stands in for the Claude that chooses a project. It knows places by name, as a person would.
final class FakeChooser: ClaudeAnswering {
    struct Behaviour {
        /// Nil for "none".
        var place: String?
        var isUnsure = false
        var others: [String] = []
        /// Answers with this instead of the id of `place`.
        var id: String?
        var problem: String?
        /// Thinks until this is false.
        var isHeld = false
        /// Answers also if nobody wants to know any more.
        var isDeaf = false
        var prompts: [String] = []
        var atOnce = 0
        var mostAtOnce = 0
    }

    private let state = Mutex(Behaviour())
    var behaviour: Behaviour { state.withLock { $0 } }
    func set(_ change: (inout Behaviour) -> Void) { state.withLock { change(&$0) } }

    /// The id that the line about `name` begins with.
    static func id(of name: String, in prompt: String) -> String? {
        prompt.split(separator: "\n").first { $0.contains(#/^\d+: /#) && $0.split(separator: " ").dropFirst().first == name[...] }.map { String($0.prefix { $0 != ":" }) }
    }

    func answer<T: Decodable & Sendable>(_ type: T.Type, prompt: String, schema: String, quality: ClaudeQuality) async throws -> T {
        set { $0.prompts.append(prompt); $0.atOnce += 1; $0.mostAtOnce = max($0.mostAtOnce, $0.atOnce) }
        defer { set { $0.atOnce -= 1 } }
        let now = behaviour
        while behaviour.isHeld {
            await sleepRegardless(.milliseconds(5))
            if !now.isDeaf { try Task.checkCancellation() }
        }
        if let problem = now.problem { throw HostError(problem) }
        let answer: [String: JSONValue] = [
            "choice": .string(now.id ?? now.place.flatMap { Self.id(of: $0, in: prompt) } ?? "none"), "confidence": .string(now.isUnsure ? "unsure" : "likely"),
            "reason": "The ticket is about the cart.", "others": .array(now.others.compactMap { Self.id(of: $0, in: prompt) }.map(JSONValue.string)),
        ]
        return try JSONDecoder().decode(type, from: JSONValue.object(answer).data())
    }
}

@MainActor
final class FakeWatcher: TriggerWatching {
    var onFire: ((Trigger, TriggerEvent) -> Void)?
    var onStatus: ((TriggerStatus) -> Void)?
    var willFire: ((Trigger, [TriggerEvent]) async -> Void)?
    var watched: [Trigger] = []
    var watchCalls = 0
    var shown = TriggerPreview(problem: "previewed")
    var isStopped = false
    var asked: [(moment: Trigger.AgentCondition.Moment, text: String, among: [Trigger])] = []
    /// Matches slowly when set, so that a person can get in first.
    var delay = Duration.zero
    /// Whether anything matches at all.
    var answers = true

    /// As the real one does.
    func fire(_ trigger: Trigger, _ event: TriggerEvent) async {
        await willFire?(trigger, [event])
        onFire?(trigger, event)
    }

    func watch(_ triggers: [Trigger], everySeconds: Int) { watched = triggers; watchCalls += 1 }
    func stop() { isStopped = true }
    func checkNow(_ id: Trigger.ID) async {}
    func preview(_ trigger: Trigger) async -> TriggerPreview { shown }
    func match(_ moment: Trigger.AgentCondition.Moment, text: String, agent: Agent, among triggers: [Trigger]) async -> Trigger? {
        asked.append((moment, text, triggers))
        try? await Task.sleep(for: delay)
        return answers ? triggers.first : nil
    }
}

struct FakeWriter: TriggerWriting {
    func draft(_ text: String, revising: Trigger?, projects: [Project], triggers: [Trigger], settings: HostSettings) async throws -> TriggerDraft {
        TriggerDraft(trigger: Trigger(name: text, when: .github(query: "is:pr"), then: .notify(text: "x")))
    }
    func draftStandingAnswer(to question: String, agent: Agent, answer: String) async throws -> TriggerDraft {
        TriggerDraft(trigger: Trigger(name: "Answer", isOn: true, when: asking("about \(question)"), then: .reply(text: answer)))
    }
}

final class FakeSummaries: SummaryWriting {
    let problem = Mutex<String?>(nil)
    let calls = Mutex(0)
    let since = Mutex<Date?>(nil)
    func write(since: Date, agents: [Agent], recent: [Activity], waitsForNetwork: Bool) async throws -> MorningSummary {
        calls.withLock { $0 += 1 }
        try await Task.sleep(for: .milliseconds(50))
        if let problem = problem.withLock({ $0 }) { throw HostError(problem) }
        return MorningSummary(since: self.since.withLock { $0 } ?? since, state: .ready, headline: "All quiet")
    }
}

final class FakeServices: ServiceChecking {
    let claudeWorks = Mutex(true)
    func check(claudePath: String) async -> [ServiceStatus] {
        [ServiceStatus(service: .claude, condition: claudeWorks.withLock { $0 } ? .ready(account: "2.1") : .needsSetup("Install Claude Code."))]
    }
    func signInToJira(site: String, email: String, token: String) async throws {}
    func signOutOfJira() async throws {}
}
#endif
