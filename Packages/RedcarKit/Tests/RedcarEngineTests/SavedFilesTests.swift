#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// Opens what earlier versions of Redcar saved. `Fixtures/saved` has a folder of made-up files for each version whose
/// files look different, as that version wrote them (`1.0-2` is build 2 of 1.0). Add to them, but never change or
/// write them anew: people have files like these. If a test fails here, the new field needs a default, or the old
/// name must still be read.
@MainActor
@Suite struct SavedFilesTests {
    nonisolated private static let versions = (try? FileManager.default.contentsOfDirectory(atPath: saved.path))?.sorted() ?? []
    nonisolated private static var saved: URL { Bundle.module.resourceURL?.appending(path: "Fixtures/saved") ?? URL(filePath: "/") }

    @Test func thereAreSome() { #expect(Self.versions.contains("1.0")) }

    /// Reads every file and compares it with what would be written now.
    @Test(arguments: versions) func nothingIsLostOrChanged(version: String) throws {
        let storage = Storage(root: Self.saved.appending(path: version))
        func check<T: Codable>(_ type: T.Type, _ path: String, _ data: Data, sourceLocation: SourceLocation = #_sourceLocation) throws {
            let value = try Storage.decoder.decode(type, from: data)
            let before = try #require(JSONValue(data: data)), after = try #require(JSONValue(data: Storage.encoder.encode(value)))
            #expect(Self.differences(before, after, path) == [], sourceLocation: sourceLocation)
        }
        let files = try #require(FileManager.default.subpaths(atPath: storage.root.path)).filter { !storage.url($0).hasDirectoryPath && $0.contains(/\w\.\w+$|sign-in/) }
        #expect(files.count > 20)
        for path in files {
            let data = try Data(contentsOf: storage.url(path))
            switch path.split(separator: "/").last {
            case "host.json": try check(Engine.HostFile.self, path, data)
            case "settings.json": try check(HostSettings.self, path, data)
            case "projects.json": try check([Project].self, path, data)
            case "triggers.json": try check([TriggerStatus].self, path, data)
            case "recent.json": try check([Activity].self, path, data)
            case "summaries.json": try check([MorningSummary].self, path, data)
            case "trust.json": try check(Trust.self, path, data)
            case "choices.json": try check([PlaceChoice].self, path, data)
            case "remotes.json": try check([String: RemoteMemory.Repository].self, path, data)
            case "jira-sign-in": try check(JiraAccount.self, path, data)
            case "agent.json": try check(SavedAgent.self, path, data)
            case "transcript.jsonl": for line in data.split(separator: UInt8(ascii: "\n")) { try check(TranscriptItem.self, path, Data(line)) }
            default:
                try #require(path.hasPrefix("triggers/"), "\(path) isn’t checked")
                try check(TriggerMemory.self, path, data)
            }
        }
    }

    /// Opens the folder as Redcar does.
    @Test(arguments: versions) func redcarCarriesOnWithIt(version: String) async throws {
        let host = try TestHost(starting: false), old = Storage(root: Self.saved.appending(path: version))
        let store = host.root.appending(path: "store")
        await host.engine.shutdown()
        try FileManager.default.removeItem(at: store)
        try FileManager.default.copyItem(at: old.root, to: store)
        try await withHost(TestHost(starting: false, reusing: host)) { host in
            let state = host.engine.state
            #expect(host.engine.disk.storage.setAside() == [])
            #expect(state.settings == old.load(HostSettings.self, "settings.json"))
            #expect(state.projects == old.load([Project].self, "projects.json"))
            #expect(state.triggers.map(\.trigger) == old.load([TriggerStatus].self, "triggers.json")?.map(\.trigger))
            #expect(state.triggers.map(\.lastFired) == old.load([TriggerStatus].self, "triggers.json")?.map(\.lastFired))
            let recent = try #require(old.load([Activity].self, "recent.json"))
            #expect(Array(state.recent.suffix(recent.count)) == recent)
            #expect(!state.recent.dropLast(recent.count).contains { $0.kind == .problem })
            let summaries = try #require(old.load([MorningSummary].self, "summaries.json"))
            #expect(state.summaries.map(\.id) == summaries.map(\.id))
            #expect(state.summaries.filter { $0.state == .ready } == summaries.filter { $0.state == .ready })
            let file = try #require(old.load(Engine.HostFile.self, "host.json")), trust = try #require(old.load(Trust.self, "trust.json"))
            #expect(state.host.id == file.id && host.engine.heldStarters == file.heldStarters)
            #expect(host.engine.trust.projects == trust.projects && host.engine.trust.files == trust.files && host.engine.trust.clones == trust.clones)
            #expect(host.engine.choices == old.load([PlaceChoice].self, "choices.json") ?? [])

            let folders = try FileManager.default.contentsOfDirectory(atPath: old.url("agents").path)
            #expect(Set(state.agents.map(\.id.uuidString)) == Set(folders))
            #expect(Set(state.agents.map(\.state)).union([.working]) == Set(Agent.State.allCases))
            for agent in state.agents {
                var before = try #require(old.load(SavedAgent.self, SavedAgent.path(agent.id)))
                // Only a running Claude comes back to something, or looks for an answer.
                before.agent.isScheduled = nil
                before.agent.request?.isBeingChecked = false
                if let repository = before.work.start?.repository {
                    // 1.0 waited for a project. Now it asks where to work.
                    guard case .place(let question)? = agent.request?.kind else { Issue.record("\(agent.title) doesn’t ask"); continue }
                    #expect(question.prompt == before.work.start?.prompt && question.suggestions.map(\.place) == [.repository(repository)])
                    #expect(agent.request?.id != before.agent.request?.id && agent.state == .waiting && agent.place == .repository(repository))
                    (before.agent.request, before.agent.activity) = (agent.request, agent.activity)
                    before.work.start?.repository = nil
                    before.work.start?.search = .init(asksFirst: true)
                }
                // Whether a person stopped it was only said in words before build 4.
                if before.agent.state == .stopped, before.agent.activity.hasPrefix("Stopped by") { before.work.isHeld = true }
                if before.agent.state == .working {
                    #expect(agent.state == .stopped && agent.queuedMessages == before.agent.queuedMessages)
                } else {
                    #expect(agent == before.agent)
                }
                let work = try host.session(agent.id).work
                #expect(try Storage.encoder.encode(work) == Storage.encoder.encode(before.work))
                let lines = (try? String(contentsOf: old.url("agents/\(agent.id.uuidString)/transcript.jsonl"), encoding: .utf8))?.split(separator: "\n") ?? []
                let ids = try lines.map { try Storage.decoder.decode(TranscriptItem.self, from: Data($0.utf8)).id }
                #expect(try await Set(host.transcript(agent.id).map(\.id)) == Set(ids))
            }

            // What was seen counts as seen, or everything would start again.
            let memories = try state.triggers.map { try #require(old.load(TriggerMemory.self, "triggers/\($0.id.uuidString).json")) }
            let watcher = TriggerWatcher(storage: Storage(root: store), claude: StubClaude(), jira: StubSource(), github: StubSource())
            watcher.adopt(state.triggers.map(\.trigger), everySeconds: 60)
            #expect(state.triggers.map { Storage(root: store).load(TriggerMemory.self, "triggers/\($0.id.uuidString).json") } == memories)
            #expect(try JiraClient(secrets: SecretFile(url: store.appending(path: "jira-sign-in"))).account() != nil)
        }
    }

    /// Where `old` says something that `new` doesn't. More in `new` is fine.
    private static func differences(_ old: JSONValue, _ new: JSONValue?, _ path: String) -> [String] {
        switch (old, new) {
        case (.object(let old), .object(let new)):
            return old.sorted { $0.key < $1.key }.flatMap { differences($1, new[$0], "\(path) › \($0)") }
        case (.array(let old), .array(let new)) where old.count == new.count:
            // Sets are written in any order.
            if old.allSatisfy({ $0.string != nil || $0.number != nil }), Set(old) == Set(new) { return [] }
            return old.indices.flatMap { differences(old[$0], new[$0], "\(path) › \($0 + 1)") }
        default:
            return old == new ? [] : ["\(path): \(old.text) became \(new?.text ?? "nothing")"]
        }
    }
}
#endif
