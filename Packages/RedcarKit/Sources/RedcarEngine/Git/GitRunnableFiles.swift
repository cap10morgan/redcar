#if os(macOS)
import Foundation
import RedcarModel

/// A file that comes with a folder and that Claude Code acts on without asking anyone: settings with
/// hooks, MCP servers, skills, and the scripts these name.
public struct RunnableFile: Hashable, Sendable {
    /// From the top of the folder.
    public var path: String
    public var text: String
    public init(path: String, text: String) {
        self.path = path
        self.text = text
    }

    /// Whether it says what to run, rather than being words for Claude.
    var saysWhatToRun: Bool { !path.hasSuffix(".md") || text.contains("hooks:") || text.contains("!`") }
}

extension GitWorker {
    public func runnableFiles(in folder: String, changedOnly: Bool) async -> [RunnableFile] {
        do {
            guard let top = try await git(folder).topLevel() else { return changedOnly ? [] : Self.runnableFiles(under: folder) }
            return try await runnableFiles(of: git(top), changedOnly: changedOnly)
        } catch {
            // Better to ask about too much than to miss something.
            return Self.runnableFiles(under: folder)
        }
    }

    /// Only what git tracks: that is what a branch or a clone can bring. What is untracked was made here,
    /// such as the rules that “Always allow” saves.
    private func runnableFiles(of git: Git, changedOnly: Bool) async throws -> [RunnableFile] {
        var paths = try await git.list(["ls-files", "-z", "--", ":(glob)**/.claude", ":(glob)**/.claude/**", ":(glob)**/.mcp.json"])
        guard !paths.isEmpty else { return [] }
        // A link can point at files whose own names say nothing.
        let links = paths.compactMap { path -> String? in
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: git.folder + "/" + path)) != nil else { return nil }
            return Self.inside(git.folder, git.folder + "/" + path)
        }
        let named = paths.filter(Self.isConfiguration).flatMap { Self.filesNamed(in: Self.read(git.folder + "/" + $0), top: git.folder) }
        let more = Set(links + named).sorted().map { ":(literal)" + $0 }
        if !more.isEmpty { paths += try await git.list(["ls-files", "-z", "--"] + more) }
        if changedOnly, let base = await git.base(), let fork = try? await git.text(["merge-base", base.ref, "HEAD"]) {
            paths = try await git.list(["diff", "--name-only", "--no-renames", "-z", fork, "--"] + Set(paths).sorted().map { ":(literal)" + $0 })
        }
        return Set(paths).sorted().compactMap { path in
            Self.read(git.folder + "/" + path).map { RunnableFile(path: path, text: $0) }
        }
    }

    /// For a folder without git.
    private static func runnableFiles(under folder: String) -> [RunnableFile] {
        var paths = [".mcp.json"]
        let settings = FileManager.default.enumerator(atPath: folder + "/.claude")
        while let path = settings?.nextObject() as? String {
            if path == "worktrees" { settings?.skipDescendants() } else { paths.append(".claude/" + path) }
        }
        paths += paths.filter(isConfiguration).flatMap { filesNamed(in: read(folder + "/" + $0), top: folder) }
        return Set(paths).sorted().compactMap { path in read(folder + "/" + path).map { RunnableFile(path: path, text: $0) } }
    }

    private static func isConfiguration(_ path: String) -> Bool {
        [".claude/settings.json", ".claude/settings.local.json", ".mcp.json"].contains(where: path.hasSuffix)
    }

    /// Nil for folders and what isn't there. A link counts for where it points.
    private static func read(_ path: String) -> String? {
        if let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) { return "Link to \(target)" }
        return FileManager.default.contents(atPath: path).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Files of the project that a hook's or server's command line mentions.
    private static func filesNamed(in configuration: String?, top: String) -> [String] {
        func strings(_ value: JSONValue) -> [String] {
            switch value {
            case .string(let text): [text]
            case .array(let values): values.flatMap(strings)
            case .object(let fields): fields.values.flatMap(strings)
            default: []
            }
        }
        guard let configuration, let json = JSONValue(data: Data(configuration.utf8)) else { return [] }
        return strings(json).flatMap { text in
            // `"$CLAUDE_PROJECT_DIR"/tools/hook.sh --quiet` names tools/hook.sh.
            let text = text.replacing(/["']/, with: "").replacing(/\$\{?CLAUDE_PROJECT_DIR\}?/, with: ".")
            let words = text.split { $0.isWhitespace || "`;|&()=<>".contains($0) }.map(String.init)
            // Not folders: "lint src" would have every change in src asked about.
            return ([text] + words).compactMap { inside(top, $0.hasPrefix("/") ? $0 : top + "/" + $0) }
                .filter { (try? FileManager.default.attributesOfItem(atPath: top + "/" + $0)[.type] as? FileAttributeType) == .typeRegular }
        }
    }

    /// The path of an existing file from `top`, or nil if it is somewhere else.
    private static func inside(_ top: String, _ path: String) -> String? {
        let top = top.realPath + "/", real = path.realPath
        return FileManager.default.fileExists(atPath: real) && real.hasPrefix(top) ? String(real.dropFirst(top.count)) : nil
    }
}
#endif
