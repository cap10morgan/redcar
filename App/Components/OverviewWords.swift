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
        }
    }
}
