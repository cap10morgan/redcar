import Foundation

/// Where an agent works: a folder on the host, or a GitHub repository.
///
/// `AgentPlan.projectPath` and `Agent.projectPath` hold one as text. A repository is used where the host already
/// has it, and cloned if it has it nowhere.
public enum Place: Codable, Hashable, Sendable {
    /// Absolute path.
    case folder(String)
    /// `owner/name` on github.com.
    case repository(String)

    /// Nil for an empty text, which means that the project isn't known yet, and for anything that is neither.
    public init?(_ text: String) {
        if text.hasPrefix("/") {
            self = .folder(text)
        } else if Self.isRepository(text) {
            self = .repository(text)
        } else {
            return nil
        }
    }

    public var text: String {
        switch self {
        case .folder(let path): path
        case .repository(let name): name
        }
    }

    /// The folder's name, or the whole name of the repository.
    public var name: String {
        switch self {
        case .folder(let path): (path as NSString).lastPathComponent
        case .repository(let name): name
        }
    }

    /// Whether this is an `owner/name` GitHub could have given out. It is handed to `gh` and names a folder,
    /// so nothing else gets through, whoever wrote it.
    public static func isRepository(_ text: String) -> Bool {
        guard let match = text.wholeMatch(of: /[A-Za-z0-9](?:[A-Za-z0-9\-_]{0,99})\/([A-Za-z0-9._\-]{1,100})/) else { return false }
        return match.output.1 != "." && match.output.1 != ".." && !match.output.1.hasPrefix("-")
    }
}

/// A repository the host's GitHub account can reach.
public struct Repository: Codable, Hashable, Identifiable, Sendable {
    /// `owner/name`
    public var name: String
    /// GitHub's description, on one line. Often empty.
    public var about: String
    public var id: String { name }
    public init(name: String, about: String = "") {
        self.name = name
        self.about = about
    }
}

extension Agent {
    /// What to ask about where an agent should work, when Redcar can't tell or shouldn't decide.
    public struct PlaceQuestion: Codable, Hashable, Sendable {
        public struct Suggestion: Codable, Hashable, Identifiable, Sendable {
            public var place: Place
            /// Why it may be this one, or what happens if it is chosen, in a few words. Often empty.
            public var detail: String
            public var id: Place { place }
            public init(_ place: Place, detail: String = "") {
                self.place = place
                self.detail = detail
            }
        }

        /// What it will be told to do.
        public var prompt: String
        /// Why Redcar asks, in a sentence or two for the user.
        public var why: String
        /// Best first. May be empty.
        public var suggestions: [Suggestion]

        public init(prompt: String, why: String, suggestions: [Suggestion] = []) {
            self.prompt = prompt
            self.why = why
            self.suggestions = suggestions
        }
    }

    /// Where it works, once that is known.
    public var place: Place? { Place(projectPath) }
}
