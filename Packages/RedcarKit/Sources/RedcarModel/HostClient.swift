import Foundation

/// The only way a UI talks to a host, whether it is this Mac or one across the network.
public protocol HostClient: Sendable {
    /// Starts with `.state`, then sends changes. A new `.state` replaces everything
    /// (after a reconnect, for example). Finishes when the host is gone for good.
    func updates() async -> AsyncStream<HostUpdate>
    func perform(_ command: HostCommand) async throws -> HostResult
}

public enum HostUpdate: Codable, Hashable, Sendable {
    case state(HostState)
    case agent(Agent)
    case agentRemoved(Agent.ID)
    case trigger(TriggerStatus)
    case triggerRemoved(Trigger.ID)
    case activity(Activity)
    case services([ServiceStatus])
    case projects([Project])
    case summary(MorningSummary)
    case settings(HostSettings)
    /// New or changed entries. Sent only for agents opened with `.openTranscript`.
    case transcript(Agent.ID, [TranscriptItem])
}

public enum HostCommand: Codable, Hashable, Sendable {
    // Agents
    /// If the plan's place is a repository the host doesn't have yet, it is cloned first.
    case startAgent(title: String?, AgentPlan, images: [Data] = [])
    /// Starts a new agent on the same job somewhere else, for one with a `projectReason`, and stops that one.
    /// Nothing it did is thrown away. Returns `.agent` with the new one.
    case startOver(Agent.ID, in: Place)
    /// `requestID` is the request being answered; the host refuses it if that request is no longer open.
    case reply(Agent.ID, Reply, requestID: String?)
    /// Ends the current turn and keeps the conversation.
    case interrupt(Agent.ID)
    /// Ends the process, or cancels a queued or waiting start.
    case stop(Agent.ID)
    /// Carries on with an agent that was cut off when Redcar quit.
    case resume(Agent.ID)
    case retitle(Agent.ID, String)
    case setPermissionMode(Agent.ID, PermissionMode)
    case setModel(Agent.ID, String?)
    case setEffort(Agent.ID, Effort?)
    /// Takes back a message that is still in `queuedMessages`.
    case unqueueMessage(Agent.ID, String)
    case markRead(Agent.ID)
    /// Removes the agent from Redcar. `deletingWorktree` is refused if that would lose work.
    case remove(Agent.ID, deletingWorktree: Bool)
    /// Returns `.transcript` and starts `.transcript` updates for this viewer.
    case openTranscript(Agent.ID)
    /// The same in pieces, for viewers that are far away: `.transcriptPart` with the newest entries that changed
    /// after `since`, as many as go in one. Ask again with `before` for the rest.
    case loadTranscriptPart(Agent.ID, since: TranscriptMark?, before: Int?)
    case closeTranscript(Agent.ID)
    case loadChanges(Agent.ID, Changes.Scope)
    /// Reads only. Each step below changes something, and only when the user presses its button. It is
    /// refused if things are no longer as the plan this viewer loaded last said.
    case loadShipPlan(Agent.ID)
    case commit(Agent.ID, message: String)
    case push(Agent.ID)
    case openPullRequest(Agent.ID, title: String, body: String, draft: Bool)
    /// Paths under a project or an agent's folder that match, best first, for `@` completion.
    case searchFiles(folder: String, query: String)
    case listSlashCommands(folder: String)

    // Triggers
    /// Claude writes a trigger from a sentence, or changes `revising` as the sentence says.
    case draftTrigger(String, revising: Trigger?)
    /// Claude describes the question `agent` is asking, for a trigger that always answers `answer`.
    case draftStandingAnswer(Agent.ID, answer: String)
    case previewTrigger(Trigger)
    case saveTrigger(Trigger)
    case deleteTrigger(Trigger.ID)
    case checkTriggerNow(Trigger.ID)

    // Everything else
    case writeSummaryNow
    case addProject(path: String)
    /// Returns `.folders`: the clones the host has found that aren't projects yet. An agent can work there too.
    case loadFolders
    /// Returns `.repositories` that the host doesn't have yet, the most recently changed first.
    case loadRepositories
    /// Changes a project's settings.
    case saveProject(Project)
    case removeProject(path: String)
    case refreshServices
    case saveSettings(HostSettings)
    /// Checks the login before saving it. The token goes to the Keychain.
    case signInToJira(site: String, email: String, token: String)
    case signOutOfJira

    /// Things only the Mac's own window may do: credentials, and settings that decide who can connect.
    public var isForHostOnly: Bool {
        switch self {
        case .saveSettings, .signInToJira, .signOutOfJira: true
        default: false
        }
    }
}

public enum HostResult: Codable, Hashable, Sendable {
    case done
    case agent(Agent.ID)
    case transcript([TranscriptItem])
    case transcriptPart(TranscriptPart)
    case changes(Changes)
    case shipPlan(ShipPlan)
    case files([String])
    case slashCommands([SlashCommand])
    /// A message taken back with `.unqueueMessage`, with its images.
    case message(String, images: [Data])
    case draft(TriggerDraft)
    case preview(TriggerPreview)
    case repositories([Repository])
    /// Absolute paths, the likeliest first.
    case folders([String])
}

/// The connection went after a command was sent and before its answer came. It may have been carried out, so
/// never say that it wasn't.
public struct UnconfirmedError: LocalizedError, Sendable {
    public var message: String
    /// Asks the host what became of the command, as soon as it is back, and returns or throws that. However long
    /// it takes; the command is carried out once. Throws this kind of error again if nobody will ever know,
    /// for example because the host has restarted.
    public let outcome: @Sendable () async throws -> HostResult

    public init(_ message: String, outcome: @escaping @Sendable () async throws -> HostResult) {
        self.message = message
        self.outcome = outcome
    }

    public var errorDescription: String? { message }
}

/// An error whose message is ready to show to a person.
public struct HostError: Error, Codable, Hashable, Sendable, LocalizedError {
    public var message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
