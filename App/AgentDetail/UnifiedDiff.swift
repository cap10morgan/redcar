import Foundation
import RedcarModel

/// One line of a unified diff, numbered.
struct DiffLine: Hashable, Identifiable, Sendable {
    enum Kind: Hashable, Sendable {
        case context, added, removed
        /// The `@@` line between separate parts of a file. `text` is what git says surrounds it.
        case gap
        /// Something git adds, such as "No newline at end of file".
        case note
    }

    /// Names the file too: a lazy stack leaves gaps when lines of different files share an id.
    struct ID: Hashable, Sendable {
        var path: String
        var index: Int
    }

    var id: ID
    var kind: Kind
    var text: String
    var oldNumber: Int?
    var newNumber: Int?

    /// The number people mean when they say "line 17": the new file's, or the old one's if it was removed.
    var number: Int? { newNumber ?? oldNumber }

    var takesComments: Bool { number != nil }
}

extension DiffLine {
    /// Minified files have lines too long to lay out.
    static let longestShown = 1_000

    /// Reads one file's unified diff. Anything unexpected is skipped.
    static func parse(_ diff: String, path: String = "") -> [DiffLine] {
        var lines: [DiffLine] = []
        var old = 0, new = 0
        // How many lines the current part still has, so a removed line reading "-- x" isn't taken for a file header.
        var oldLeft = 0, newLeft = 0

        func add(_ kind: Kind, _ text: Substring, old: Int? = nil, new: Int? = nil) {
            let shown = text.utf8.count > longestShown ? text.prefix(longestShown) + "…" : text
            lines.append(DiffLine(id: ID(path: path, index: lines.count), kind: kind, text: String(shown), oldNumber: old, newNumber: new))
        }

        // Swift treats "\r\n" as one character, so split on bytes that end a line.
        for raw in diff.split(omittingEmptySubsequences: false, whereSeparator: \.isDiffNewline) {
            if oldLeft > 0 || newLeft > 0 {
                switch raw.first {
                case "+":
                    add(.added, raw.dropFirst(), new: new)
                    new &+= 1; newLeft -= 1
                case "-":
                    add(.removed, raw.dropFirst(), old: old)
                    old &+= 1; oldLeft -= 1
                case "\\":
                    add(.note, raw.dropFirst(2))
                default:
                    // Some tools drop the space on empty context lines.
                    add(.context, raw.dropFirst(), old: old, new: new)
                    old &+= 1; new &+= 1; oldLeft -= 1; newLeft -= 1
                }
            } else if let part = Part(raw) {
                if !lines.isEmpty || part.oldStart > 1 || !part.context.isEmpty { add(.gap, part.context) }
                old = part.oldStart; new = part.newStart
                oldLeft = part.oldCount; newLeft = part.newCount
            } else if raw.first == "\\" {
                add(.note, raw.dropFirst(2))
            }
        }
        return lines
    }

    /// `@@ -12,9 +12,12 @@ struct CartTotal {`
    private struct Part {
        var oldStart, oldCount, newStart, newCount: Int
        var context: Substring

        init?(_ line: Substring) {
            guard let match = line.prefixMatch(of: /@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@ ?/),
                  let oldStart = Int(match.1), let newStart = Int(match.3) else { return nil }
            self.oldStart = oldStart
            self.newStart = newStart
            oldCount = match.2.map { Int($0) ?? 0 } ?? 1
            newCount = match.4.map { Int($0) ?? 0 } ?? 1
            context = line[match.range.upperBound...]
        }
    }
}

private extension Character {
    var isDiffNewline: Bool { self == "\n" || self == "\r\n" }
}

/// A changed file with its diff read.
struct FileDiff: Hashable, Identifiable, Sendable {
    var file: Changes.File
    /// Nil when there is no text to show: binary, or too large.
    var lines: [DiffLine]?

    init(_ file: Changes.File) {
        self.file = file
        lines = file.diff.map { DiffLine.parse($0, path: file.path) }
    }

    var id: String { file.path }
    var name: String { (file.path as NSString).lastPathComponent }
    var folder: String { (file.path as NSString).deletingLastPathComponent }

    /// The line a comment is about. The agent may have moved it since, or removed it.
    func line(of comment: AgentDraft.Comment) -> DiffLine? {
        func distance(_ line: DiffLine) -> Int { abs((line.number ?? 0) - comment.line) }
        return lines?.filter { $0.takesComments && $0.text == comment.code && ($0.kind == .removed) == comment.isRemoved }
            .min { distance($0) < distance($1) }
    }
}
