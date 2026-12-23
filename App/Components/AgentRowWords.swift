import RedcarModel
import SwiftUI

/// How the lists put an agent's facts into words.
enum AgentRowWords {
    /// Where it works, such as "corner-shop on Mac Studio". Without a project it is just on a Mac, if there are several.
    static func place(_ agent: Agent, hostLabel: String?) -> String? {
        guard let name = agent.place?.name else { return hostLabel.map { "On \($0)" } }
        return hostLabel.map { "\(name) on \($0)" } ?? name
    }

    static let comesBack = "Claude may come back to this by itself"
    static let comesBackSymbol = "clock.arrow.circlepath"

    static func activity(_ agent: Agent, now: Date = .now) -> String {
        if let until = agent.limitedUntil, until > now {
            return "Limited until \(until.formatted(date: .omitted, time: .shortened))"
        }
        return switch agent.request?.kind {
        // The host names the file or the command, and what an agent needs before it can start.
        case .permission, .start, .place, nil: agent.activity
        case .questions, .plan, .message: agent.request?.oneLine ?? agent.activity
        }
    }

    static func pullRequest(_ pull: Agent.PullRequest) -> String {
        ["#\(pull.number) \(pull.state.rawValue)", checks(pull), review(pull)].compactMap(\.self).joined(separator: ", ")
    }

    /// Nil when there is nothing to say, or once it is merged or closed and nobody minds any more.
    static func checks(_ pull: Agent.PullRequest) -> String? {
        switch pull.checks {
        case _ where pull.isOver, .none: nil
        case .running: "checks running"
        case .passed: "checks passed"
        case .failed: "checks failed"
        }
    }

    static func review(_ pull: Agent.PullRequest) -> String? {
        switch pull.review {
        case _ where pull.isOver, .none: nil
        case .waiting: "waiting for review"
        case .approved: "approved"
        case .changesRequested: "changes requested"
        }
    }

    static func pullRequestSymbol(_ pull: Agent.PullRequest) -> String {
        if pull.state == .merged { return "arrow.triangle.merge" }
        if pull.state == .open || pull.state == .draft {
            if pull.checks == .failed || pull.review == .changesRequested { return "exclamationmark.circle" }
            if pull.review == .approved { return "checkmark.circle" }
        }
        return "arrow.triangle.pull"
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
                .accessibilityLabel(TimeWords.ago(date, now: context.date))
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
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
