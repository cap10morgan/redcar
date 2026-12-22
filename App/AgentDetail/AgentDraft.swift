import Foundation
import RedcarModel

/// A message being written to an agent.
struct AgentDraft: Codable, Equatable, Sendable {
    struct Image: Codable, Equatable, Identifiable, Sendable {
        var id = UUID()
        var data: Data
    }

    /// Something to say about one line of the agent's changes.
    struct Comment: Codable, Hashable, Identifiable, Sendable {
        var id = UUID()
        var path: String
        var line: Int
        /// The line was removed, so `line` counts in the old file.
        var isRemoved: Bool
        var code: String
        var text: String
    }

    var text = ""
    var images: [Image] = []
    var comments: [Comment] = []
    /// The comment being written. It isn't part of the message until it is added.
    var unfinished: Comment?

    var isEmpty: Bool { images.isEmpty && comments.isEmpty && text.allSatisfy(\.isWhitespace) }

    var withoutUnfinished: AgentDraft { AgentDraft(text: text, images: images, comments: comments) }

    /// This, then what was written after it.
    func followed(by later: AgentDraft) -> AgentDraft {
        AgentDraft(
            text: [text, later.text].filter { !$0.isEmpty }.joined(separator: "\n"),
            images: images + later.images, comments: comments + later.comments, unfinished: later.unfinished ?? unfinished
        )
    }

    /// Adds the comment being written, if there is anything in it.
    mutating func finishComment() {
        if var comment = unfinished {
            comment.text = comment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !comment.text.isEmpty { comments.append(comment) }
        }
        unfinished = nil
    }

    /// What the agent receives: the comments with where they belong, then the text.
    var message: String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !comments.isEmpty else { return text }
        let ordered = comments.sorted { ($0.path, $0.line) < ($1.path, $1.line) }
        let written = ordered.map { comment in
            let place = "\(comment.path), \(comment.isRemoved ? "removed line" : "line") \(comment.line)"
            let code = comment.code.trimmingCharacters(in: .whitespaces)
            return (code.isEmpty ? "\(place):" : "\(place):\n> \(code)") + "\n\(comment.text)"
        }
        let intro = comments.count == 1 ? "A comment on your changes:" : "Comments on your changes:"
        return ([intro] + written + (text.isEmpty ? [] : [text])).joined(separator: "\n\n")
    }
}

/// Keeps unsent messages on this device, one file per agent.
struct DraftStorage: Sendable {
    var folder: URL

    static let standard = DraftStorage(folder: LaunchOptions.current.supportFolder.appending(path: "Drafts", directoryHint: .isDirectory))

    func load(host: UUID, agent: Agent.ID) -> AgentDraft {
        guard let data = try? Data(contentsOf: url(host, agent)) else { return AgentDraft() }
        return (try? JSONDecoder().decode(AgentDraft.self, from: data)) ?? AgentDraft()
    }

    /// Losing a draft is a pity, not a problem worth an alert.
    func save(_ draft: AgentDraft, host: UUID, agent: Agent.ID) {
        write(draft.isEmpty && draft.unfinished == nil ? nil : draft, to: url(host, agent))
    }

    func loadUnconfirmed(host: UUID, agent: Agent.ID) -> [Unconfirmed] {
        guard let data = try? Data(contentsOf: url(host, agent, "-unconfirmed")) else { return [] }
        return (try? JSONDecoder().decode([Unconfirmed].self, from: data)) ?? []
    }

    func save(_ unconfirmed: [Unconfirmed], host: UUID, agent: Agent.ID) {
        write(unconfirmed.isEmpty ? nil : unconfirmed, to: url(host, agent, "-unconfirmed"))
    }

    private func write(_ value: (some Encodable)?, to url: URL) {
        guard let value else {
            try? FileManager.default.removeItem(at: url)
            return
        }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private func url(_ host: UUID, _ agent: Agent.ID, _ ending: String = "") -> URL { folder.appending(path: "\(host)-\(agent)\(ending).json") }
}

/// The `@file` or `/command` being typed.
struct Completion: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case file, command }

    var kind: Kind
    var query: String
    /// The whole token, `@` or `/` included, in UTF-16 units as text views count.
    var range: Range<Int>

    /// Finds the token that ends at the cursor. Commands only count at the very start, as in Claude Code.
    init?(text: String, cursor: Int) {
        guard cursor > 0, let end = Self.index(cursor, in: text) else { return nil }
        let token = text[..<end].reversed().prefix { !$0.isWhitespace }.reversed()
        guard let mark = token.first else { return nil }
        let start = cursor - String(token).utf16.count
        switch mark {
        case "@": kind = .file
        case "/" where start == 0: kind = .command
        default: return nil
        }
        query = String(token.dropFirst())
        range = start..<cursor
    }

    /// `text` with the token replaced, and where the cursor goes.
    func accept(_ choice: String, in text: String) -> (text: String, cursor: Int) {
        guard let start = Self.index(range.lowerBound, in: text), let end = Self.index(range.upperBound, in: text) else { return (text, text.utf16.count) }
        let insert = (kind == .file ? "@" : "/") + choice + " "
        return (text.replacingCharacters(in: start..<end, with: insert), range.lowerBound + insert.utf16.count)
    }

    private static func index(_ offset: Int, in text: String) -> String.Index? {
        text.utf16.index(text.startIndex, offsetBy: offset, limitedBy: text.endIndex)?.samePosition(in: text)
    }
}

/// Says Claude Code permission rules in words.
enum PermissionRule {
    static func inWords(_ rules: [String]) -> String { rules.map(inWords).formatted(.list(type: .and)) }

    static func inWords(_ rule: String) -> String {
        guard let match = rule.wholeMatch(of: /(\w+)\((.+)\)/) else {
            return rule.wholeMatch(of: /\w+/) == nil ? "anything that matches \(rule)" : "every use of \(rule)"
        }
        let tool = String(match.1), pattern = String(match.2)
        switch tool {
        case "Bash":
            // `npm install:*` and `npm install *` mean the same.
            for ending in [":*", " *"] where pattern.hasSuffix(ending) {
                let start = String(pattern.dropLast(ending.count))
                return start.contains("*") ? "commands that match “\(pattern)”" : "any command that starts with “\(start)”"
            }
            return pattern.contains("*") ? "commands that match “\(pattern)”" : "exactly “\(pattern)”"
        case "WebFetch" where pattern.hasPrefix("domain:"):
            return "fetching any page on \(pattern.dropFirst("domain:".count))"
        case "Read": return "reading files that match “\(pattern)”"
        case "Edit", "Write": return "changing files that match “\(pattern)”"
        default: return "\(tool) for “\(pattern)”"
        }
    }
}
