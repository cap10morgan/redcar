import Foundation
import RedcarModel
import Testing

@Suite struct HiddenCharactersTests {
    @Test func theOrderOfACommandCannotBeFaked() {
        let command = "rm -rf ./\u{202E}dliub\u{202C} ~/Documents"
        #expect(command.hasHiddenCharacters)
        #expect(command.showingHiddenCharacters == "rm -rf ./⟨U+202E⟩dliub⟨U+202C⟩ ~/Documents")
    }

    @Test(arguments: [
        ("a\u{200B}b", "a⟨U+200B⟩b"), ("a\u{1B}[2Kb", "a⟨U+001B⟩[2Kb"), ("one\rtwo", "one⟨U+000D⟩two"), ("one\r\ntwo", "one⟨U+000D⟩\ntwo"),
        ("a\u{E0041}b", "a⟨U+E0041⟩b"), ("a\u{2028}b", "a⟨U+2028⟩b"), ("a\u{3164}b", "a⟨U+3164⟩b"), ("a\u{FE0F}b", "a⟨U+FE0F⟩b"),
    ])
    func eachKindIsShown(_ text: String, _ shown: String) { #expect(text.showingHiddenCharacters == shown) }

    @Test(arguments: ["npm test\n\tgit commit -m 'Größe, 数量, שלום'", "git commit -m '✅ ❤️ 👩‍💻'", ""])
    func ordinaryTextStaysAsItIs(_ text: String) {
        #expect(!text.hasHiddenCharacters)
        #expect(text.showingHiddenCharacters == text)
    }
}

@Suite struct PermissionTests {
    @Test(arguments: [("Bash", "Wants to run a command"), ("Edit", "Wants to edit a file"), ("WebFetch", "Wants to open a web page"), ("jira: get issue", "Wants to use jira: get issue")])
    func toolsAreSaidInWords(_ tool: String, _ words: String) {
        #expect(Agent.Request(kind: .permission(.init(tool: tool, detail: "x"))).summary == words)
    }

    /// Devices with an older Redcar don't send the list.
    @Test func theListOfRulesMayBeMissing() throws {
        let old = Data(#"{"tool":"Bash","detail":"ls","alwaysRule":"Bash(ls)"}"#.utf8)
        #expect(try JSONDecoder().decode(Agent.Permission.self, from: old).alwaysRules == nil)
    }
}
