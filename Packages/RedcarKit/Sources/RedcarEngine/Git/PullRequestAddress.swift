#if os(macOS)
import Foundation

/// Which pull request an address is about, however it is written.
struct PullRequestAddress: Hashable {
    /// As `GitHubAddress.repository` has it, in lower case.
    let repository: String
    let number: Int

    init?(_ url: URL) {
        let parts = url.pathComponents
        guard ["https", "http"].contains(url.scheme?.lowercased()), let host = url.host()?.lowercased(), parts.count >= 5, parts[3] == "pull", let number = Int(parts[4]) else { return nil }
        let name = "\(parts[1])/\(parts[2])".lowercased()
        repository = ["github.com", "www.github.com"].contains(host) ? name : "\(host)/\(name)"
        self.number = number
    }

    /// The one that `gh pr create` says it made, or that was there already. It prints the address on a line of its own.
    static func created(in output: String) -> URL? {
        output.split(whereSeparator: \.isNewline).lazy.compactMap { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return line.contains(" ") ? nil : URL(string: line).flatMap { PullRequestAddress($0) == nil ? nil : $0 }
        }.last
    }

    /// Whether a command makes a pull request.
    static func isCreated(by command: String) -> Bool { command.contains(/\bgh\b[^\n;|&]*\bpr\s+create\b/) }
}
#endif
