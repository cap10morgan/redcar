#if os(macOS)
import Foundation
import RedcarModel

/// Where a person had an agent work, in `choices.json`. It helps to tell the next time.
struct PlaceChoice: Codable, Hashable, Sendable {
    var date: Date?
    var trigger: Trigger.ID?
    /// Of the ticket or pull request it was about, such as `SHOP-148`.
    var key: String?
    var title: String?
    var jiraProject: String?
    /// A `Place` as text.
    var place: String?
    /// Where Redcar had put it, if the person moved it from there.
    var insteadOf: String?

    static let most = 200
}

extension TriggerEvent {
    /// `SHOP` for `SHOP-148`. Nil for anything that isn't a ticket.
    var jiraProject: String? {
        fields["key"]?.wholeMatch(of: /([A-Za-z][A-Za-z0-9_]*)-[0-9]+/).map { $0.output.1.uppercased() }
    }

    /// The repository this is in, if it says so itself.
    var repository: String? {
        // An agent's own project counts for more than the pull request it was about.
        guard agentID == nil else { return nil }
        let named = fields["repo"] ?? ""
        return Place.isRepository(named) ? named : Place.repositories(linkedIn: named).first ?? url.flatMap(Place.repositoryName)
    }
}

extension Place {
    /// The repository that something on github.com is in.
    static func repositoryName(at url: URL) -> String? {
        guard ["github.com", "www.github.com"].contains(url.host()?.lowercased()) else { return nil }
        return repositories(linkedIn: "github.com" + url.path()).first
    }

    /// Every repository on github.com that the text has an address of, in the order they come up.
    static func repositories(linkedIn text: String) -> [String] {
        var seen: Set<String> = []
        return text.matches(of: /github\.com[\/:]([A-Za-z0-9_\-]+)\/([A-Za-z0-9._\-]+)/.ignoresCase()).compactMap { match in
            // A full stop after an address ends the sentence.
            let name = match.output.2.replacing(/\.+$/, with: "").replacing(/\.git$/, with: "")
            let repository = "\(match.output.1)/\(name)"
            return isRepository(repository) && seen.insert(repository.lowercased()).inserted ? repository : nil
        }
    }
}
#endif
