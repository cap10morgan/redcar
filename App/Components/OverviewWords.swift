import Foundation
import RedcarModel

/// The one sentence at the top of Overview and the menu bar item.
enum OverviewWords {
    static func headline(_ hosts: [HostState]) -> String {
        let agents = hosts.flatMap(\.agents)
        let working = agents.count { $0.state == .working }
        let waiting = agents.count { $0.state == .waiting }
        let watching = hosts.flatMap(\.triggers).count { $0.trigger.isOn }

        let failed = agents.count { $0.isUnread && $0.state == .failed }
        let finished = agents.count { $0.isUnread && $0.state == .finished }

        var parts: [String] = []
        for (count, what) in [(working, "working"), (waiting, "waiting for you"), (failed, "failed"), (finished, "finished")] where count > 0 {
            parts.append(parts.isEmpty ? "\(count) \(count == 1 ? "agent" : "agents") \(what)" : "\(count) \(what)")
        }
        if failed + finished > 0 { parts[parts.count - 1] += " since you last looked" }
        if parts.isEmpty { parts.append("No agents working") }
        parts.append(watching > 0 ? "watching \(watching) \(watching == 1 ? "trigger" : "triggers")" : "no triggers on")
        return parts.joined(separator: ", ")
    }

    static func off(_ count: Int, besidesOthers: Bool) -> String {
        let more = besidesOthers ? "more " : ""
        return count == 1 ? "1 \(more)trigger is off" : "\(count) \(more)triggers are off"
    }

    static func name(_ service: ServiceStatus.Service) -> String {
        switch service {
        case .claude: "Claude Code"
        case .github: "GitHub"
        case .jira: "Jira"
        }
    }

    /// Nil when there is nothing for the person to do.
    static func problem(_ status: ServiceStatus) -> (title: String, detail: String)? {
        switch status.condition {
        case .checking, .ready: nil
        case .needsSetup(let what): ("\(name(status.service)) needs setting up", what)
        case .problem(let what): ("\(name(status.service)) isn’t working", what)
        }
    }

    /// What a row in Recent opens.
    enum Destination: Equatable { case agent(Agent.ID), page(URL), morning, trigger(Trigger.ID) }

    static func destination(_ activity: Activity, in state: HostState) -> Destination? {
        if let id = activity.agentID, state.agents.contains(where: { $0.id == id }) { return .agent(id) }
        if let url = activity.webPage { return .page(url) }
        if activity.kind == .summary { return .morning }
        if let id = activity.triggerID, state.triggers.contains(where: { $0.id == id }) { return .trigger(id) }
        return nil
    }

    static func symbol(_ kind: Activity.Kind) -> String {
        switch kind {
        case .fired: "bolt"
        case .started: "play.circle"
        case .asked: "hand.raised"
        case .answered: "arrowshape.turn.up.left"
        case .answeredAutomatically: "arrow.trianglehead.2.clockwise"
        case .finished: "checkmark.circle"
        case .failed: "exclamationmark.triangle"
        case .stopped: "stop.circle"
        case .summary: "sun.horizon"
        case .device: "macbook.and.iphone"
        case .problem: "exclamationmark.circle"
        case .cloned: "square.and.arrow.down"
        }
    }

    static func name(_ kind: Activity.Kind) -> String {
        switch kind {
        case .fired: "Trigger fired"
        case .started: "Started"
        case .asked: "Asked"
        case .answered: "Answered"
        case .answeredAutomatically: "Answered automatically"
        case .finished: "Finished"
        case .failed: "Failed"
        case .stopped: "Stopped"
        case .summary: "Morning summary"
        case .device: "Device"
        case .problem: "Problem"
        case .cloned: "Cloned"
        }
    }
}

extension Activity {
    /// Its ticket or pull request, if that is something a browser can open safely.
    var webPage: URL? { url?.scheme?.lowercased() == "https" ? url : nil }
}
