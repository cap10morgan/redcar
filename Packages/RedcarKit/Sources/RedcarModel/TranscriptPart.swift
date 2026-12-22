import Foundation

/// Up to where a viewer knows a conversation, as its host counts.
public struct TranscriptMark: Codable, Hashable, Sendable {
    /// Another one when the host began to count anew, as after a restart. Older marks and places mean nothing then.
    public var run: UUID
    public var revision: Int
    public init(run: UUID, revision: Int) {
        self.run = run
        self.revision = revision
    }

    /// Everything there is, in the same count.
    public var beginning: TranscriptMark { TranscriptMark(run: run, revision: 0) }
}

/// A piece of a conversation, so that a long one neither holds up everything else nor has to arrive at once.
public struct TranscriptPart: Codable, Hashable, Sendable {
    public struct Entry: Codable, Hashable, Sendable {
        /// Its position in the whole conversation, which never changes.
        public var place: Int
        public var item: TranscriptItem
        public init(place: Int, item: TranscriptItem) {
            self.place = place
            self.item = item
        }
    }

    /// In order.
    public var entries: [Entry]
    /// How things were when this was read.
    public var mark: TranscriptMark
    /// What was asked for goes on before this place. 0 if that was all.
    public var rest: Int

    public init(entries: [Entry], mark: TranscriptMark, rest: Int) {
        self.entries = entries
        self.mark = mark
        self.rest = rest
    }
}
