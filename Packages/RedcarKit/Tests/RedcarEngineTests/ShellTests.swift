#if os(macOS)
import Foundation
@testable import RedcarEngine
import RedcarModel
import Testing

@Suite struct ShellTests {
    @Test func collectsOutputAndStatus() async throws {
        let output = try await Shell.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 3"])
        #expect(output.text == "out\n")
        #expect(output.errorText == "err")
        #expect(output.status == 3)
    }

    @Test func passesInputAndLargeOutput() async throws {
        let input = Data(repeating: 97, count: 3_000_000)
        let output = try await Shell.run("/bin/cat", input: input)
        #expect(output.stdout == input)
    }

    @Test func survivesAChildThatIgnoresItsInput() async throws {
        let output = try await Shell.run("/usr/bin/true", input: Data(repeating: 97, count: 3_000_000))
        #expect(output.succeeded)
    }

    @Test func stopsSlowCommands() async throws {
        let start = ContinuousClock.now
        await #expect(throws: HostError.self) {
            try await Shell.run("/bin/sleep", ["30"], timeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - start < .seconds(20))
    }

    @Test func doesNotWaitForWhatACommandLeavesRunning() async throws {
        let start = ContinuousClock.now
        let output = try await Shell.run("/bin/sh", ["-c", "sleep 20 & echo $!; exit 4"], timeout: .seconds(15))
        #expect(output.status == 4)
        #expect(ContinuousClock.now - start < .seconds(10))
        // It was the command's own choice to leave that running, so it is only stopped here.
        if let pid = pid_t(output.text.trimmingCharacters(in: .whitespacesAndNewlines)) { kill(pid, SIGKILL) }
    }

    @Test func aBackgroundChildThatKeepsPrintingHoldsNobodyUp() async throws {
        let start = ContinuousClock.now
        let output = try await Shell.run("/bin/sh", ["-c", "(for i in $(seq 150); do echo x; sleep 0.2; done) & echo hi"], timeout: .seconds(25))
        #expect(output.text.contains("hi"))
        #expect(ContinuousClock.now - start < .seconds(15))
    }

    /// The command itself goes at once when told to; what it started doesn't.
    @Test func whatIgnoresBeingStoppedIsKilledEvenAfterTheCommandHasGone() async throws {
        let note = FileManager.default.temporaryDirectory.appending(path: "redcar-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: note) }
        await #expect(throws: HostError.self) {
            try await Shell.run("/bin/sh", ["-c", "(trap '' TERM; sleep 30; sleep 30) & echo $! > '\(note.path)'; exec sleep 30"], timeout: .seconds(1))
        }
        let pid = try #require(pid_t(String(contentsOf: note, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(kill(pid, 0) != 0)
        kill(pid, SIGKILL)
    }

    @Test func stoppingACommandStopsWhatItStarted() async throws {
        let note = FileManager.default.temporaryDirectory.appending(path: "redcar-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: note) }
        await #expect(throws: HostError.self) {
            try await Shell.run("/bin/sh", ["-c", "sleep 30 & echo $! > '\(note.path)'; wait"], timeout: .seconds(1))
        }
        let pid = try #require(pid_t(String(contentsOf: note, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)))
        for _ in 0..<100 where kill(pid, 0) == 0 { try await Task.sleep(for: .milliseconds(50)) }
        #expect(kill(pid, 0) != 0)
    }

    @Test func missingCommandSaysSo() async {
        await #expect(throws: HostError("Couldn’t find “no-such-tool” on this Mac.")) { try await Shell.run("no-such-tool") }
    }

    /// The Mac may be busy when Redcar opens at login.
    @Test func aSlowShellIsHeardLater() async throws {
        let shell = FileManager.default.temporaryDirectory.appending(path: "redcar-slow-shell-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: shell) }
        try Data("#!/bin/sh\nsleep 1\nexport FROM_RC=yes\nexec /bin/sh -c \"$4\"\n".utf8).write(to: shell)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: shell.path)

        let environment = UserEnvironment(shell: shell.path, patience: .milliseconds(200))
        #expect(await environment.values["FROM_RC"] == nil)
        #expect(await environment.values["PATH"]?.contains("/usr/bin") == true)
        for _ in 0..<100 { if await environment.values["FROM_RC"] != nil { break }; try await Task.sleep(for: .milliseconds(50)) }
        #expect(await environment.values["FROM_RC"] == "yes")

        // One that never answers is asked again, and said to be a problem once.
        let words = AsyncStream.makeStream(of: String.self)
        let hopeless = UserEnvironment(shell: shell.path, patience: .milliseconds(10), limit: .milliseconds(100), pause: .zero)
        await hopeless.onProblem { words.continuation.yield($0) }
        #expect(await hopeless.values["FROM_RC"] == nil)
        #expect(await words.stream.first { _ in true }?.hasPrefix("Your shell didn’t answer") == true)
        #expect(await hopeless.values["FROM_RC"] == nil)
    }

    @Test func findsTheUsersTools() async {
        let environment = await UserEnvironment.shared.values
        #expect(UserEnvironment.find("git", in: environment) != nil)
        #expect(environment["CLAUDECODE"] == nil)
    }
}
#endif
