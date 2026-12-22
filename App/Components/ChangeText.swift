import RedcarModel
import SwiftUI

/// The details of a permission request, with the change to a file easier to read. This is what someone
/// says yes to, so it only adds colour: every line stays, whole.
enum ChangeText {
    static func colored(_ detail: String, tool: String) -> AttributedString {
        guard ["Edit", "MultiEdit", "Write", "NotebookEdit"].contains(tool), let start = detail.range(of: "\n\n@@ ") else { return AttributedString(detail) }
        var text = AttributedString(detail[..<start.lowerBound] + "\n")
        for line in detail[detail.index(start.lowerBound, offsetBy: 2)...].split(omittingEmptySubsequences: false, whereSeparator: \.isNewline) {
            var row: AttributedString
            if let part = line.wholeMatch(of: /@@ -\d+,\d+ \+(\d+),\d+ @@/) {
                row = AttributedString("Line \(part.1)")
                row.foregroundColor = .secondary
            } else {
                row = AttributedString(line)
                if line.first == "+" { row.foregroundColor = .addedLines }
                if line.first == "-" { row.foregroundColor = .removedLines }
            }
            text += "\n" + row
        }
        return text
    }
}
