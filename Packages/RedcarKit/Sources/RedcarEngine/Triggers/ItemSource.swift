#if os(macOS)
import Foundation

/// A Jira issue, a pull request or a line from a script, as triggers see it.
struct FoundItem: Hashable, Sendable {
    var id: String
    var title: String
    var url: URL?
    var fields: [String: String] = [:]
    /// One line for the UI: "SHOP-148 is In Progress".
    var summary: String
    /// What the service itself calls this item, for fetching more about it.
    var remoteID = ""

    /// What it is remembered by. A key or an address changes when its project or repository is renamed.
    var lastingID: String { remoteID.isEmpty ? id : remoteID }

    var event: TriggerEvent {
        TriggerEvent(id: id, title: title, url: url, fields: fields, summary: summary)
    }
}

/// Everything that matches one search.
struct FoundList: Hashable, Sendable {
    var items: [FoundItem]
    /// Whose list it is, since "assigned to me" is someone else's after switching accounts. Empty if unknown.
    var account = ""
}

/// Why a check didn't work, in words the user can act on.
struct CheckFailure: Error, Equatable {
    var message: String
    /// The service said not to come back sooner than this.
    var retryAfter: TimeInterval?
    /// Nobody answered, as when the Mac has just woken and isn't online yet.
    var isOffline = false

    init(_ message: String, retryAfter: TimeInterval? = nil, isOffline: Bool = false) {
        self.message = message
        self.retryAfter = retryAfter
        self.isOffline = isOffline
    }

    init(_ error: any Error) {
        self = error as? CheckFailure ?? CheckFailure(error.localizedDescription)
    }

    /// More than this and the search is too broad to say what is new in it.
    static let mostItems = 1000

    static let tooMany = CheckFailure("More than \(mostItems.formatted()) items match, too many to watch. Make the search narrower.")
}

/// Somewhere that can be searched. Answers are all or nothing: a list that couldn't be read to
/// the end is a failure, because a short list would look like items leaving.
protocol ItemSource: Sendable {
    func matches(_ queries: [String]) async -> [String: Result<FoundList, CheckFailure>]
    /// The same items with `details` filled in, and what else says which project they belong to.
    func addingDetails(to items: [FoundItem]) async throws -> [FoundItem]
}

extension String {
    /// Long descriptions cost money and bury the task.
    func shortened(to limit: Int = 12_000) -> String {
        count > limit ? prefix(limit) + "\n[shortened]" : self
    }
}
#endif
