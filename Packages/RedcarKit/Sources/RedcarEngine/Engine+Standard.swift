#if os(macOS)
import Foundation
import RedcarModel

extension Engine {
    /// The engine as the app runs it: real git, GitHub, Jira and Claude Code.
    public static func standard(storage: Storage = .standard, hostName: String, appVersion: String) -> Engine {
        let settings = SettingsReader()
        let claude = ClaudeOneShot { await settings.current.claudePath }
        let engine = Engine(
            storage: storage,
            git: GitWorker(memory: storage.url("remotes.json")),
            watcher: TriggerWatcher(storage: storage, claude: claude),
            writer: TriggerWriter(claude: claude),
            summaries: SummaryWriter(claude: claude) {
                let search = await settings.current.reviewSearch
                return search.isEmpty ? nil : search
            },
            services: Services(),
            starters: StarterTriggers.make(),
            hostName: hostName,
            appVersion: appVersion,
            renderPrompt: Self.fillIn
        )
        settings.engine = engine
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

/// Lets what the engine is made of see its settings as they are now.
@MainActor
private final class SettingsReader {
    weak var engine: Engine?
    nonisolated init() {}
    var current: HostSettings { engine?.state.settings ?? HostSettings() }
}
#endif
