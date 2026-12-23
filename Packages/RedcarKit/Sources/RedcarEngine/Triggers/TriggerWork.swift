#if os(macOS)
import Foundation
import RedcarModel

/// What happened, in the words a prompt template can use.
public struct TriggerEvent: Codable, Hashable, Sendable {
    /// Stable for the thing that matched, such as `SHOP-148` or a pull request's address.
    public var id: String
    public var title: String
    public var url: URL?
    /// `key`, `repo`, `number`, `author`, `details`. From Jira also `project`, `components`, `labels`, `parent` and
    /// `type`, which only help to find the project and can't be put in a prompt.
    public var fields: [String: String]
    /// One line for the UI: "SHOP-148 moved to In Progress".
    public var summary: String
    /// The agent this is about, for `agent` conditions.
    public var agentID: Agent.ID?

    public init(id: String, title: String, url: URL? = nil, fields: [String: String] = [:], summary: String, agentID: Agent.ID? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.fields = fields
        self.summary = summary
        self.agentID = agentID
    }
}

/// Watches the outside world and decides when triggers fire. It never acts: `Engine` does.
@MainActor
public protocol TriggerWatching: AnyObject {
    /// Called once per thing that newly matched, after it has been recorded as seen.
    var onFire: ((Trigger, TriggerEvent) -> Void)? { get set }
    var onStatus: ((TriggerStatus) -> Void)? { get set }
    /// Called and waited for before `onFire`, while nothing is recorded yet: what it finds out can't cost the event.
    var willFire: ((Trigger, [TriggerEvent]) async -> Void)? { get set }

    /// Starts watching, or adopts a changed list. Only triggers that are on are checked.
    func watch(_ triggers: [Trigger], everySeconds: Int)
    func stop()
    func checkNow(_ id: Trigger.ID) async
    func preview(_ trigger: Trigger) async -> TriggerPreview
    /// The standing trigger that fits what an agent just did, if one clearly does.
    func match(_ moment: Trigger.AgentCondition.Moment, text: String, agent: Agent, among triggers: [Trigger]) async -> Trigger?
}

/// Turns a person's sentence into a trigger.
public protocol TriggerWriting: Sendable {
    func draft(_ text: String, revising: Trigger?, projects: [Project], triggers: [Trigger], settings: HostSettings) async throws -> TriggerDraft
    func draftStandingAnswer(to question: String, agent: Agent, answer: String) async throws -> TriggerDraft
}

public protocol SummaryWriting: Sendable {
    /// Fills in a summary for the time since `since`. Gaps are reported in the summary, not thrown.
    /// `waitsForNetwork` is for one nobody is waiting for: the Mac may have just woken.
    func write(since: Date, agents: [Agent], recent: [Activity], waitsForNetwork: Bool) async throws -> MorningSummary
}

public protocol ServiceChecking: Sendable {
    func check(claudePath: String) async -> [ServiceStatus]
    func signInToJira(site: String, email: String, token: String) async throws
    func signOutOfJira() async throws
}
#endif
