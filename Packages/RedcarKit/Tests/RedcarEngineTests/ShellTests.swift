#if os(macOS)
import Foundation
import RedcarEngine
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
        #expect(ContinuousClock.now - start < .seconds(5))
    }

    @Test func missingCommandSaysSo() async {
        await #expect(throws: HostError("Couldn't find “no-such-tool” on this Mac.")) { try await Shell.run("no-such-tool") }
    }

    @Test func findsTheUsersTools() async {
        let environment = await UserEnvironment.shared.values
        #expect(UserEnvironment.find("git", in: environment) != nil)
        #expect(environment["CLAUDECODE"] == nil)
    }
}
#endif
