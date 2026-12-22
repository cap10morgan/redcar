#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct GitChangesTests {
    /// Names that break anything that splits on spaces, quotes or newlines.
    static let names = ["plain.txt", "with space.txt", "quo\"te.txt", "apos'trophe.txt", "new\nline.txt", "tab\tand\\slash.txt", "crème 🚋.txt", "-dash.txt", ":(glob)*.txt", "b/a b/a.txt", "trailing "]

    private func file(_ changes: Changes, _ path: String) throws -> Changes.File {
        try #require(changes.files.first { $0.path == path }, "\(path) isn't listed")
    }

    @Test(arguments: [false, true]) func showsEveryKindOfChange(hostile: Bool) async throws {
        let box = try await (hostile ? GitSandbox.hostile() : GitSandbox()).makeShop()
        for name in Self.names { try box.write("1\n2\n3\n4\n5\n6\n", to: "tracked/" + name) }
        try box.write("a\nb\nc\nd\ne\nf\n", to: "old name.txt")
        try box.write("bye", to: "deleted.txt")
        try box.write(Data([0, 1, 2]), to: "image.bin")
        try box.write("#!/bin/sh\n", to: "run.sh")
        try box.write("becomes a link\n", to: "swap")
        try await box.commitAll("More")
        try await box.git("push", "-q", "origin", "main")
        let worktree = try await box.worker.makeWorktree(for: box.project, name: "x").path

        // Some committed on the branch, some staged, some not.
        for name in Self.names { try box.write("1\n2\n3\nfour\n5\n6\n", to: "tracked/" + name, in: worktree) }
        try await box.git("mv", "old name.txt", "new name.txt", in: worktree)
        try box.write("a\nb\nc\nd\ne\nF\n", to: "new name.txt", in: worktree)
        try await box.commitAll("On the branch", in: worktree)
        try await box.git("rm", "-q", "deleted.txt", in: worktree)
        try box.write(Data([0, 9]), to: "image.bin", in: worktree)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: worktree + "/run.sh")
        try FileManager.default.removeItem(atPath: worktree + "/swap")
        try FileManager.default.createSymbolicLink(atPath: worktree + "/swap", withDestinationPath: "list.txt")
        for name in Self.names { try box.write("x\r\ny", to: "untracked/" + name, in: worktree) }
        try box.write(Data([0]), to: "untracked/blob", in: worktree)
        try box.write("", to: "untracked/empty", in: worktree)

        let changes = try await box.worker.changes(at: worktree, scope: .branch)
        #expect(changes.base == "main" && changes.note == nil)
        #expect(changes.files.count == Self.names.count * 2 + 7)
        for name in Self.names {
            #expect(try file(changes, "tracked/" + name) == .init(path: "tracked/" + name, status: .modified, added: 1, removed: 1, diff: "@@ -1,6 +1,6 @@\n 1\n 2\n 3\n-4\n+four\n 5\n 6"))
            #expect(try file(changes, "untracked/" + name) == .init(path: "untracked/" + name, status: .added, added: 2, removed: 0, diff: "@@ -0,0 +1,2 @@\n+x\n+y\n\\ No newline at end of file"))
        }
        let renamed = try file(changes, "new name.txt")
        #expect(renamed.status == .renamed && renamed.added == 1 && renamed.removed == 1 && renamed.diff?.contains("+F") == true)
        #expect(try file(changes, "deleted.txt") == .init(path: "deleted.txt", status: .deleted, added: 0, removed: 1, diff: "@@ -1 +0,0 @@\n-bye\n\\ No newline at end of file"))
        #expect(try file(changes, "image.bin") == .init(path: "image.bin", status: .modified, added: 0, removed: 0, diff: nil))
        #expect(try file(changes, "run.sh").diff == "old mode 100644\nnew mode 100755")
        #expect(try file(changes, "swap").diff?.contains("-becomes a link\n@@ -0,0 +1 @@\n+list.txt") == true)
        #expect(try file(changes, "untracked/blob").diff == nil)
        #expect(try file(changes, "untracked/empty").diff == "")

        let count = await box.worker.changeCount(at: worktree)
        #expect(count == .init(files: changes.files.count, added: changes.files.reduce(0) { $0 + $1.added }, removed: changes.files.reduce(0) { $0 + $1.removed }))

        let uncommitted = try await box.worker.changes(at: worktree, scope: .uncommitted)
        #expect(uncommitted.files.count == Self.names.count + 6)
        #expect(!uncommitted.files.contains { $0.path.hasPrefix("tracked/") })
        // Reading changed nothing.
        #expect(try await box.git("diff", "--cached", "--name-only", "--no-ext-diff", "--no-color", in: worktree) == "deleted.txt")
    }

    @Test func comparesWithWhereTheBranchStarted() async throws {
        let box = try await GitSandbox().makeShop()
        let worktree = try await box.worker.makeWorktree(for: box.project, name: "x").path
        #expect(try await box.worker.changes(at: worktree, scope: .branch) == Changes(base: "main"))
        #expect(await box.worker.changeCount(at: worktree) == .init(files: 0, added: 0, removed: 0))
        // Work that lands on main meanwhile isn't the agent's.
        try box.write("theirs", to: "theirs.txt")
        try await box.commitAll("Theirs")
        try await box.git("push", "-q", "origin", "main")
        try box.write("ours", to: "ours.txt", in: worktree)
        #expect(try await box.worker.changes(at: worktree, scope: .branch).files.map(\.path) == ["ours.txt"])
    }

    @Test func leavesOutDiffsThatAreTooLarge() async throws {
        let box = try await GitSandbox().makeShop()
        try box.write(String(repeating: "a line\n", count: 6_000), to: "long.txt")
        try box.write(String(repeating: "x", count: 3_100_000), to: "one-line.txt")
        try await box.commitAll("Large")
        try box.write(String(repeating: "another\n", count: 6_000), to: "long.txt")
        try box.write("short now", to: "one-line.txt")
        try box.write("one\n", to: "list.txt")
        try box.write(String(repeating: "new\n", count: 5_001), to: "new-long.txt")
        try box.write(String(repeating: "x", count: 500_000), to: "new-wide.txt")
        let changes = try await box.worker.changes(at: box.shop, scope: .uncommitted)
        for name in ["long.txt", "one-line.txt", "new-long.txt", "new-wide.txt"] { #expect(try file(changes, name).diff == nil) }
        #expect(try file(changes, "long.txt").added == 6_000)
        #expect(try file(changes, "new-long.txt").added == 5_001)
        #expect(try file(changes, "list.txt").diff == "@@ -1,3 +1 @@\n one\n-two\n-three")
    }

    @Test func stopsAtAReasonableNumberOfFiles() async throws {
        let box = try await GitSandbox().makeShop()
        for index in 0..<2_050 { try box.write("\(index)\n", to: "many/\(index).txt") }
        let changes = try await box.worker.changes(at: box.shop, scope: .uncommitted)
        #expect(changes.files.count == 2_000)
        #expect(changes.note == "Showing \(2_000.formatted()) of \(2_050.formatted()) changed files")
        #expect(await box.worker.changeCount(at: box.shop)?.files == 2_050)
        // Tracked ones too.
        try await box.commitAll("Many")
        for index in 0..<2_050 { try box.write("changed\n", to: "many/\(index).txt") }
        let tracked = try await box.worker.changes(at: box.shop, scope: .uncommitted)
        #expect(tracked.files.count == 2_000 && tracked.files.allSatisfy { $0.diff != nil })
    }

    @Test func handlesRepositoriesWithNothingToCompare() async throws {
        let box = try GitSandbox()
        try FileManager.default.createDirectory(atPath: box.root + "/plain", withIntermediateDirectories: false)
        #expect(try await box.worker.changes(at: box.root + "/plain", scope: .branch) == Changes(note: "Not a git repository"))
        #expect(try await box.worker.changes(at: box.root + "/gone", scope: .branch).note == "This folder no longer exists")
        #expect(await box.worker.changeCount(at: box.root + "/plain") == nil)
        #expect(await box.worker.changeCount(at: box.root + "/gone") == nil)

        try await box.git("init", "-q", box.shop, in: box.root)
        try box.write("staged\n", to: "staged.txt")
        try await box.git("add", "staged.txt")
        try box.write("new\n", to: "new.txt")
        for scope in Changes.Scope.allCases {
            let changes = try await box.worker.changes(at: box.shop, scope: scope)
            #expect(changes.files.map(\.path) == ["new.txt", "staged.txt"] && changes.files.allSatisfy { $0.status == .added && $0.added == 1 })
        }
    }

    @Test func survivesConflictsForgottenFilesAndNestedRepositories() async throws {
        let box = try await GitSandbox().makeShop()
        try await box.git("switch", "-q", "-c", "other")
        try box.write("one\nTWO\nthree\n", to: "list.txt")
        try await box.commitAll("Other")
        try await box.git("switch", "-q", "main")
        try box.write("one\n2\nthree\n", to: "list.txt")
        try box.write("secret\n", to: "forgotten.txt")
        try await box.commitAll("Main")
        _ = try? await box.git("merge", "-q", "other")
        try await box.git("rm", "-q", "--cached", "forgotten.txt")
        try await box.git("init", "-q", box.shop + "/nested")
        try box.write("x", to: "nested/file")
        #expect(mkfifo(box.shop + "/pipe", 0o600) == 0)

        let changes = try await box.worker.changes(at: box.shop, scope: .uncommitted)
        #expect(Set(changes.files.map(\.path)).count == changes.files.count)
        #expect(try file(changes, "list.txt").diff?.contains("+<<<<<<<") == true)
        let forgotten = try file(changes, "forgotten.txt")
        #expect(forgotten.status == .modified && forgotten.diff == "@@ -1 +0,0 @@\n-secret\n@@ -0,0 +1 @@\n+secret")
        #expect(try file(changes, "nested/").diff == nil)
    }

    @Test func readsAnyFolderInsideTheRepository() async throws {
        let box = try await GitSandbox.hostile().makeShop()
        try box.write("x\n", to: "deep/new.txt")
        try box.write("one\n", to: "list.txt")
        #expect(try await box.worker.changes(at: box.shop + "/deep", scope: .branch).files.map(\.path) == ["deep/new.txt", "list.txt"])
    }

    @Test func unquotesGitsNames() {
        func unquote(_ text: String) -> String { PatchText.unquote(Data(text.utf8)[...]) }
        #expect(unquote(#""b/a\"\\\t\n\303\251""#) == "b/a\"\\\t\né")
        #expect(unquote("b/plain") == "b/plain")
        // Cut off in the middle, as only a broken git would print it.
        for text in [#""\"#, #""""#, #""\3""#, #""\999""#, "\""] { _ = unquote(text) }
        #expect(PatchText.split(Data("diff --git \n@@\ndiff --git x\nnonsense".utf8)).isEmpty)
        #expect(TrackedChange.parse(Data(":1 2 3\0R\0\01\t2\0-\t-\t\0".utf8)).isEmpty)
    }
}
#endif
