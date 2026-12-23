import Foundation
import RedcarModel

/// Something worth interrupting a person for.
struct Notice: Equatable, Identifiable {
    /// What clicking it opens, and what an answer given from it belongs to.
    struct Link: Codable, Equatable {
        enum Place: String, Codable { case agent, morning, triggers }
        var place: Place
        var host: UUID
        var agent: Agent.ID?
        /// The request being answered, so a late answer can't land on a newer one.
        var request: String?
        /// Set when the answer is to one of Claude's questions.
        var question: String?
        /// The ticket or pull request to open instead of anything in Redcar.
        var url: URL?
        /// Buttons, in order. Empty means a typed reply at most.
        var options: [String] = []
    }

    /// One per agent, so a newer notice replaces the older one.
    var id: String
    var title: String
    var subtitle = ""
    var body: String
    var link: Link
    /// Whether it can be answered in words from the notification itself.
    var takesReply = false
    var makesSound = false
}

/// Decides what is worth a notice: once per change into waiting, finished or failed.
/// What a host already had when it was first seen is not news.
struct NoticePlanner {
    struct News: Equatable {
        var notices: [Notice] = []
        /// Notices that no longer apply, because the agent moved on.
        var settled: [String] = []
    }

    private struct Seen {
        var agents: [Agent.ID: String] = [:]
        var unread: Set<Agent.ID> = []
        var summaries: Set<UUID> = []
        var activities: Set<UUID> = []
    }

    private var hosts: [UUID: Seen] = [:]

    /// - Parameter isOnScreen: whether the person is looking at this right now.
    mutating func update(_ state: HostState, hostLabel: String?, isOnScreen: (Notice.Link) -> Bool) -> News {
        let now = Seen(
            agents: Dictionary(state.agents.map { ($0.id, Self.stage($0)) }, uniquingKeysWith: { $1 }),
            unread: Set(state.agents.filter(\.isUnread).map(\.id)),
            summaries: Set(state.summaries.filter { $0.state != .writing }.map(\.id)),
            activities: Set(state.recent.map(\.id))
        )
        defer { hosts[state.host.id] = now }
        guard let before = hosts[state.host.id] else { return News() }

        var news = News()
        for agent in state.agents where before.agents[agent.id] != now.agents[agent.id] {
            let notice = Self.notice(for: agent, host: state.host.id, hostLabel: hostLabel)
            if let notice, !isOnScreen(notice.link) { news.notices.append(notice) } else { news.settled.append(Self.id(agent.id)) }
        }
        // Looked at, here or on another device.
        news.settled += before.unread.subtracting(now.unread).map(Self.id)
        news.settled += before.agents.keys.filter { now.agents[$0] == nil }.map(Self.id)
        news.settled.removeAll { id in news.notices.contains { $0.id == id } }

        for summary in state.summaries where now.summaries.contains(summary.id) && !before.summaries.contains(summary.id) {
            let link = Notice.Link(place: .morning, host: state.host.id)
            guard !isOnScreen(link) else { continue }
            if case .failed(let reason) = summary.state {
                news.notices.append(Notice(id: "summary", title: "The morning summary couldn’t be written", body: reason, link: link))
            } else {
                news.notices.append(Notice(id: "summary", title: "Morning summary", body: summary.headline, link: link, makesSound: true))
            }
        }
        // "Tell me" triggers, and what others left to the person.
        for activity in state.recent where activity.kind == .fired && !before.activities.contains(activity.id) {
            guard let status = state.triggers.first(where: { $0.id == activity.triggerID }) else { continue }
            if case .notify = status.trigger.then {} else if activity.needsYou != true { continue }
            let link = Notice.Link(place: activity.agentID == nil ? .triggers : .agent, host: state.host.id, agent: activity.agentID, url: activity.agentID == nil ? activity.webPage : nil)
            news.notices.append(Notice(id: activity.id.uuidString, title: status.trigger.name, body: activity.text, link: link, makesSound: true))
        }
        return news
    }

    /// Changes exactly when there is something new to say. A second question is news; a new title isn't.
    private static func stage(_ agent: Agent) -> String {
        guard agent.state == .waiting, let request = agent.request else { return agent.state.rawValue }
        return request.isBeingChecked ? "checking " + request.id : "waiting " + request.id
    }

    static func id(_ agent: Agent.ID) -> String { "agent-\(agent.uuidString)" }

    static func notice(for agent: Agent, host: UUID, hostLabel: String?) -> Notice? {
        var notice = Notice(id: id(agent.id), title: agent.title, body: agent.activity, link: .init(place: .agent, host: host, agent: agent.id, request: agent.request?.id))
        notice.subtitle = agent.state.title + (hostLabel.map { " on \($0)" } ?? "")
        switch agent.state {
        case .working, .queued, .stopped: return nil
        case .finished: notice.body = agent.outcome ?? agent.activity
        case .failed:
            notice.body = agent.outcome ?? agent.activity
            notice.makesSound = true
        case .waiting:
            notice.makesSound = true
            guard let request = agent.request else { break }
            // It may be answered in a moment without anyone. If not, that is when to say so.
            if request.isBeingChecked { return nil }
            notice.body = request.oneLine
            switch request.kind {
            case .message: notice.takesReply = true
            case .questions(let questions):
                guard questions.count == 1, let question = questions.first else { break }
                notice.link.question = question.text
                notice.takesReply = true
                if !question.allowsSeveral { notice.link.options = question.options.map(\.label) }
            // These start or allow something, so they are answered where all of it can be read.
            case .permission(let permission): notice.body = "\(permission.summary): \(permission.detail)".showingHiddenCharacters
            case .start(let prompt): notice.body = "\(agent.activity). \(prompt)"
            case .place(let question): notice.body = "\(request.summary) \(question.why)"
            case .plan: break
            }
        }
        return notice
    }
}
