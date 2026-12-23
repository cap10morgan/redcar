import Foundation
import RedcarModel

/// Where agents work, in words. `here` is the host, as `HostModel.here` calls it.
enum PlaceWords {
    static let whichProject = "Which project should this be in?"

    /// What the button that starts an agent does. `isMissing` if the host has looked and doesn't have the repository.
    static func start(in place: Place?, isMissing: Bool) -> String {
        switch place {
        case .repository where isMissing: "Clone and Start"
        case let place?: "Start in \(place.name)"
        case nil: "Start"
        }
    }

    /// About a repository that someone chose. Only the host can tell whether it has it.
    static func clonedIfMissing(here: String) -> String { "Cloned first, if it isn’t on \(here)" }

    /// Below something to choose: what is known about it, and always that it would be cloned.
    static func detail(_ suggestion: Agent.PlaceQuestion.Suggestion, here: String) -> String {
        guard case .repository = suggestion.place, !suggestion.detail.localizedCaseInsensitiveContains("clone") else { return suggestion.detail }
        let clones = "Not on \(here) yet, so it’s cloned first"
        guard let last = suggestion.detail.last else { return clones }
        return suggestion.detail + (".!?…".contains(last) ? " " : ". ") + clones
    }

    /// What a trigger's choice of project means. Nil for a folder, which says it all.
    static func note(on plan: AgentPlan, _ condition: ConditionParts.Kind, here: String) -> String? {
        switch Place(plan.projectPath) {
        case nil: finding(condition, here: here)
        case .repository: "Cloned the first time, if it isn’t on \(here)."
        case .folder: nil
        }
    }

    private static func finding(_ condition: ConditionParts.Kind, here: String) -> String {
        let rest = "Clones it if it isn’t on \(here), and asks you when unsure."
        return switch condition {
        case .jira: "Claude chooses it from your projects and repositories. \(rest)"
        case .schedule: "Claude chooses it from your projects and repositories. \(rest) It then stays with what you answer until you change what the agent is told."
        case .github: "The repository that the issue or pull request is in. \(rest)"
        case .agent: "The one that the agent it’s about works in."
        case .command: "The repository that the script names, or else Claude chooses. \(rest)"
        }
    }

    /// Where an agent would work on something that matches now. Nil if nothing would start, or if the trigger says it already.
    static func place(of match: TriggerPreview.Match, for trigger: Trigger) -> String? {
        guard case .startAgent(let plan) = trigger.then, plan.projectPath.isEmpty else { return nil }
        return switch match.place {
        case .folder: "In \(match.place?.name ?? "")"
        case .repository(let name): "Would clone \(name)"
        case nil: "Claude chooses the project when it fires"
        }
    }

    /// Where the host puts new clones, if nobody has chosen that.
    static func usualCloneFolder(hasProjects: Bool) -> String {
        hasProjects ? "Next to your other projects" : "Where you keep your clones, such as ~/dev, or else in ~/Developer"
    }

    /// What starting an agent over does, before anyone chooses that.
    static func startingOver(in place: Place?, here: String) -> String {
        let start = switch place {
        case nil: "A new agent starts there with the same task."
        case .folder: "A new agent starts in \(place?.name ?? "") with the same task."
        case .repository(let name): "A new agent starts in \(name) with the same task. Redcar clones it first, if it isn’t on \(here)."
        }
        return start + " This one is stopped and kept, with everything it did."
    }
}

extension HostModel {
    /// "this Mac", or the name of another one.
    var here: String { isLocal ? "this Mac" : state.host.name }

    /// Adds a folder as a project and returns the path that it is listed under. That may be another one, such as the
    /// top of the repository it is in.
    func addProject(_ path: String) async throws -> String {
        let path = path.withoutLastSlash
        let before = Set(state.projects.map(\.path))
        do { _ = try await perform(.addProject(path: path)) } catch is UnconfirmedError {
            // Doing it twice does no harm.
            throw HostError("The connection to \(state.host.name) was lost. Try again.")
        }
        let around = state.projects.map(\.path).filter { path == $0 || path.hasPrefix($0 + "/") }.max { $0.count < $1.count }
        return around ?? state.projects.first { !before.contains($0.path) }?.path ?? path
    }
}

extension Agent {
    /// Where its files are, once it has any. Until Redcar knows its project there is nothing to read, open or push.
    var folder: String? { place?.isFolder == true && workingPath.hasPrefix("/") ? workingPath : nil }
    /// Redcar is finding or cloning it. The agent isn't waiting for others to finish.
    var isGettingItsProject: Bool { state == .queued && folder == nil }
    /// It waits for a yes, or for someone to say where, before it does anything.
    var isAskingToStart: Bool {
        switch request?.kind {
        case .start, .place: true
        default: false
        }
    }
    /// Someone had to choose where it works, so that can have been wrong. Until it starts, its card asks for that anyway.
    var canStartOver: Bool { projectReason != nil && !isAskingToStart }
}

private extension Place {
    var isFolder: Bool { if case .folder = self { true } else { false } }
}
