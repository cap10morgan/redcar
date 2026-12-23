#if os(macOS)
import Foundation
import RedcarModel

extension Engine {
    /// The engine as the app runs it: real git, GitHub, Jira and Claude Code. Throws if another copy of Redcar
    /// uses the same folder. In a folder other than the standard one, it has a Jira sign-in of its own.
    public static func standard(storage: Storage = .standard, hostName: String, appVersion: String) throws -> Engine {
        guard let lock = FolderLock(storage) else { throw HostError("Redcar is already open on this Mac.") }
        let isReal = storage.root.path.realPath == Storage.standard.root.path.realPath
        let jira = JiraClient(secrets: isReal ? KeychainItem.jira : SecretFile(url: storage.url("jira-sign-in")))
        let settings = SettingsReader()
        let claude = ClaudeOneShot { await settings.current.claudePath }
        let engine = Engine(
            storage: storage,
            git: GitWorker(memory: storage.url("remotes.json")),
            watcher: TriggerWatcher(storage: storage, claude: claude, jira: jira),
            writer: TriggerWriter(claude: claude),
            summaries: SummaryWriter(claude: claude, collector: SummaryCollector(jira: jira), reviewSearch: {
                let search = await settings.current.reviewSearch
                return search.isEmpty ? nil : search
            }),
            services: Services(jira: jira),
            repositories: NoRepositories(),
            finder: ProjectFinder(claude: claude),
            starters: StarterTriggers.make(),
            hostName: hostName,
            appVersion: appVersion,
            renderPrompt: Self.fillIn
        )
        settings.engine = engine
        engine.lock = lock
        Task { [weak engine] in
            await UserEnvironment.shared.onProblem { words in
                Task { @MainActor in engine?.record(.problem, words) }
            }
        }
        return engine
    }

    /// Fills in the text of a trigger's action for what happened.
    static let fillIn: Render = { trigger, event in
        switch trigger.then {
        case .startAgent(let plan): PromptTemplate.prompt(plan.prompt, for: event)
        case .notify(let text): PromptTemplate.text(text, for: event)
        case .reply(let text): text
        case .morningSummary: ""
        }
    }
}

/// Stands in for what asks GitHub and clones, until that is there.
private struct NoRepositories: RepositoryKeeping {
    func clones(in folders: [String]) async -> [LocalClone] { [] }
    func reachable() async throws -> [Repository] { throw HostError("Not built yet.") }
    func facts(_ name: String) async throws -> RepositoryFacts { throw HostError("Not built yet.") }
    func mentioning(_ text: String) async -> [String] { [] }
    func clone(_ name: String, into folder: String) async throws -> String { throw HostError("Not built yet.") }
}

/// Lets what the engine is made of see its settings as they are now.
@MainActor
private final class SettingsReader {
    weak var engine: Engine?
    nonisolated init() {}
    var current: HostSettings { engine?.state.settings ?? HostSettings() }
}
#endif
