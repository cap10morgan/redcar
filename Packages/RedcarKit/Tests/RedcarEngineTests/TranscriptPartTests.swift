#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

/// Handing out a conversation in parts.
@MainActor
@Suite struct TranscriptPartTests {
    private let root = FileManager.default.temporaryDirectory.appending(path: "redcar-parts-\(UUID().uuidString)")
    private let agent = UUID()

    private func transcript(isNew: Bool = true) -> Transcript { Transcript(disk: Disk(Storage(root: root)), agent: agent, isNew: isNew, now: .now) }
    private func item(_ id: Int, _ text: String = "") -> TranscriptItem { TranscriptItem(id: "\(id)", date: Date(timeIntervalSince1970: 0), kind: .assistant(text: "\(id) \(text)")) }
    private func places(_ part: TranscriptPart) -> [Int] { part.entries.map(\.place) }

    @Test func partsAddUpToTheWhole() async {
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = transcript()
        for i in 0..<100 { transcript.put(item(i, String(repeating: "x", count: 1000))) }
        var found: [Int: TranscriptItem] = [:], before: Int?, since: TranscriptMark?, parts = 0
        repeat {
            let part = await transcript.part(since: since, before: before, size: 20_000)
            #expect(places(part).last == (before ?? 100) - 1)
            for entry in part.entries { found[entry.place] = entry.item }
            (before, since, parts) = (part.rest, part.mark.beginning, parts + 1)
        } while before != 0
        #expect(await found.sorted { $0.key < $1.key }.map(\.value) == transcript.all())
        #expect(parts == 6)
        // However large it is, one entry goes.
        #expect(await places(transcript.part(since: nil, before: nil, size: 1)) == [99])
        #expect(await transcript.part(since: since, before: 0).entries.isEmpty)
    }

    @Test func onlyWhatChangedComesAgain() async {
        defer { try? FileManager.default.removeItem(at: root) }
        let transcript = transcript()
        for i in 0..<10 { transcript.put(item(i)) }
        let mark = await transcript.part(since: nil, before: nil).mark
        #expect(await transcript.part(since: mark, before: nil) == TranscriptPart(entries: [], mark: mark, rest: 0))
        transcript.put(item(3, "changed"))
        transcript.put(item(10))
        #expect(await places(transcript.part(since: mark, before: nil)) == [3, 10])

        // Out of memory and back, with something said in between.
        transcript.unload()
        #expect(await places(transcript.part(since: mark, before: nil)) == [3, 10])
        transcript.unload()
        transcript.put(item(11))
        #expect(await places(transcript.part(since: mark, before: nil)) == [3, 10, 11])
        #expect(await transcript.all().map(\.id) == (0...11).map(String.init))

        // Another Redcar knows nothing of the old marks.
        let later = self.transcript(isNew: false)
        later.put(item(12))
        let part = await later.part(since: mark, before: 2)
        #expect(places(part) == Array(0...12) && part.mark.run != mark.run)
    }
}
#endif
