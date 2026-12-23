#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// A temporary folder of real repositories, cut off from the user's git configuration and Claude folder.
final class GitSandbox: Sendable {
    let root: String
    let environment: [String: String]
    var worker: GitWorker { GitWorker(environment: environment) }
    /// The checkout most tests use.
    var shop: String { root + "/corner-shop" }
    var project: Project { Project(path: shop, isGitRepository: true) }

    static let plain = """
        [user]
            name = Sam
            email = sam@example.com
        [init]
            defaultBranch = main
        [core]
            fsync = none
        """

    init(config: String = plain, extra: [String: String] = [:]) throws {
        let folder = NSTemporaryDirectory() + "redcar-git-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: folder + "/bin", withIntermediateDirectories: true)
        root = folder.realPath
        try config.write(toFile: root + "/gitconfig", atomically: true, encoding: .utf8)
        environment = [
            "GIT_CONFIG_GLOBAL": root + "/gitconfig", "GIT_CONFIG_NOSYSTEM": "1", "CLAUDE_CONFIG_DIR": root + "/claude",
            // The stub comes first, and nothing else here can reach GitHub.
            "PATH": root + "/bin:/usr/bin:/bin:/usr/sbin:/sbin",
        ].merging(extra) { _, new in new }
    }

    deinit { try? FileManager.default.removeItem(atPath: root) }

    static func hostile() throws -> GitSandbox { try GitSandbox(config: String(decoding: fixture("hostile.gitconfig"), as: UTF8.self)) }

    static func fixture(_ name: String) throws -> Data {
        try Data(contentsOf: Bundle.module.resourceURL!.appending(path: "Fixtures/git/" + name))
    }

    /// Runs git as a person would in Terminal, failing the test if git fails.
    @discardableResult
    func git(_ arguments: String..., in folder: String? = nil) async throws -> String {
        let output = try await Shell.run("git", ["--no-pager"] + arguments, in: folder ?? shop, environment: environment.merging(["GIT_EDITOR": "true"]) { _, new in new })
        guard output.succeeded else { throw HostError("git \(arguments.joined(separator: " ")): \(output.errorText)") }
        return output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `corner-shop` with one commit, and unless `remote` is false a bare `origin.git` it was pushed to.
    @discardableResult
    func makeShop(branch: String = "main", remote: Bool = true) async throws -> Self {
        try await git("init", "-q", "-b", branch, shop, in: root)
        try write("one\ntwo\nthree\n", to: "list.txt")
        try await commitAll("First")
        if remote {
            try await git("init", "-q", "--bare", "-b", branch, root + "/origin.git", in: root)
            try await git("remote", "add", "origin", root + "/origin.git")
            try await git("push", "-q", "-u", "origin", branch)
            try await git("remote", "set-head", "origin", branch)
        }
        return self
    }

    func commitAll(_ message: String, in folder: String? = nil) async throws {
        try await git("add", "-A", in: folder)
        try await git("commit", "-q", "-m", message, in: folder)
    }

    func write(_ text: String, to path: String, in folder: String? = nil) throws {
        try write(Data(text.utf8), to: path, in: folder)
    }

    func write(_ data: Data, to path: String, in folder: String? = nil) throws {
        let full = (folder ?? shop) + "/" + path
        try FileManager.default.createDirectory(atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try data.write(to: URL(filePath: full))
    }

    func read(_ path: String, in folder: String? = nil) -> String? {
        try? String(contentsOfFile: (folder ?? shop) + "/" + path, encoding: .utf8)
    }

    func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    /// Puts a shell script on the PATH, in place of `gh` for example.
    func stub(_ name: String, _ script: String) throws {
        try "#!/bin/bash\n\(script)\n".write(toFile: root + "/bin/" + name, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root + "/bin/" + name)
    }

    /// Everything that must stay as it was while Redcar works beside the user's checkout.
    func checkoutState() async throws -> [String] {
        [
            try await git("status", "--porcelain=v2", "--branch", "--untracked-files=all"),
            try await git("stash", "list"),
            try await git("rev-parse", "HEAD"),
            try await git("diff", "--no-ext-diff"),
            try await git("diff", "--no-ext-diff", "--cached"),
        ]
    }
}

/// Shipping by someone who has just looked at how things are.
extension GitWorker {
    private func shown(_ path: String) async throws -> ShipPlan { try await facts(of: checkout(path)) }
    func commit(at path: String, message: String) async throws { try await commit(at: path, message: message, asShown: shown(path)) }
    func push(at path: String) async throws { try await push(at: path, asShown: shown(path)) }
    func openPullRequest(at path: String, title: String, body: String, draft: Bool) async throws -> Agent.PullRequest {
        try await openPullRequest(at: path, title: title, body: body, draft: draft, asShown: shown(path))
    }
}

/// The message a person would see, or nil if nothing was thrown.
func message(_ work: () async throws -> Void) async -> String? {
    do {
        try await work()
        return nil
    } catch {
        return (error as? CheckFailure)?.message ?? error.localizedDescription
    }
}
#endif
