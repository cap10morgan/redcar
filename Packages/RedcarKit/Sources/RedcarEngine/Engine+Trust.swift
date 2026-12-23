#if os(macOS)
import CryptoKit
import Foundation
import RedcarModel

/// What people have said yes to, in `trust.json`.
struct Trust: Codable {
    /// What these bring on their default branch may run. New or changed files on other branches are asked about.
    var projects: Set<String> = []
    /// Files that may run, each by project, path and contents.
    var files: Set<String> = []
    /// What Redcar cloned by itself. That such a folder is inside a trusted one says nothing about what is in it.
    var clones: Set<String>?
}

/// A question about a folder's own settings, asked before Claude Code starts there.
struct FolderRequest: Codable {
    /// The request that shows it.
    var id: String
    /// What a yes adds to `Trust.files`.
    var files: [String]
}

extension Engine {
    /// Claude Code asks whether to trust a folder only in a terminal. Started by Redcar it runs a folder's
    /// hooks and MCP servers at once, and a pull request can bring its own.
    func folderQuestion(for agent: Agent, environment: [String: String]) async -> (request: Agent.Request, folder: FolderRequest)? {
        let project = agent.projectPath
        var isKnown = trust.projects.contains(project)
        if !isKnown { isKnown = await Self.claudeTrusts(project, environment, except: trust.clones ?? []) }
        let files = await git.runnableFiles(in: agent.workingPath, changedOnly: isKnown).filter { !trust.files.contains(Self.mark($0, in: project)) }
        guard !files.isEmpty else { return nil }
        let shown = files.filter(\.saysWhatToRun), others = files.filter { !$0.saysWhatToRun }
        var parts = [isKnown
            ? "This branch changes what Claude Code runs in this project. Such commands run without asking you."
            : "This project comes with its own Claude Code settings. The commands in them run without asking you."]
        parts += shown.map { "\($0.path)\n\($0.text.count > 20_000 ? $0.text.prefix(20_000) + "\n(\($0.text.count - 20_000) more characters are not shown.)" : $0.text)" }
        if !others.isEmpty { parts.append("Instructions for Claude:\n" + others.map(\.path).joined(separator: "\n")) }
        let request = Agent.Request(kind: .permission(.init(tool: isKnown ? "this branch’s own Claude Code settings" : "this project’s own Claude Code settings", detail: parts.joined(separator: "\n\n"))))
        return (request, FolderRequest(id: request.id, files: files.map { Self.mark($0, in: project) }))
    }

    func allow(_ folder: FolderRequest, in project: String) {
        trust.projects.insert(project)
        trust.files.formUnion(folder.files)
        disk.save(trust, "trust.json")
    }

    private static func mark(_ file: RunnableFile, in project: String) -> String {
        SHA256.hash(data: Data([project, file.path, file.text].joined(separator: "\0").utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Whether the person has already told Claude Code itself, in Terminal, that they trust this folder or one it is in.
    /// That doesn't count for anything in `clones`: it may have been said about a folder that was there before.
    @concurrent private static func claudeTrusts(_ project: String, _ environment: [String: String], except clones: Set<String>) async -> Bool {
        guard let folder = environment["CLAUDE_CONFIG_DIR"] ?? environment["HOME"],
              let data = FileManager.default.contents(atPath: folder + "/.claude.json"), let projects = JSONValue(data: data)?["projects"] else { return false }
        var path = project.realPath
        let clones = Set(clones.map(\.realPath))
        while !clones.contains(path) {
            if projects[path]?["hasTrustDialogAccepted"]?.bool == true { return true }
            if path == "/" || path.isEmpty { return false }
            path = (path as NSString).deletingLastPathComponent
        }
        return false
    }
}
#endif
