#if os(macOS)
import Foundation
import RedcarModel

/// Runs a trigger's script and reads one JSON object per line.
struct ScriptSource: Sendable {
    typealias Runner = @Sendable (_ script: String) async throws -> Shell.Output

    var run: Runner = { script in
        try await Shell.run("/bin/sh", ["-c", supervisor, "redcar", script], in: NSHomeDirectory(), timeout: .seconds(60))
    }

    /// Gives the script a process group of its own and ends whatever is left of it. Otherwise a
    /// command it started would hold its output open, and the check would never finish.
    private static let supervisor = """
    set -m
    /bin/sh -c "$1" & child=$!
    exec 2>/dev/null
    trap 'kill -TERM -- -$child; sleep 1; kill -KILL -- -$child; exit 143' TERM
    wait $child; status=$?
    kill -TERM -- -$child
    exit $status
    """

    func items(_ script: String) async throws -> [FoundItem] {
        let output = try await run(script)
        guard output.succeeded else {
            let reason = output.errorText.split(whereSeparator: \.isNewline).last.map { ": \(PromptTemplate.oneLine(String($0), limit: 200))" } ?? "."
            throw CheckFailure("The script failed with exit code \(output.status)\(reason)")
        }
        return try Self.parse(output.text)
    }

    /// Blank lines and unknown fields are fine. Any line that isn't an item is an error, since
    /// leaving it out would look like that item going away.
    static func parse(_ text: String) throws -> [FoundItem] {
        var items: [FoundItem] = [], seen: Set<String> = []
        for (i, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = line.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else {
                throw CheckFailure("Line \(i + 1) of the script’s output isn’t a JSON object: \(line.prefix(80))")
            }
            func string(_ name: String) -> String? {
                switch object[name] {
                case let text as String: text.isEmpty ? nil : text
                case let number as NSNumber: number.stringValue
                default: nil
                }
            }
            guard let id = string("id") else { throw CheckFailure("Line \(i + 1) of the script’s output has no “id”.") }
            guard seen.insert(id).inserted else { continue }
            guard seen.count <= CheckFailure.mostItems else { throw CheckFailure.tooMany }
            let title = string("title") ?? id
            var fields: [String: String] = [:]
            for name in ["key", "repo", "number", "author", "details"] { fields[name] = string(name)?.shortened() }
            let url = string("url").flatMap { URL(string: $0) }.flatMap { ["http", "https"].contains($0.scheme?.lowercased()) ? $0 : nil }
            items.append(FoundItem(id: id, title: title, url: url, fields: fields, summary: PromptTemplate.oneLine(title, limit: 120)))
        }
        return items
    }
}
#endif
