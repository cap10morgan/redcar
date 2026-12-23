#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct TriggerScriptTests {
    @Test func readsLinesLeniently() throws {
        let items = try ScriptSource.parse("""

          {"id": 12, "title": "Twelve", "extra": [1]}\r
        {"id": "a"}
        {"id": "a", "title": "Again"}
        {"id": "b", "url": "javascript:alert(1)"}
        """)
        #expect(items.map(\.id) == ["12", "a", "b"])
        #expect(items.map(\.title) == ["Twelve", "a", "b"])
        #expect(items[2].url == nil)
    }

    @Test(arguments: ["hello", "[1]", #"{"title":"No id"}"#, "{\"id\":\"a\"}\n{\"id\":"])
    func refusesAnythingElse(text: String) {
        #expect(throws: CheckFailure.self) { try ScriptSource.parse(text) }
    }

    @Test func runsForReal() async throws {
        let items = try await ScriptSource().items(#"printf '{"id":"%s"}\n' one two"#)
        #expect(items.map(\.id) == ["one", "two"])
        await #expect(throws: CheckFailure("The script failed with exit code 3: no luck")) {
            try await ScriptSource().items("echo no luck >&2; exit 3")
        }
        // However well the last command copes with having nothing to read.
        await #expect(throws: CheckFailure("The script failed with exit code 4: offline")) {
            try await ScriptSource().items(#"(echo offline >&2; exit 4) | while read -r id; do echo "{\"id\":\"$id\"}"; done"#)
        }
        await #expect(throws: CheckFailure("The script failed with exit code 1: grep fails when it finds nothing. If that is fine, use { grep … || true; }.")) {
            try await ScriptSource().items("echo a | grep b | cat")
        }
        #expect(try await ScriptSource().items("echo a | { grep b || true; } | cat").isEmpty)
        // What works in Terminal, and what to write instead.
        await #expect(throws: CheckFailure("The script failed because something like head or grep -m stopped reading before the command ahead of it was done. Use sed, which reads to the end: sed -n 1p instead of head -1.")) {
            try await ScriptSource().items(#"yes '{"id":"a"}' | head -1 | cat"#)
        }
        #expect(try await ScriptSource().items("i=0; while [ $i -lt 20000 ]; do echo '{\"id\":\"a\"}'; i=$((i+1)); done | sed -n 1p | cat").count == 1)
    }

    /// Something left running would otherwise keep the check open for as long as it lives.
    @Test func doesNotWaitForWhatAScriptLeavesBehind() async throws {
        let start = ContinuousClock.now
        let items = try await ScriptSource().items(#"sleep 20 & echo "{\"id\":\"$!\"}""#)
        let left = try #require(items.first.flatMap { pid_t($0.id) })
        #expect(ContinuousClock.now - start < .seconds(15))
        // A script that runs every minute must not pile them up either.
        for _ in 0..<100 where kill(left, 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
        #expect(kill(left, 0) != 0)
    }

    @Test func aStuckScriptIsStoppedWithEverythingItStarted() async throws {
        let start = ContinuousClock.now
        await #expect(throws: HostError.self) {
            try await Shell.run("/bin/sh", ["-c", "trap '' TERM; sleep 20; sleep 20"], timeout: .milliseconds(300), endsLeftovers: true)
        }
        #expect(ContinuousClock.now - start < .seconds(10))
    }
}
#endif
