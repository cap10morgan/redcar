#if os(macOS)
import Foundation

/// Which pull request an address is about, however it is written.
struct PullRequestAddress: Codable, Hashable, Sendable {
    /// As `GitHubAddress.repository` has it, in lower case.
    var repository: String
    var number: Int

    init?(_ url: URL) {
        let parts = url.pathComponents
        guard ["https", "http"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased(), parts.count >= 5, parts[3] == "pull", let number = Int(parts[4]) else { return nil }
        let name = "\(parts[1])/\(parts[2])".lowercased()
        repository = ["github.com", "www.github.com"].contains(host) ? name : "\(host)/\(name)"
        self.number = number
    }

    /// The pull request that a command made, or found to be there already, going by what was printed: `gh pr create`
    /// gives the address on a line of its own. Nil unless that is beyond doubt, because what an agent reads and prints
    /// can hold the addresses of others.
    static func created(by command: String, printing output: String) -> PullRequestAddress? {
        guard isCreated(by: command) else { return nil }
        let found = output.split(whereSeparator: \.isNewline).compactMap { line -> PullRequestAddress? in
            let line = line.trimmingCharacters(in: .whitespaces)
            return line.wholeMatch(of: /https?:\/\/[^\s\/]+\/[^\s\/]+\/[^\s\/]+\/pull\/\d+/) == nil ? nil : URL(string: line).flatMap(PullRequestAddress.init)
        }
        return Set(found).count == 1 ? found.first : nil
    }

    /// Whether it runs `gh pr create`, and `gh` for nothing else.
    static func isCreated(by command: String) -> Bool {
        // Texts such as the description can say anything.
        let bare = command
            .replacing(/<<-?\s*(['"]?)(\w+)\1[\s\S]*?\n[ \t]*\2(?=\s|\)|$)/, with: " ")
            .replacing(/\\[\s\S]/, with: " ")
            // Whichever kind of quotation mark comes first counts: there are apostrophes between the others.
            .replacing(/'[^']*'|"[^"]*"/, with: "x")
        let uses = bare.split { ";&|\n()".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { $0.contains(/^(\w+=\S*\s+)*(\S*\/)?gh\s/) }
        return uses.count == 1 && uses[0].contains(/^(\w+=\S*\s+)*(\S*\/)?gh\s+((-R|--repo)[\s=]\S+\s+)?pr\s+create\b/)
    }
}
#endif
