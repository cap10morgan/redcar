#if os(macOS)
import Foundation
@testable import RedcarEngine
import Testing

@Suite struct ClaudeProcessTests {
    private func shell(_ script: String, folder: String = NSTemporaryDirectory()) throws -> ClaudeProcess {
        try ClaudeProcess(.init(executable: "/bin/sh", arguments: ["-c", script], environment: ["PATH": "/usr/bin:/bin"], folder: folder))
    }

    private func everything(_ process: ClaudeProcess) async -> (messages: [ClaudeMessage], exits: [ClaudeProcess.Exit]) {
        var messages: [ClaudeMessage] = [], exits: [ClaudeProcess.Exit] = []
        for await event in process.events {
            switch event {
            case .message(let message): messages.append(message)
            case .exited(let exit): exits.append(exit)
            }
        }
        return (messages, exits)
    }

    private func isRunning(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

    @Test func messagesComeInOrderThenOneExit() async throws {
        let script = #"i=0; while [ $i -lt 500 ]; do echo "{\"type\":\"t$i\"}"; i=$((i+1)); done; printf '{"type":"last"}'; echo "went wrong" >&2; exit 3"#
        let (messages, exits) = await everything(try shell(script))
        #expect(messages == (0..<500).map { .ignored("t\($0)") } + [.ignored("last")])
        #expect(exits == [.init(status: 3, errorText: "went wrong")])
    }

    @Test func aLineOfManyMegabytesArrivesWhole() async throws {
        let size = 20_000_000
        let script = #"printf '{"type":"system","subtype":"task_summary","detail":"'; head -c \#(size) /dev/zero | tr '\0' 'a'; printf '"}\n{"type":"after"}\n'"#
        let start = ContinuousClock.now
        let (messages, _) = await everything(try shell(script))
        guard case .progress(let text)? = messages.first else { Issue.record("Not read"); return }
        #expect(text.utf8.count == size)
        #expect(messages.last == .ignored("after"))
        // Rescanning the line for each piece that arrives would take many minutes.
        #expect(ContinuousClock.now - start < .seconds(60))
    }

    @Test func writingToAProcessThatHasGoneIsHarmless() async throws {
        let process = try shell("exec <&-; sleep 0.2; exit 0")
        for _ in 0..<50 { process.send(.string(String(repeating: "x", count: 100_000))) }
        #expect(await everything(process).exits.map(\.status) == [0])
        process.send("late")
        process.closeInput()
        process.terminate()
    }

    @Test func whatIsSentArrivesInOrder() async throws {
        let process = try shell("head -n 200")
        for i in 0..<200 { process.send(["type": .string("m\(i)"), "pad": .string(String(repeating: "é", count: 5000))]) }
        #expect(await everything(process).messages == (0..<200).map { .ignored("m\($0)") })
    }

    @Test func aStubbornProcessAndWhatItStartedAreEnded() async throws {
        // Ignores SIGTERM, and has a child in a group of its own that does the same.
        let process = try shell(#"trap '' TERM; /usr/bin/perl -e 'setpgrp; $SIG{TERM}="IGNORE"; print "{\"type\":\"$$\"}\n"; $|=1; print ""; sleep 100' & while true; do sleep 1; done"#)
        var child: pid_t = 0
        for await event in process.events {
            if case .message(.ignored(let pid)) = event {
                child = try #require(pid_t(pid))
                process.terminate(insistAfter: .milliseconds(200))
            }
        }
        #expect(!isRunning(process.processID))
        for _ in 0..<200 where isRunning(child) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(child > 0 && !isRunning(child))
    }

    @Test func aLeftoverChildHoldingTheOutputDoesNotDelayTheExit() async throws {
        let start = ContinuousClock.now
        let process = try shell(#"sleep 20 & echo "{\"type\":\"$!\"}"; exit 0"#)
        let (messages, exits) = await everything(process)
        #expect(exits.count == 1)
        #expect(ContinuousClock.now - start < .seconds(10))
        if case .ignored(let pid)? = messages.first, let pid = pid_t(pid) { kill(pid, SIGKILL) }
    }

    @Test func droppingItEndsIt() async throws {
        var process: ClaudeProcess? = try shell("sleep 100")
        let pid = try #require(process?.processID)
        process = nil
        for _ in 0..<500 where isRunning(pid) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(!isRunning(pid))
    }

    @Test func aMissingFolderOrProgramSaysSo() {
        #expect(throws: ClaudeProcess.LaunchFailure.self) { try shell("true", folder: "/no/such/folder") }
        #expect(throws: ClaudeProcess.LaunchFailure.self) {
            try ClaudeProcess(.init(executable: "/no/such/program", arguments: [], environment: [:], folder: "/"))
        }
    }
}
#endif
