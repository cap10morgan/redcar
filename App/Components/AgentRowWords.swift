import RedcarModel
import SwiftUI

/// How the lists put an agent's facts into words.
enum AgentRowWords {
    static func why(_ agent: Agent) -> String {
        switch agent.reason {
        case .person(nil): "You started it"
        case .person(let device?): "You started it from \(device)"
        case .trigger(_, _, let event, _): event
        }
    }

    /// Where it works, such as "corner-shop on Mac Studio".
    static func place(_ agent: Agent, hostLabel: String?) -> String {
        hostLabel.map { "\(agent.projectName) on \($0)" } ?? agent.projectName
    }

    static func activity(_ agent: Agent, now: Date = .now) -> String {
        if let until = agent.limitedUntil, until > now {
            return "Limited until \(until.formatted(date: .omitted, time: .shortened))"
        }
        // The host names the file or the command, where a request's own summary only says "a file".
        if case .permission = agent.request?.kind { return agent.activity }
        return if let request = agent.request { request.summary } else { agent.activity }
    }

    static func pullRequest(_ pull: Agent.PullRequest) -> String {
        var words = ["#\(pull.number) \(state(pull.state))"]
        if pull.state == .open || pull.state == .draft {
            switch pull.checks {
            case .none: break
            case .running: words.append("checks running")
            case .passed: words.append("checks passed")
            case .failed: words.append("checks failed")
            }
            switch pull.review {
            case .none: break
            case .waiting: words.append("waiting for review")
            case .approved: words.append("approved")
            case .changesRequested: words.append("changes requested")
            }
        }
        return words.joined(separator: ", ")
    }

    static func pullRequestSymbol(_ pull: Agent.PullRequest) -> String {
        if pull.state == .merged { return "arrow.triangle.merge" }
        if pull.state == .open || pull.state == .draft {
            if pull.checks == .failed || pull.review == .changesRequested { return "exclamationmark.circle" }
            if pull.review == .approved { return "checkmark.circle" }
        }
        return "arrow.triangle.pull"
    }

    private static func state(_ state: Agent.PullRequest.State) -> String {
        switch state {
        case .draft: "draft"
        case .open: "open"
        case .merged: "merged"
        case .closed: "closed"
        }
    }
}

/// How long ago, in a few characters: "now", "6m", "3h", "2d".
struct AgeText: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text(Self.short(from: date, to: context.date))
                .monospacedDigit()
                .fixedSize()
                .accessibilityLabel(Self.spoken(from: date, to: context.date))
        }
    }

    static func short(from date: Date, to now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        return switch minutes {
        case ..<1: "now"
        case ..<60: "\(minutes)m"
        case ..<(24 * 60): "\(minutes / 60)h"
        default: "\(minutes / (24 * 60))d"
        }
    }

    static func spoken(from date: Date, to now: Date) -> String {
        if now.timeIntervalSince(date) < 60 { return "just now" }
        return date.formatted(.relative(presentation: .numeric).locale(.current)).lowercasedFirst
    }
}

extension String {
    fileprivate var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
