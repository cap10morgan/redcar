import Foundation
import RedcarModel

/// Triggers in plain words. Pass the host's triggers so "agents started by …" can name them.
extension Trigger {
    /// "When a Jira issue is assigned to you and In Progress, start an agent in corner-shop."
    func sentence(among triggers: [TriggerStatus] = []) -> String {
        let sentence = "\(when.sentence(among: triggers)), \(then.sentence(after: when))"
        // Quoted words may bring their own.
        return [".”", "!”", "?”", "…”"].contains(String(sentence.suffix(2))) ? sentence : sentence + "."
    }
}

extension Trigger.Condition {
    /// "When an open pull request asks for your review", without a full stop.
    func sentence(among triggers: [TriggerStatus] = []) -> String {
        switch self {
        case .jira(let query): QueryWords.jira(query)
        case .github(let query): QueryWords.github(query)
        case .agent(let condition): condition.sentence(among: triggers)
        case .schedule(let schedule): schedule.sentence
        case .command(_, let seconds): "When a script finds something new, checking every \(Self.interval(seconds))"
        }
    }

    /// "minute", "5 minutes", "30 seconds": what follows "every".
    static func interval(_ seconds: Int) -> String {
        switch seconds {
        case 60: "minute"
        case 3600: "hour"
        default: Duration.seconds(seconds).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .wide))
        }
    }
}

extension Trigger.Condition {
    /// Whether an agent of Redcar's may have made what it finds.
    var canBeAboutPullRequests: Bool {
        switch self {
        case .github, .command: true
        case .jira, .agent, .schedule: false
        }
    }
}

private extension Trigger.Condition {
    /// Where an agent works if the trigger finds its project. The clock isn't about any, so it says nothing.
    var foundProject: String {
        switch self {
        case .jira, .github, .command: " in the project it’s about"
        case .agent: " in the same project"
        case .schedule: ""
        }
    }
}

extension Trigger.AgentCondition {
    func sentence(among triggers: [TriggerStatus]) -> String {
        let who = if let fromTrigger {
            "an agent started by “\(triggers.first { $0.id == fromTrigger }?.trigger.name ?? "a deleted trigger")”"
        } else {
            "an agent"
        }
        let about = about.flatMap { $0.withoutPadding.isEmpty ? nil : $0.withoutPadding }
        return switch (moment, about) {
        case (.asks, nil): "When \(who) asks something"
        case (.asks, let about?): "When \(who) asks \(Self.asked(about))"
        case (.finishes, nil): "When \(who) finishes"
        case (.finishes, let about?): "When \(who) finishes and its answer fits “\(about.oneLine)”"
        case (.fails, nil): "When \(who) fails"
        case (.fails, let about?): "When \(who) fails and the reason fits “\(about.oneLine)”"
        }
    }

    /// The description of a question, made to follow "asks": "whether to post the findings".
    static func asked(_ about: String) -> String {
        let words = about.oneLine
        // Someone may have typed the question itself.
        if words.hasSuffix("?") { return "“\(words)”" }
        let first = words.prefix { $0.isLetter }.lowercased()
        let startsPlainly = ["a", "about", "an", "how", "if", "the", "what", "when", "where", "whether", "which", "who", "why"].contains(first)
        return (startsPlainly ? first + words.dropFirst(first.count) : words).trimmingSuffix(".")
    }
}

extension Trigger.Schedule {
    /// "At 8:30 AM on weekdays"
    var sentence: String { "At \(time) \(days)" }

    var time: String {
        let date = Calendar.current.date(from: DateComponents(year: 2001, month: 1, day: 1, hour: hour, minute: minute)) ?? .now
        return date.formatted(date: .omitted, time: .shortened)
    }

    private var days: String {
        let known = weekdays.intersection(1...7)
        if known.isEmpty { return "on no days" }
        if known.count == 7 { return "every day" }
        if known == Self.workdays { return "on weekdays" }
        if known == [1, 7] { return "on weekends" }
        let names = Calendar.current.standaloneWeekdaySymbols
        return "on " + Self.weekOrder.filter(known.contains).map { names[$0 - 1] }.formatted(.list(type: .and))
    }

    /// Weekday numbers starting from the first day of the user's week.
    static var weekOrder: [Int] {
        let first = Calendar.current.firstWeekday
        return (0..<7).map { (first - 1 + $0) % 7 + 1 }
    }
}

extension Trigger.Action {
    /// "start an agent in corner-shop", lower case and without a full stop.
    func sentence(after condition: Trigger.Condition) -> String {
        switch self {
        case .startAgent(let plan):
            let place = Place(plan.projectPath).map { " in \($0.name)" } ?? condition.foundProject
            if plan.tellsAuthor, condition.canBeAboutPullRequests { return "tell the agent that made it, or start one\(place) if there is none" }
            return plan.asksFirst ? "ask you, then start an agent\(place)" : "start an agent\(place)"
        case .reply(let text): return "answer “\(text.oneLine)”"
        case .notify(let text):
            let words = Self.withoutBraces(text.oneLine)
            return words.isEmpty ? "tell you" : "tell you “\(words)”"
        case .morningSummary: return "write your morning summary"
        }
    }

    /// Shows `{{title}}` as `[title]`.
    static func withoutBraces(_ template: String) -> String {
        template.replacingOccurrences(of: "{{", with: "[").replacingOccurrences(of: "}}", with: "]")
    }
}

extension Trigger {
    /// Groups and order for lists of triggers.
    enum Group: CaseIterable, Identifiable {
        case jira, github, agents, schedule, scripts
        var id: Self { self }

        var title: String {
            switch self {
            case .jira: "Jira"
            case .github: "GitHub"
            case .agents: "Agents"
            case .schedule: "Schedule"
            case .scripts: "Scripts"
            }
        }
    }

    var group: Group {
        switch when {
        case .jira: .jira
        case .github: .github
        case .agent: .agents
        case .schedule: .schedule
        case .command: .scripts
        }
    }
}

extension String {
    var withoutPadding: String { trimmingCharacters(in: .whitespacesAndNewlines) }
    var oneLine: String { split(whereSeparator: \.isWhitespace).joined(separator: " ") }
    fileprivate func trimmingSuffix(_ suffix: String) -> String { hasSuffix(suffix) ? String(dropLast(suffix.count)) : self }
}

// MARK: - Searches

/// Reads the common parts of a Jira or GitHub search aloud. Any part it doesn't know is
/// quoted as it is, so the sentence never claims less than the search does. Only leaving out
/// archived repositories goes unsaid: nobody expects work there.
private enum QueryWords {
    static func github(_ query: String) -> String {
        let terms = split(query, on: { $0.isWhitespace })
        // These join what is around them, which a list of facts can't say.
        if terms.contains(where: { ["OR", "AND", "NOT"].contains($0) }) {
            return "When an issue or pull request matches “\(query.oneLine)”"
        }
        var noun = "issue or pull request"
        var adjectives: [String] = []
        var owner = ""
        var isNoDraft = false
        var facts: [String] = []
        for term in terms {
            let isNot = term.hasPrefix("-") && term.count > 1
            let bare = isNot ? String(term.dropFirst()) : term
            let parts = bare.split(separator: ":", maxSplits: 1).map(String.init)
            guard parts.count == 2 else {
                facts.append(isNot ? "doesn’t mention “\(unquoted(bare))”" : "mentions “\(unquoted(bare))”")
                continue
            }
            let value = unquoted(parts[1])
            switch (parts[0].lowercased(), value.lowercased(), isNot) {
            case ("is", "pr", false), ("type", "pr", false): noun = "pull request"
            case ("is", "issue", false), ("type", "issue", false): noun = "issue"
            case ("is", "open", false), ("state", "open", false): adjectives.append("open")
            case ("is", "closed", false), ("state", "closed", false): adjectives.append("closed")
            case ("is", "merged", false): adjectives.append("merged")
            case ("is", "draft", false), ("draft", "true", false): adjectives.append("draft")
            case ("is", "draft", true), ("draft", "false", false), ("draft", "true", true): isNoDraft = true
            case ("archived", "false", false), ("archived", "true", true): break
            case ("author", let name, false) where owner.isEmpty: owner = name == "@me" ? " of yours" : " by \(value)"
            default: facts.append(githubFact(parts[0].lowercased(), value, isNot) ?? "matches “\(term)”")
            }
        }
        let subject = (adjectives + [noun]).joined(separator: " ") + owner + (isNoDraft ? " that isn’t a draft" : "")
        let article = "aeiou".contains(subject.first ?? "x") ? "an" : "a"
        return "When \(article) \(subject) " + (facts.isEmpty ? "appears" : joined(facts))
    }

    private static func githubFact(_ name: String, _ value: String, _ isNot: Bool) -> String? {
        let who = value.lowercased() == "@me" ? "you" : value
        if isNot {
            return switch name {
            case "label": "isn’t labeled “\(value)”"
            case "author": "wasn’t opened by \(who)"
            case "reviewed-by": "hasn’t been reviewed by \(who)"
            case "repo", "org", "user": "isn’t in \(value)"
            default: nil
            }
        }
        return switch name {
        case "review-requested", "user-review-requested": who == "you" ? "asks for your review" : "asks \(who) for a review"
        case "team-review-requested": "asks \(value) for a review"
        case "reviewed-by": "was reviewed by \(who)"
        case "author": "was opened by \(who)"
        case "assignee": "is assigned to \(who)"
        case "mentions": "mentions \(who)"
        case "involves": "involves \(who)"
        case "commenter": "has a comment from \(who)"
        case "label": "is labeled “\(value)”"
        case "repo", "org", "user": "is in \(value)"
        case "base": "goes into \(value)"
        case "head": "comes from \(value)"
        case "status":
            switch value.lowercased() {
            case "failure", "error": "has failing checks"
            case "success": "has passing checks"
            case "pending": "has checks running"
            default: nil
            }
        case "review":
            switch value.lowercased() {
            case "approved": "is approved"
            case "changes_requested": "has changes requested"
            case "required": "needs a review"
            case "none": "has no reviews"
            default: nil
            }
        default: nil
        }
    }

    static func jira(_ query: String) -> String {
        var text = query.withoutPadding
        if let order = text.range(of: #"\s*\border\s+by\b[^"']*$"#, options: [.regularExpression, .caseInsensitive]) {
            text.removeSubrange(order)
        }
        let words = split(text, on: { $0.isWhitespace })
        guard !words.isEmpty else { return "When a Jira issue appears" }
        if words.contains(where: { $0.lowercased() == "or" }) || words.first?.lowercased() == "not" {
            return "When a Jira issue matches “\(text)”"
        }
        let clauses = words.split { $0.lowercased() == "and" }.map { $0.joined(separator: " ") }
        return "When a Jira issue " + joined(clauses.map { jiraFact($0) ?? "matches “\($0)”" })
    }

    private static func jiraFact(_ clause: String) -> String? {
        let pattern = /(?<field>"[^"]+"|[\w.]+)\s*(?<sign>!=|=|\bnot\s+in\b|\bin\b|\bis\s+not\b|\bis\b|\bchanged\s+to\b)\s*(?<value>.+)/.ignoresCase()
        guard let match = clause.wholeMatch(of: pattern) else { return nil }
        let field = unquoted(String(match.field)).lowercased()
        let sign = match.sign.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let raw = String(match.value).withoutPadding
        let isNot = sign == "!=" || sign == "not in" || sign == "is not"
        var values = [raw]
        if sign.hasSuffix("in"), raw.hasPrefix("("), raw.hasSuffix(")") {
            values = split(String(raw.dropFirst().dropLast()), on: { $0 == "," })
        } else if sign.hasSuffix("in"), field != "sprint" {
            return nil
        }
        // A function we don't know, or anything after the value, is not something to paraphrase.
        guard values.allSatisfy({ isPlainValue($0) }) else { return nil }
        let lowered = values.map { $0.lowercased() }
        let isEmpty = lowered == ["empty"] || lowered == ["null"]
        let isMe = lowered == ["currentuser()"]
        let names = values.map(unquoted).formatted(.list(type: .or))
        if sign == "changed to" { return field == "status" ? "moves to \(names)" : nil }
        if values.contains(where: { $0.hasSuffix(")") }), !isMe, lowered != ["opensprints()"] { return nil }

        switch field {
        case "assignee":
            if isEmpty { return isNot ? "is assigned to someone" : "has no assignee" }
            return isNot ? "isn’t assigned to \(isMe ? "you" : names)" : "is assigned to \(isMe ? "you" : names)"
        case "reporter" where !isEmpty: return isNot ? "wasn’t reported by \(isMe ? "you" : names)" : "was reported by \(isMe ? "you" : names)"
        case "watcher" where isMe && !isNot: return "is watched by you"
        case "status", "statuscategory": return isEmpty || isMe ? nil : "\(isNot ? "isn’t" : "is") \(names)"
        case "resolution":
            if isEmpty || lowered == ["unresolved"] { return isNot ? "is resolved" : "is unresolved" }
            return nil
        case "project": return isEmpty || isMe ? nil : "\(isNot ? "isn’t" : "is") in \(names)"
        case "priority": return isEmpty || isMe ? nil : "\(isNot ? "doesn’t have" : "has") \(names) priority"
        case "issuetype", "type": return isEmpty || isMe ? nil : "\(isNot ? "isn’t" : "is") of type \(names)"
        case "labels", "label":
            if isEmpty { return isNot ? "has a label" : "has no label" }
            return isMe ? nil : "\(isNot ? "isn’t" : "is") labeled \(names)"
        case "sprint" where lowered == ["opensprints()"]: return "\(isNot ? "isn’t" : "is") in the current sprint"
        default: return nil
        }
    }

    private static func isPlainValue(_ value: String) -> Bool {
        value.wholeMatch(of: /"[^"]*"|'[^']*'|[^\s"'()]+(\(\))?/) != nil
    }

    /// "is assigned to you and In Progress" reads better than repeating "is".
    private static func joined(_ facts: [String]) -> String {
        let shared = facts.allSatisfy { $0.hasPrefix("is ") }
        let words = shared ? facts.enumerated().map { $0.offset == 0 ? $0.element : String($0.element.dropFirst(3)) } : facts
        return words.formatted(.list(type: .and))
    }

    /// Splits outside quotes and brackets, dropping empty pieces.
    private static func split(_ text: String, on isSeparator: (Character) -> Bool) -> [String] {
        var pieces: [String] = []
        var piece = ""
        var quote: Character?
        var depth = 0
        for character in text {
            if let open = quote {
                if character == open { quote = nil }
            } else if character == "\"" || character == "'" && piece.last?.isLetter != true {
                quote = character
            } else if character == "(" {
                depth += 1
            } else if character == ")" {
                depth -= 1
            } else if depth <= 0, isSeparator(character) {
                pieces.append(piece)
                piece = ""
                continue
            }
            piece.append(character)
        }
        pieces.append(piece)
        return pieces.map(\.withoutPadding).filter { !$0.isEmpty }
    }

    private static func unquoted(_ text: String) -> String {
        text.withoutPadding.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }
}
