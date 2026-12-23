import Foundation
import RedcarModel
import Testing

@Suite struct PlaceTests {
    @Test func aPathIsAFolderAndOwnerSlashNameARepository() {
        #expect(Place("/Users/sam/code/corner-shop") == .folder("/Users/sam/code/corner-shop"))
        #expect(Place("acme/corner-shop") == .repository("acme/corner-shop"))
        #expect(Place("acme/shop.github.io") == .repository("acme/shop.github.io"))
        #expect(Place("") == nil)
        #expect(Place("/a/b")?.name == "b" && Place("a/b")?.name == "a/b")
    }

    @Test(arguments: ["acme", "acme/", "/", "acme/..", "acme/.", "../shop", "acme/shop/pull", "-u/shop", "acme/--upload-pack=x", "acme/shop name", "acme/shop\n", "https://github.com/acme/shop", "acme/$(date)", "acmé/shop"])
    func nothingElseGoesToGit(text: String) {
        #expect(!Place.isRepository(text))
    }

    @Test func settingsFromBeforeCloningCanBeRead() throws {
        var saved = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(HostSettings(cloneFolder: "/tmp/x"))) as? [String: Any])
        saved["cloneFolder"] = nil
        #expect(try JSONDecoder().decode(HostSettings.self, from: JSONSerialization.data(withJSONObject: saved)) == HostSettings())
    }
}
