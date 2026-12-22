#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct GitCompletionTests {
    // MARK: Files

    @Test func listsTrackedAndNewFilesButNotIgnoredOrDeletedOnes() async throws {
        let box = try await GitSandbox.hostile().makeShop()
        for name in GitChangesTests.names { try box.write("x", to: "odd/" + name) }
        try box.write("*.log\nnode_modules\n", to: ".gitignore")
        try box.write("x", to: "gone.txt")
        try await box.commitAll("More")
        try FileManager.default.removeItem(atPath: box.shop + "/gone.txt")
        for path in ["debug.log", "node_modules/a/index.js", "new file.txt", ".github/ci.yml"] { try box.write("x", to: path) }
        let files = try await box.worker.searchFiles(in: box.shop, query: "")
        #expect(Set(files) == Set(GitChangesTests.names.map { "odd/" + $0 } + [".gitignore", "list.txt", "new file.txt", ".github/ci.yml"]))
        #expect(files.first == ".gitignore" && files.last?.hasPrefix("odd/") == true)
        // Inside a folder, paths are relative to it.
        #expect(try await box.worker.searchFiles(in: box.shop + "/odd", query: "space") == ["with space.txt"])
    }

    @Test func walksFoldersOutsideGit() async throws {
        let box = try GitSandbox()
        let folder = box.root + "/plain"
        for path in ["b/deep.txt", "a.txt", ".hidden", "node_modules/x.js"] { try box.write("x", to: path, in: folder) }
        try FileManager.default.createSymbolicLink(atPath: folder + "/b/loop", withDestinationPath: folder)
        #expect(try await box.worker.searchFiles(in: folder, query: "") == ["a.txt", "b/deep.txt"])
        #expect(FileLists.walk(folder, limit: 1) == ["a.txt"])
        #expect(await message { _ = try await box.worker.searchFiles(in: box.root + "/gone", query: "") }?.contains("no longer exists") == true)
    }

    @Test(arguments: [
        ("cart", ["Sources/Cart.swift", "Tests/CartTests.swift", "Sources/ShoppingCart.swift", "Sources/Cart/Item.swift", "docs/chart.md"]),
        ("Cart.swift", ["Sources/Cart.swift", "Sources/ShoppingCart.swift", "Tests/CartTests.swift", "Sources/Cart/Item.swift"]),
        ("cart/it", ["Sources/Cart/Item.swift"]),
        ("shcart", ["Sources/ShoppingCart.swift"]),
        ("item sw", ["Sources/Cart/Item.swift"]),
        ("zzz", []),
    ])
    func ranksTheLikeliestFirst(query: String, expected: [String]) {
        let files = ["docs/chart.md", "Sources/ShoppingCart.swift", "Sources/Cart/Item.swift", "Tests/CartTests.swift", "Sources/Cart.swift", "README.md"]
        let found = FileRanking.best(files.map(RankedFile.init), for: query, limit: 50)
        #expect(Array(found.prefix(expected.count)) == expected)
        if expected.isEmpty { #expect(found.isEmpty) }
    }

    @Test func matchesAccentsHoweverTheyAreStored() {
        #expect(FileRanking.best([RankedFile("cre\u{300}me.txt")], for: "CR\u{C8}ME", limit: 5).count == 1)
    }

    @Test func ranksALargeRepository() {
        let files = (0..<5_000).map { RankedFile("Packages/Module\($0 % 300)/Sources/Feature\($0)/View\($0).swift") }
        #expect(FileRanking.best(files, for: "feature4999view", limit: 50).first?.hasSuffix("View4999.swift") == true)
    }

    // MARK: Commands

    @Test func collectsCommandsAndSkills() async throws {
        let box = try await GitSandbox().makeShop()
        let personal = box.root + "/claude", project = box.shop + "/.claude"
        try box.write("---\nname: Something Else\ndescription: \"Ship it: \\\"safely\\\"\"\n---\nBody", to: "skills/ship/SKILL.md", in: personal)
        try box.write("---\ndescription: >-\n  Folded over\n  two lines\nallowed-tools: Bash\n---\n", to: "skills/folded/SKILL.md", in: project)
        try box.write("---\ndescription: The project's\n---\n", to: "skills/ship/SKILL.md", in: project)
        try box.write("---\nuser-invocable: false\n---\n", to: "skills/internal/SKILL.md", in: project)
        try box.write("# Fix an issue\n\nMore", to: "commands/fix.md", in: project)
        try box.write("---\ndescription:\n---\n\nFirst line here", to: "commands/front/style.md", in: project)
        try box.write("---\ndescription: Ours\n---\n", to: "commands/simplify.md", in: personal)
        try box.write("not a command", to: "commands/readme.txt", in: personal)
        try FileManager.default.createDirectory(atPath: personal + "/skills/empty", withIntermediateDirectories: true)

        let listed = await box.worker.slashCommands(in: box.shop + "/.claude/commands")
        let commands = Dictionary(uniqueKeysWithValues: listed.map { ($0.name, $0.detail) })
        #expect(commands["ship"] == "Ship it: \"safely\"")
        #expect(commands["folded"] == "Folded over two lines")
        #expect(commands["fix"] == "Fix an issue")
        #expect(commands["front:style"] == "First line here")
        #expect(commands["simplify"] == "Ours")
        #expect(commands["compact"] != nil)
        #expect(commands["internal"] == nil && commands["empty"] == nil && commands["readme"] == nil)
        #expect(listed.map(\.name) == listed.map(\.name).sorted { $0.localizedStandardCompare($1) == .orderedAscending })
    }

    @Test func offersBuiltInCommandsAnywhere() async throws {
        let box = try GitSandbox()
        #expect(await box.worker.slashCommands(in: box.root + "/gone") == GitWorker.builtIn)
    }

    @Test(arguments: ["", "---", "---\n", "---\n---", "---\n:\n---\n", "\u{FEFF}---\r\ndescription: x\r\n---\r\n", "---\n  indented\n---\n#\n", "---\ndescription: \"\n---"])
    func survivesOddFrontMatter(text: String) {
        #expect(FrontMatter(text: text).detail.count <= 200)
    }
}
#endif
