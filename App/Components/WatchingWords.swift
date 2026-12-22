import Foundation
import RedcarModel

/// Says what a trigger does as one plain sentence, and how its last check went.
enum WatchingWords {
    /// `triggerName` looks up another trigger, for standing answers that only apply to its agents.
    static func sentence(_ trigger: Trigger, triggerName: (Trigger.ID) -> String? = { _ in nil }) -> String {
        "\(when(trigger.when, triggerName: triggerName)), \(then(trigger.then))."
    }

    static func status(_ status: TriggerStatus, now: Date = .now) -> String {
        var parts: [String] = []
        if let checked = status.lastChecked { parts.append("Checked \(ago(checked, now))") }
        if let next = status.nextCheck { parts.append(isSchedule(status) ? "Next \(soon(next, now))" : "next check \(soon(next, now))") }
        parts.append(status.lastFired.map { "last fired \(ago($0, now))" } ?? "hasn’t fired yet")
        let line = parts.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    private static func isSchedule(_ status: TriggerStatus) -> Bool {
        if case .schedule = status.trigger.when { true } else { false }
    }

    // MARK: When

    private static func when(_ condition: Trigger.Condition, triggerName: (Trigger.ID) -> String?) -> String {
        switch condition {
        case .jira(let query): "When \(jira(query) ?? "a Jira issue starts matching \(query)")"
        case .github(let query): "When \(github(query) ?? "something on GitHub starts matching \(query)")"
        case .agent(let condition): agent(condition, triggerName: triggerName)
        case .schedule(let schedule): "\(days(schedule.weekdays)) at \(time(schedule))"
        case .command: "When a script finds something new"
        }
    }

    private static func agent(_ condition: Trigger.AgentCondition, triggerName: (Trigger.ID) -> String?) -> String {
        let who = condition.fromTrigger.flatMap(triggerName).map { "an agent from “\($0)”" } ?? "an agent"
        let about = condition.about.map { ": \($0.prefix(1).lowercased() + $0.dropFirst())" }
        return switch condition.moment {
        case .asks: "When \(who) asks" + (about ?? " something")
        case .finishes: "When \(who) finishes" + (about ?? "")
        case .fails: "When \(who) fails" + (about ?? "")
        }
    }

    /// Puts the searches people really use into words. Nil means show the search itself,
    /// because leaving out a part that wasn't understood would be wrong.
    static func github(_ query: String) -> String? {
        var isPull = false, repo: String?, moment: String?, mine = false
        for term in query.split(separator: " ").map(String.init) {
            switch term.lowercased() {
            case "is:pr", "type:pr": isPull = true
            case "is:open", "state:open", "archived:false", "draft:false", "-is:draft": break
            case "is:issue", "type:issue": isPull = false
            case "review-requested:@me", "user-review-requested:@me": moment = "asks for your review"
            case "author:@me": mine = true
            case "assignee:@me": moment = "is assigned to you"
            case "mentions:@me": moment = "mentions you"
            case "status:failure": moment = "has failing checks"
            case "status:success": moment = "has passing checks"
            case "review:approved": moment = "is approved"
            case "review:changes_requested": moment = "is asked to change"
            case let term where term.hasPrefix("repo:"): repo = term.split(separator: "/").last.map(String.init)
            default: return nil
            }
        }
        guard let moment else { return nil }
        let thing = isPull ? "pull request" : "issue"
        let subject = mine ? "one of your \(thing)s" : isPull ? "a \(thing)" : "an \(thing)"
        return subject + (repo.map { " in \($0)" } ?? "") + " \(moment)"
    }

    static func jira(_ query: String) -> String? {
        var mine = false, project: String?, status: String?
        let filter = query.replacing(/(?i)\s+order\s+by\s+.*$/, with: "")
        for clause in filter.split(separator: /(?i)\s+and\s+/).map({ $0.trimmingCharacters(in: .whitespaces) }) {
            if clause.wholeMatch(of: /(?i)assignee\s*=\s*currentUser\(\)/) != nil {
                mine = true
            } else if let match = clause.wholeMatch(of: /(?i)status\s*=\s*"?([^"()]+)"?/) {
                status = String(match.1)
            } else if let match = clause.wholeMatch(of: /(?i)project\s*=\s*"?([^"()]+)"?/) {
                project = String(match.1)
            } else {
                return nil
            }
        }
        guard mine || status != nil else { return nil }
        let issue = "a Jira issue" + (project.map { " in \($0)" } ?? "")
        return switch (mine, status) {
        case (true, let status?): "\(issue) assigned to you moves to \(status)"
        case (false, let status?): "\(issue) moves to \(status)"
        default: "\(issue) is assigned to you"
        }
    }

    // MARK: Then

    private static func then(_ action: Trigger.Action) -> String {
        switch action {
        case .startAgent(let plan):
            (plan.asksFirst ? "ask you, then start an agent" : "start an agent")
                + (plan.projectPath.isEmpty ? "" : " in \((plan.projectPath as NSString).lastPathComponent)")
        case .reply(let text): "answer “\(text.trimmingCharacters(in: CharacterSet(charactersIn: ". \n")))”"
        case .notify: "tell you"
        case .morningSummary: "write your morning summary"
        }
    }

    // MARK: Times

    private static func days(_ weekdays: Set<Int>) -> String {
        if weekdays == Trigger.Schedule.workdays { return "On weekdays" }
        if weekdays.count == 7 { return "Every day" }
        let names = Calendar.current.weekdaySymbols
        return "On " + weekdays.sorted().filter { (1...7).contains($0) }.map { names[$0 - 1] }.formatted(.list(type: .and))
    }

    private static func time(_ schedule: Trigger.Schedule) -> String {
        let date = Calendar.current.date(bySettingHour: schedule.hour, minute: schedule.minute, second: 0, of: .now)
        return date?.formatted(date: .omitted, time: .shortened) ?? "\(schedule.hour):\(schedule.minute)"
    }

    static func ago(_ date: Date, _ now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        return seconds < 60 ? "just now" : "\(length(seconds)) ago"
    }

    static func soon(_ date: Date, _ now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return "in under a minute" }
        if seconds < 3600 { return "in \(length(seconds))" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now), Calendar.current.isDate(date, inSameDayAs: tomorrow) { return "tomorrow at \(time)" }
        return "\(date.formatted(.dateTime.weekday(.wide))) at \(time)"
    }

    private static func length(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let (count, unit) = minutes < 60 ? (minutes, "minute") : minutes < 24 * 60 ? (minutes / 60, "hour") : (minutes / (24 * 60), "day")
        return "\(count) \(unit)\(count == 1 ? "" : "s")"
    }
}
