#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite final class StorageTests {
    private let storage = Storage(root: FileManager.default.temporaryDirectory.appending(path: "redcar-storage-\(UUID().uuidString)", directoryHint: .isDirectory))
    private let shop = Project(path: "/tmp/shop", isGitRepository: true), tools = Project(path: "/tmp/tools", isGitRepository: true)
    /// As a later version might save it.
    private let newer: JSONValue = ["path": "/tmp/newer", "isGitRepository": "partly", "setupScript": "make", "speed": .double(1.5)]

    deinit { try? FileManager.default.removeItem(at: storage.root) }

    private func json(_ path: String) throws -> [JSONValue] { try Storage.decoder.decode([JSONValue].self, from: Data(contentsOf: storage.url(path))) }

    /// Puts an entry of a later version between two others.
    private func mix() throws -> Data {
        try storage.save([shop, tools], "projects.json")
        var entries = try json("projects.json")
        entries.insert(newer, at: 1)
        try storage.save(entries, "projects.json")
        return try Data(contentsOf: storage.url("projects.json"))
    }

    @Test func oneBadEntryCostsOnlyItself() throws {
        let original = try mix()
        #expect(storage.loadList(Project.self, "projects.json") == [shop, tools])
        // The file as it was is there too, but not once more with every launch.
        let copy = try #require(storage.setAside().first)
        #expect(try Data(contentsOf: storage.url(copy)) == original)
        try FileManager.default.moveItem(at: storage.url(copy), to: storage.url("projects.json.partly-unreadable-1"))
        #expect(storage.loadList(Project.self, "projects.json") == [shop, tools])
        #expect(storage.setAside() == ["projects.json.partly-unreadable-1"])

        // Removing one of the others doesn't take it away, nor does it bring that one back.
        try storage.saveList([tools], "projects.json")
        try storage.saveList([tools], "projects.json")
        #expect(try json("projects.json").count == 2)
        #expect(try json("projects.json").last == newer)
        #expect(storage.loadList(Project.self, "projects.json") == [tools])
    }

    @Test func whatIsNoListIsSetAsideWhole() throws {
        try storage.save(shop, "projects.json")
        #expect(storage.loadList(Project.self, "projects.json") == nil)
        #expect(storage.setAside().first?.hasPrefix("projects.json.unreadable-") == true)
    }

    @Test func aLongConversationKeepsWhatItCannotRead() async throws {
        let item = TranscriptItem(id: "1", kind: .note("Hello")), disk = Disk(storage), path = "transcript.jsonl"
        disk.append(Array(repeating: item, count: 300), to: path)
        disk.flush()
        let file = storage.url(path), later = #"{"id":"2","date":"2027-01-01T00:00:00Z","kind":{"video":{}}}"#
        var text = try String(contentsOf: file, encoding: .utf8)
        text += later + "\n"
        try text.write(to: file, atomically: true, encoding: .utf8)
        #expect(await disk.loadTranscript(path).map(\.id) == ["1"])
        #expect(try String(contentsOf: file, encoding: .utf8) == text)
        // Without it, the old versions go, and so does half a line.
        try text.replacing(later, with: #"{"id":"3","da"#).write(to: file, atomically: true, encoding: .utf8)
        #expect(await disk.loadTranscript(path).map(\.id) == ["1"])
        #expect(try String(contentsOf: file, encoding: .utf8).split(separator: "\n").count == 1)
    }
}
#endif
