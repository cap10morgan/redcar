import SwiftUI

/// What someone says yes to, ready to draw. This only adds colour: every line stays, whole.
enum ChangeText {
    /// Whatever the text size, a piece is not much higher than a screen.
    private static let mostLines = 40, mostCharacters = 1000
    private static let writers = ["Edit", "MultiEdit", "Write", "NotebookEdit"]

    /// In pieces, because one `Text` is drawn as one picture: that takes a lot of memory for a long text, and
    /// beyond some height nothing is drawn at all. A line that is too long for one goes on in the next.
    static func pieces(of detail: String, tool: String = "") -> [AttributedString] {
        let change = writers.contains(tool) ? detail.range(of: "\n\n@@ ")?.lowerBound : nil
        var pieces: [AttributedString] = [], piece = AttributedString(), lines = 0, characters = 0
        var run = "", color: Color?

        func endRun() {
            var part = AttributedString(run)
            part.foregroundColor = color
            piece += part
            run = ""
        }
        func endPiece() {
            endRun()
            pieces.append(piece)
            (piece, lines, characters) = (AttributedString(), 0, 0)
        }

        for line in detail.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var (rest, newColor) = change.map { line.startIndex > $0 } == true ? inChange(line) : (line, nil)
            repeat {
                let part = rest.prefix(mostCharacters), count = part.count
                rest = rest[part.endIndex...]
                if lines == mostLines || lines > 0 && characters + count > mostCharacters { endPiece() }
                if lines > 0 { run += "\n" }
                if color != newColor { endRun() }
                color = newColor
                run += part
                lines += 1
                characters += count
            } while !rest.isEmpty
        }
        endPiece()
        return pieces
    }

    private static func inChange(_ line: Substring) -> (Substring, Color?) {
        switch line.first {
        case "@": if let part = line.wholeMatch(of: /@@ -\d+,\d+ \+(\d+),\d+ @@/) { return ("Line \(part.1)", .secondary) }
        case "+": return (line, .addedLines)
        case "-": return (line, .removedLines)
        default: break
        }
        return (line, nil)
    }
}

/// Text of any length, for reading before a decision.
struct LongText: View {
    let pieces: [AttributedString]

    var body: some View {
        if let only = pieces.first, pieces.count == 1 {
            Text(only).textSelection(.enabled)
        } else {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(pieces.indices, id: \.self) { index in
                    // An empty text would have no height.
                    Text(pieces[index].characters.isEmpty ? " " : pieces[index])
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                }
            }
        }
    }
}
