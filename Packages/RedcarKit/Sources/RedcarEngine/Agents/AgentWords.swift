#if os(macOS)
import Foundation
import RedcarModel

/// Turns what Claude is doing into words a person can take in at a glance.
enum AgentWords {
    // MARK: What it is doing now

    static func activity(for tool: String, input: JSONValue, folder: String) -> String {
        func field(_ name: String) -> String? { input[name]?.string.map(oneLine).flatMap { $0.isEmpty ? nil : $0 } }
        let file = (input["file_path"] ?? input["notebook_path"])?.string.map { ($0 as NSString).lastPathComponent }
        switch tool {
        case "Bash", "PowerShell":
            if let description = field("description") { return doing(description) }
            return field("command").map { "Running \(short($0, 60))" } ?? "Running a command"
        case "BashOutput", "TaskOutput": return "Checking on a background command"
        case "KillShell", "TaskStop": return "Stopping a background command"
        case "Read": return "Reading \(file ?? "a file")"
        case "Edit", "MultiEdit", "NotebookEdit": return "Editing \(file ?? "a file")"
        case "Write": return "Writing \(file ?? "a file")"
        case "Grep": return field("pattern").map { "Searching for “\(short($0, 40))”" } ?? "Searching the code"
        case "Glob": return field("pattern").map { "Finding files like \(short($0, 40))" } ?? "Finding files"
        case "LS": return "Looking through the folder"
        case "WebFetch": return "Reading \(field("url").flatMap { URL(string: $0)?.host() } ?? "a web page")"
        case "WebSearch": return field("query").map { "Searching the web for “\(short($0, 50))”" } ?? "Searching the web"
        case "Task", "Agent": return field("description").map { "Working with a subagent: \(short($0, 60))" } ?? "Working with a subagent"
        case "TodoWrite", "TaskCreate", "TaskUpdate", "TaskList": return "Planning the work"
        case "EnterPlanMode": return "Starting a plan"
        case "ExitPlanMode": return "Finishing the plan"
        case "AskUserQuestion": return "Asking a question"
        case "SubagentHandback": return "Reporting back"
        case "Skill": return (field("skill") ?? field("command")).map { "Using the \(short($0, 40)) skill" } ?? "Using a skill"
        case "ToolSearch": return "Finding the right tool"
        case "Monitor": return field("description").map { "Watching: \(short($0, 60))" } ?? "Waiting for something to happen"
        default: return "Using \(toolName(tool))"
        }
    }

    /// `mcp__jira__get_issue` is "jira: get issue".
    static func toolName(_ tool: String) -> String {
        let parts = tool.components(separatedBy: "__")
        guard parts.count >= 3, parts[0] == "mcp" else { return tool }
        let server = parts[1].replacingOccurrences(of: "_", with: " ")
        return "\(server): \(parts[2...].joined(separator: " ").replacingOccurrences(of: "_", with: " "))"
    }

    /// Claude describes commands as orders ("Run the tests"); say them as things going on.
    static func doing(_ description: String) -> String {
        let text = short(description, 80)
        let words = text.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let first = words.first, let going = goingOn[first.lowercased()] else { return text }
        return ([going] + words.dropFirst().map(String.init)).joined(separator: " ")
    }

    private static let goingOn: [String: String] = {
        var table = [
            "run": "Running", "rerun": "Running", "re-run": "Running", "get": "Getting", "set": "Setting", "stop": "Stopping",
            "commit": "Committing", "submit": "Submitting", "put": "Putting", "begin": "Beginning", "split": "Splitting",
            "scan": "Scanning", "grep": "Searching", "trim": "Trimming", "strip": "Stripping", "map": "Mapping", "drop": "Dropping",
            "plan": "Planning", "debug": "Debugging", "log": "Logging", "tag": "Tagging", "skip": "Skipping", "see": "Seeing",
            "try": "Trying", "verify": "Verifying", "apply": "Applying", "copy": "Copying", "identify": "Identifying",
            "push": "Pushing", "lint": "Linting", "typecheck": "Checking types in", "diff": "Comparing", "undo": "Undoing",
        ]
        let plain = ["add", "ask", "boot", "build", "check", "clean", "clear", "collect", "confirm", "connect", "convert", "count",
                     "detect", "dump", "echo", "edit", "extract", "fetch", "filter", "find", "format", "inspect", "install",
                     "join", "kill", "launch", "link", "list", "load", "look", "open", "peek", "poll", "print", "publish",
                     "read", "rebuild", "render", "reset", "restart", "restore", "return", "revert", "search", "send", "show", "sleep",
                     "sort", "start", "switch", "test", "touch", "view", "wait", "watch", "work"]
        for verb in plain { table[verb] = verb.capitalized + "ing" }
        let dropsE = ["analyze", "archive", "change", "close", "combine", "compare", "compile", "compute", "configure", "create",
                      "delete", "determine", "download", "enable", "disable", "examine", "execute", "explore", "generate",
                      "initialize", "locate", "make", "measure", "merge", "move", "parse", "prepare", "probe", "rebase", "remove",
                      "rename", "replace", "reproduce", "resolve", "retrieve", "save", "simulate", "stage", "summarize", "trace",
                      "update", "use", "validate", "write"]
        for verb in dropsE { table[verb] = (verb.hasSuffix("e") ? String(verb.dropLast()) : verb).capitalized + "ing" }
        return table
    }()

    // MARK: The one line and the full text of a tool call

    /// What a transcript row shows next to the tool's name.
    static func detail(for tool: String, input: JSONValue, folder: String) -> String {
        func field(_ names: String...) -> String? { names.lazy.compactMap { input[$0]?.string }.first { !$0.isEmpty } }
        let text: String? = switch tool {
        case "Bash", "PowerShell": field("command")
        case "Read", "Edit", "MultiEdit", "Write", "NotebookEdit": field("file_path", "notebook_path").map { relative($0, to: folder) }
        case "Grep", "Glob": [field("pattern"), field("path").map { "in " + relative($0, to: folder) }].compactMap(\.self).joined(separator: " ")
        case "WebFetch": field("url")
        case "WebSearch", "ToolSearch": field("query")
        case "Task", "Agent": field("description", "prompt")
        case "Skill": field("skill", "command")
        case "AskUserQuestion": questions(in: input).map(\.text).joined(separator: "\n")
        default: field("description", "query", "path", "url", "title", "name", "command")
        }
        if let text, !text.isEmpty { return text }
        return input.object?.isEmpty == false ? cut(String(decoding: input.data(), as: UTF8.self), to: 300) : ""
    }

    /// What a person is asked to allow. Everything that decides what will happen is in it, uncut.
    static func permission(for request: ClaudeMessage.ToolRequest) -> Agent.Permission {
        let input = request.input
        var detail: String
        switch request.tool {
        case "Bash", "PowerShell":
            detail = input["command"]?.string ?? input.text
            if input["dangerouslyDisableSandbox"]?.bool == true { detail += "\n\nThis runs outside Claude Code’s sandbox." }
        case "Read":
            detail = input["file_path"]?.string ?? input.text
        case "Edit", "MultiEdit", "Write", "NotebookEdit":
            detail = change(input) ?? input.text
        case "WebFetch":
            detail = input["url"]?.string ?? input.text
        case "WebSearch":
            detail = input["query"]?.string ?? input.text
        default:
            detail = input.text
        }
        let rules = alwaysRule(in: request).map(ruleTexts)
        return Agent.Permission(tool: toolName(request.tool), detail: detail, alwaysRule: rules?.joined(separator: ", "), alwaysRules: rules)
    }

    /// The path of the file a tool wants to write, and the change as a unified diff.
    private static func change(_ input: JSONValue) -> String? {
        guard let path = (input["file_path"] ?? input["notebook_path"])?.string else { return nil }
        // Only for what the change replaces, so one that is too large to read is as good as none.
        let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int) ?? 0
        let file = size < 2_000_000 ? (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" : ""
        if let content = input["content"]?.string { return "\(path)\n\n\(diff(file, content, in: file))" }
        if let source = input["new_source"]?.string {
            let cell = [input["edit_mode"]?.string ?? "replace", "cell", input["cell_id"]?.string].compactMap(\.self).joined(separator: " ")
            return "\(path)\n(\(cell))\n\n\(diff("", source, in: ""))"
        }
        let edits = input["edits"]?.array ?? [input]
        let parts = edits.compactMap { edit -> String? in
            guard let old = edit["old_string"]?.string, let new = edit["new_string"]?.string else { return nil }
            return diff(old, new, in: file)
        }
        guard parts.count == edits.count, !parts.isEmpty else { return nil }
        let isEverywhere = edits.contains { $0["replace_all"]?.bool == true }
        return "\(path)\(isEverywhere ? "\n(everywhere in the file)" : "")\n\n\(parts.joined(separator: "\n"))"
    }

    /// One part of a unified diff, with the lines both have in common at either end as context.
    private static func diff(_ old: String, _ new: String, in file: String) -> String {
        func lines(_ text: String) -> [Substring] {
            let text = text.hasSuffix("\n") ? text.dropLast() : text[...]
            return text.isEmpty ? [] : text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" }
        }
        let before = lines(old), after = lines(new), most = min(before.count, after.count)
        let head = zip(before, after).prefix { $0 == $1 }.count
        let tail = min(zip(before.reversed(), after.reversed()).prefix { $0 == $1 }.count, most - head)
        // The few nearest are enough to see where it is.
        let first = max(0, head - 3), last = min(tail, 3)
        let above = file.range(of: old).map { file[..<$0.lowerBound].count { $0.isNewline } } ?? 0
        let start = above + first + 1
        let context = before[first..<head].map { " " + $0 }, below = before[(before.count - tail)..<(before.count - tail + last)].map { " " + $0 }
        let removed = before[head..<(before.count - tail)].map { "-" + $0 }, added = after[head..<(after.count - tail)].map { "+" + $0 }
        let same = context.count + below.count
        return (["@@ -\(start),\(same + removed.count) +\(start),\(same + added.count) @@"] + context + removed + added + below).joined(separator: "\n")
    }

    /// The one suggestion "Always allow" may send: a plain "allow this rule". Claude Code offers it
    /// next to others that switch the whole session's mode or open more folders; those are never sent.
    static func alwaysRule(in request: ClaudeMessage.ToolRequest) -> JSONValue? {
        request.suggestions.first {
            $0["type"]?.string == "addRules" && $0["behavior"]?.string == "allow" && !ruleTexts($0).isEmpty
        }
    }

    private static func ruleTexts(_ suggestion: JSONValue) -> [String] {
        (suggestion["rules"]?.array ?? []).compactMap { rule in
            guard let tool = rule["toolName"]?.string else { return nil }
            return rule["ruleContent"]?.string.map { "\(tool)(\($0))" } ?? tool
        }
    }

    static func questions(in input: JSONValue) -> [Agent.Question] {
        (input["questions"]?.array ?? []).compactMap { question in
            guard let text = question["question"]?.string, !text.isEmpty else { return nil }
            var seen: Set<String> = []
            return Agent.Question(
                text: text,
                header: question["header"]?.string ?? "",
                options: (question["options"]?.array ?? []).compactMap { option in
                    // Labels identify the options, here and in the answer.
                    guard let label = option["label"]?.string, seen.insert(label).inserted else { return nil }
                    return .init(label: label, detail: option["description"]?.string ?? "")
                },
                allowsSeveral: question["multiSelect"]?.bool ?? false
            )
        }
    }

    /// The request as an agent's one line in a list.
    static func asking(_ request: Agent.Request, in place: Place? = nil) -> String {
        if case .start = request.kind, let place { return "Wants to start in \(place.name)" }
        guard case .permission(let permission) = request.kind else { return short(request.oneLine, 200) }
        let words = switch permission.tool {
        case "Bash", "PowerShell": "Wants to run \(short(permission.detail, 120))"
        case "Edit", "MultiEdit", "NotebookEdit": "Wants to edit \((permission.path as NSString).lastPathComponent)"
        case "Write": "Wants to write \((permission.path as NSString).lastPathComponent)"
        case "Read": "Wants to read \((permission.path as NSString).lastPathComponent)"
        default: request.summary
        }
        return words.showingHiddenCharacters
    }

    static func queued(needsPlace: Bool) -> String { needsPlace ? "Finding its project" : "Waiting for another agent to finish" }

    // MARK: How it ended

    /// Why a turn failed, from the most to the least specific thing Claude Code said.
    static func failure(_ result: ClaudeMessage.Result) -> String {
        if result.conversationIsMissing {
            return "Claude Code no longer has this conversation, so it can’t be continued."
        }
        switch result.terminalReason {
        case "budget_exhausted": return "It reached its spending limit."
        case "max_turns": return "It reached its limit on turns."
        default: break
        }
        if result.apiStatus == 401 || result.text?.trimmed.hasPrefix("Not logged in") == true {
            return "Claude Code isn’t signed in. Run “claude” in Terminal and sign in, then press Resume."
        }
        let said = [result.text] + result.errors.map { $0.hasPrefix("[ede_diagnostic]") ? nil : $0 }
        return said.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            ?? "Claude Code reported an error without saying what went wrong."
    }

    static func exit(_ exit: ClaudeProcess.Exit) -> String {
        let last = exit.errorText.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty && !$0.hasPrefix("[claude-code:") }
        guard let last else { return "Claude Code quit unexpectedly." }
        return "Claude Code quit unexpectedly: \(cut(last, to: 400))"
    }

    static func limited(until date: Date?, now: Date) -> String {
        guard let date else { return "Reached Claude’s usage limit" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return "Limited until \(time)" }
        let day = date.timeIntervalSince(now) < 6 * 24 * 3600
            ? date.formatted(.dateTime.weekday(.wide)) : date.formatted(.dateTime.month(.wide).day())
        return "Limited until \(day) at \(time)"
    }

    /// The first thing said, for a row that has space for one line.
    static func headline(_ markdown: String) -> String {
        let line = markdown.prefix(4000).split(separator: "\n").lazy
            .map { plain(String($0)) }
            .first { !$0.isEmpty && !$0.hasPrefix("```") && !$0.allSatisfy { "-=*_|: ".contains($0) } } ?? ""
        return short(firstSentence(of: line), 140)
    }

    private static func firstSentence(of line: String) -> String {
        var sentence = line
        line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { found, _, _, stop in
            sentence = found?.trimmingCharacters(in: .whitespaces) ?? line
            stop = true
        }
        return sentence
    }

    /// One line of Markdown without its marks, nor that of a list.
    private static func plain(_ line: String) -> String {
        line.replacing(/^\s*([-*+]|\d+[.)])\s+/, with: "").withoutMarkdown(limit: .max)
    }

    // MARK: Names

    static func title(fromPrompt prompt: String) -> String {
        let line = prompt.prefix(4000).split(separator: "\n").lazy.map { plain(String($0)) }.first { !$0.isEmpty } ?? "New agent"
        let sentence = firstSentence(of: line)
        // "Hi." says less than what follows it.
        let title = short(sentence.count < 12 ? line : sentence, 80)
        return title.hasSuffix(".") ? String(title.dropLast()) : title
    }

    static func title(for event: TriggerEvent) -> String {
        let title = oneLine(event.title)
        guard let key = event.fields["key"], !key.isEmpty, !title.localizedCaseInsensitiveContains(key) else {
            return title.isEmpty ? short(event.summary, 80) : short(title, 80)
        }
        return short("\(key) \(title)", 80)
    }

    /// A folder and branch name: the ticket or pull request if there is one, or else the first words of the title.
    static func slug(title: String, event: TriggerEvent?) -> String {
        if let key = event?.fields["key"], !slug(key).isEmpty { return slug(key) }
        if let number = event?.fields["number"], !slug(number).isEmpty { return "pr-\(slug(number))" }
        let words = slug(title).split(separator: "-").prefix(6)
        var name = ""
        for word in words where name.count + word.count < 40 { name += (name.isEmpty ? "" : "-") + word }
        return name.isEmpty ? "agent" : name
    }

    private static func slug(_ text: String) -> String {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX")).lowercased()
        return folded.split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }.joined(separator: "-")
    }

    // MARK: Shortening

    static func oneLine(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// Cuts at a word.
    static func short(_ text: String, _ limit: Int) -> String {
        // What lies far beyond the limit can't matter, and may be megabytes.
        let text = oneLine(String(text.prefix(limit * 10)))
        guard text.count > limit else { return text }
        let head = text.prefix(limit)
        let end = head.lastIndex(of: " ").flatMap { head.distance(from: head.startIndex, to: $0) > limit / 2 ? $0 : nil } ?? head.endIndex
        return head[..<end].trimmingCharacters(in: .whitespaces.union(.punctuationCharacters)) + "…"
    }

    static func cut(_ text: String, to limit: Int) -> String {
        text.count > limit ? text.prefix(limit) + "…" : text
    }

    /// Keeps the start and the end of very long output, where the news usually is.
    static func trimmedOutput(_ text: String, limit: Int = 60_000) -> String {
        guard text.utf8.count > limit else { return text }
        let left = text.count - limit
        guard left > 0 else { return text }
        return "\(text.prefix(limit / 2))\n\n… \(left.formatted()) characters left out …\n\n\(text.suffix(limit / 2))"
    }

    private static func relative(_ path: String, to folder: String) -> String {
        // Claude reports real paths, so a project reached through a link has two.
        for folder in [folder, realPath(folder)] where path.hasPrefix(folder + "/") { return String(path.dropFirst(folder.count + 1)) }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    private static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else { return path }
        defer { free(real) }
        return String(cString: real)
    }
}
#endif
