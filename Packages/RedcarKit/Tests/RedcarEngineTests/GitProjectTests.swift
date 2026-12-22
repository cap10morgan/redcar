#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct GitProjectTests {
    @Test func findsTheMainCheckoutFromAnywhereInside() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write("x", to: "deep/er/file")
        try await box.git("worktree", "add", "-q", "-b", "side", box.root + "/side")
        try FileManager.default.createSymbolicLink(atPath: box.root + "/link", withDestinationPath: box.shop)
        for path in [box.shop, box.shop + "/", box.shop + "/deep/er", box.root + "/side", box.root + "/link", "  \(box.shop)\n"] {
            #expect(try await box.worker.project(at: path) == Project(path: box.shop, isGitRepository: true))
        }
    }

    @Test func acceptsAPlainFolderAndAnEmptyRepository() async throws {
        let box = try GitSandbox()
        try FileManager.default.createDirectory(atPath: box.root + "/notes", withIntermediateDirectories: false)
        #expect(try await box.worker.project(at: box.root + "/notes") == Project(path: box.root + "/notes", isGitRepository: false))
        try await box.git("init", "-q", box.shop, in: box.root)
        #expect(try await box.worker.project(at: box.shop).isGitRepository)
    }

    @Test func explainsWhatIsWrongWithAPath() async throws {
        let box = try GitSandbox()
        try "x".write(toFile: box.root + "/file", atomically: true, encoding: .utf8)
        try await box.git("init", "-q", "--bare", box.root + "/bare.git", in: box.root)
        let worker = box.worker
        #expect(await message { _ = try await worker.project(at: " ") } == "Choose a folder.")
        #expect(await message { _ = try await worker.project(at: "some/where") }?.contains("full path") == true)
        #expect(await message { _ = try await worker.project(at: "/no/such") } == "There is no folder at “/no/such”.")
        #expect(await message { _ = try await worker.project(at: box.root + "/file") }?.contains("is a file") == true)
        #expect(await message { _ = try await worker.project(at: box.root + "/bare.git") }?.contains("not a checkout") == true)
    }

    @Test func staysInAWorktreeOfABareRepository() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("worktree", "add", "-q", "-b", "side", box.root + "/side", in: box.root + "/origin.git")
        #expect(try await box.worker.project(at: box.root + "/side").path == box.root + "/side")
    }

    @Test func staysInASubmodule() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("init", "-q", box.root + "/outer", in: box.root)
        try await box.git("-c", "protocol.file.allow=always", "submodule", "--quiet", "add", box.root + "/origin.git", "inner", in: box.root + "/outer")
        #expect(try await box.worker.project(at: box.root + "/outer/inner").path == box.root + "/outer/inner")
    }

    @Test func findsTheDefaultBranch() async throws {
        let box = try await GitSandbox().makeShop(branch: "trunk")
        let git = box.worker.git(box.shop)
        #expect(await git.base()?.ref == "refs/remotes/origin/trunk")

        // origin/HEAD is gone, or points at a branch that is.
        try await box.git("branch", "main")
        try await box.git("push", "-q", "origin", "main")
        try await box.git("symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/gone")
        #expect(await git.base()?.ref == "refs/remotes/origin/main")

        // No remote: local branches, then whatever the main checkout is on, even seen from a worktree.
        try await box.git("remote", "remove", "origin")
        #expect(await git.base()?.ref == "refs/heads/main")
        try await box.git("branch", "-m", "main", "master")
        #expect(await git.base()?.name == "master")
        try await box.git("branch", "-D", "master")
        try await box.git("worktree", "add", "-q", "-b", "side", box.root + "/side")
        #expect(await git.at(box.root + "/side").base()?.name == "trunk")
        try await box.git("switch", "-q", "--detach")
        #expect(await git.base()?.ref == (try await box.git("rev-parse", "HEAD")))
    }

    @Test func keepsPasswordsAndNoiseOutOfErrors() {
        #expect("fatal: https://sam:s3cret@example.com/a.git and https://tok@example.com".tidiedOutput == "fatal: https://example.com/a.git and https://example.com")
        #expect("\u{1B}[31mred\u{1B}[0m\nGetting 10%\rGetting 100%\r\ndone\r\n".tidiedOutput == "red\nGetting 100%\ndone")
        #expect(String(repeating: "x", count: 9_000).tidiedOutput.count == 3_001)
    }

    @Test func ignoresInheritedRepositoryVariables() async throws {
        let box = try await GitSandbox().makeShop()
        let worker = GitWorker(environment: box.environment.merging(["GIT_DIR": "/no/such", "GIT_INDEX_FILE": "/no/such/index"]) { _, new in new })
        #expect(try await worker.project(at: box.shop).isGitRepository)
        #expect(try await worker.changes(at: box.shop, scope: .uncommitted).files.isEmpty)
    }

    @Test func stoppingACommandStopsWhatItStarted() async throws {
        let box = try GitSandbox()
        let clock = ContinuousClock.now
        let text = await message {
            _ = try await LoggedCommand.run(["/bin/bash", "-c", "echo $$ > pid; echo started; sleep 61 & sleep 62"], in: box.root, timeout: .milliseconds(500), name: "The script")
        }
        #expect(text == "The script took too long and was stopped.\n\nstarted")
        #expect(ContinuousClock.now - clock < .seconds(20))
        let group = try #require(Int32(box.read("pid", in: box.root)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""))
        #expect(kill(-group, 0) != 0)
    }

    @Test func aBackgroundHelperDoesNotHoldUpACommand() async throws {
        let box = try GitSandbox()
        let clock = ContinuousClock.now
        let result = try await LoggedCommand.run(["/bin/bash", "-c", "sleep 15 & cat; exit 3"], in: box.root, input: Data("in".utf8), timeout: .seconds(20), name: "The script")
        #expect(result.status == 3 && result.output == "in")
        #expect(ContinuousClock.now - clock < .seconds(12))
    }
}
#endif
