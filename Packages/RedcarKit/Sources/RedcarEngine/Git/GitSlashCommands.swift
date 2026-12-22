#if os(macOS)
import Foundation
import RedcarModel

extension GitWorker {
    /// Read from files only. Claude Code itself is never started for this.
    public func slashCommands(in folder: String) async -> [SlashCommand] {
        let environment = await UserEnvironment.shared.values.merging(environment) { _, new in new }
        let personal = environment["CLAUDE_CONFIG_DIR"].map { ($0 as NSString).expandingTildeInPath } ?? NSHomeDirectory() + "/.claude"
        let top = ((try? await git(folder).topLevel()) ?? nil) ?? folder
        // When names clash the earlier one wins, as in Claude Code.
        let sources = [SlashCommandFiles.skills(in: personal), SlashCommandFiles.skills(in: top + "/.claude"),
                       SlashCommandFiles.commands(in: personal), SlashCommandFiles.commands(in: top + "/.claude"), Self.builtIn]
        var seen: Set<String> = []
        return sources.joined().filter { seen.insert($0.name).inserted }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Claude Code's own that are useful in a conversation without a terminal.
    static let builtIn: [SlashCommand] = [
        .init(name: "code-review", detail: "Look for bugs in the current changes"),
        .init(name: "compact", detail: "Shorten the conversation so far to free up context"),
        .init(name: "context", detail: "Show what is using up the context"),
        .init(name: "init", detail: "Write a CLAUDE.md for this project"),
        .init(name: "security-review", detail: "Look for security problems in the current changes"),
        .init(name: "simplify", detail: "Tidy up the changed code"),
        .init(name: "usage", detail: "Show how much of your Claude plan is used"),
        .init(name: "verify", detail: "Run the project to check that a change works"),
    ]
}

enum SlashCommandFiles {
    /// `skills/<name>/SKILL.md`. The folder names the command, whatever the file says.
    static func skills(in folder: String) -> [SlashCommand] {
        let root = folder + "/skills"
        return names(in: root).compactMap { name in
            guard let file = FrontMatter(root + "/" + name + "/SKILL.md"), file["user-invocable"]?.lowercased() != "false" else { return nil }
            return SlashCommand(name: name, detail: file.detail)
        }
    }

    /// `commands/<name>.md`, or `commands/<group>/<name>.md` for `/group:name`.
    static func commands(in folder: String) -> [SlashCommand] {
        func collect(_ path: String, prefix: String, depth: Int) -> [SlashCommand] {
            guard depth < 5 else { return [] }
            return names(in: path).flatMap { name -> [SlashCommand] in
                let full = path + "/" + name
                guard name.lowercased().hasSuffix(".md") else { return collect(full, prefix: prefix + name + ":", depth: depth + 1) }
                guard let file = FrontMatter(full), file["user-invocable"]?.lowercased() != "false" else { return [] }
                return [SlashCommand(name: prefix + name.dropLast(3), detail: file.detail)]
            }
        }
        return collect(folder + "/commands", prefix: "", depth: 0)
    }

    private static func names(in folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
    }
}

/// The settings between `---` lines at the top of a command or skill. Understands the part of YAML these files use.
struct FrontMatter {
    private var values: [String: String] = [:]
    private var body: Substring

    /// Nil if there is no such file.
    init?(_ path: String) {
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isFolder), !isFolder.boolValue,
              let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        self.init(text: String(decoding: (try? handle.read(upToCount: 65_536)) ?? Data(), as: UTF8.self))
    }

    init(text: String) {
        let text = text.replacing("\r\n", with: "\n").trimmingPrefix("\u{FEFF}")
        body = text[...]
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)[...]
        guard lines.popFirst()?.trimmingCharacters(in: .whitespaces) == "---",
              let end = lines.firstIndex(where: { $0.trimmingCharacters(in: .whitespaces) == "---" }) else { return }
        body = lines[end].endIndex < text.endIndex ? text[lines[end].endIndex...] : ""
        var key: String?
        for line in lines[..<end] {
            if line.first?.isWhitespace != true, let colon = line.firstIndex(of: ":") {
                let name = line[..<colon].trimmingCharacters(in: .whitespaces)
                values[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                key = name
            } else if let key, line.first?.isWhitespace == true {
                // A longer value goes on in the indented lines below its key.
                values[key, default: ""] += " " + line.trimmingCharacters(in: .whitespaces)
            }
        }
    }

    subscript(key: String) -> String? {
        guard var value = values[key] else { return nil }
        // `>` and `|` only say how the lines below are joined.
        if let mark = value.prefixMatch(of: /[>|][+\-0-9]*(\s+|$)/) { value.removeSubrange(mark.range) }
        for quote in ["\"", "'"] where value.count >= 2 && value.hasPrefix(quote) && value.hasSuffix(quote) {
            return String(value.dropFirst().dropLast()).replacing(quote == "'" ? "''" : "\\\"", with: quote)
        }
        return value
    }

    /// The description, or failing that the first line of the text itself.
    var detail: String {
        let described = self["description"] ?? ""
        return (described.isEmpty ? body.trimmingCharacters(in: CharacterSet(charactersIn: "# \n\t")) : described).firstLine(limit: 200)
    }
}
#endif
