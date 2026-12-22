import Foundation

extension Agent {
    /// The repository to add as a project before this agent can start. Until then it has no folder, and its path is the repository's name.
    public var missingRepository: String? {
        guard case .start = request?.kind, !projectPath.isEmpty, !projectPath.hasPrefix("/") else { return nil }
        return projectPath
    }
}

extension Agent.Request {
    /// `summary` for a row or a notification, without the marks of a message's Markdown.
    public var oneLine: String {
        guard case .message(let text) = kind else { return summary }
        return text.withoutMarkdown()
    }
}

extension String {
    /// The start of a Markdown text as plain words on one line. Lists keep a bullet, so that their items stay apart.
    public func withoutMarkdown(limit: Int = 1000) -> String {
        let start = prefix(limit)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnly, failurePolicy: .returnPartiallyParsedIfPossible)
        let lines = start.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            var line = line.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("```") || line.wholeMatch(of: /([-*_]\s*){3,}/) != nil { return nil }
            line = line.replacing(/^(#{1,6}|>)\s+/, with: "").replacing(/^[-*+]\s+/, with: "• ")
            return (try? AttributedString(markdown: line, options: options)).map { String($0.characters) } ?? line
        }
        return lines.joined(separator: " ").split(whereSeparator: \.isWhitespace).joined(separator: " ") + (start.endIndex < endIndex ? "…" : "")
    }
}
