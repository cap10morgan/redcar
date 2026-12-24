import CoreGraphics

/// Decides whether a growing conversation should keep its end in view.
/// It follows until the person scrolls up, and again once they are back at the end. Until then, rows put above what is
/// on screen must not move it.
struct BottomFollower: Equatable, Sendable {
    struct Position: Equatable, Sendable {
        var offset: CGFloat
        /// Negative when scrolled past the end, as when the content has shrunk.
        var distanceToEnd: CGFloat
        var topInset: CGFloat = 0
        /// The first row there was. Another one means that rows were put above the others.
        var firstRow: String?
    }

    /// Where a row is in the conversation, on screen or not.
    struct Place: Equatable, Sendable {
        var top: CGFloat
        var firstRow: String?
    }

    /// What stays where it is on screen while rows are put above it.
    private struct Kept: Equatable, Sendable {
        var row: String?
        /// How far below the offset the row is.
        var depth: CGFloat = 0
        /// Leads to about the right place until the row is there again. Only about: the height of rows that aren't
        /// near is a guess, and SwiftUI guesses anew.
        var distanceToEnd: CGFloat
        /// The view got to about the right place. If the row isn't there, it is gone, as when it became part of a group.
        var hasArrived = false
    }

    static let closeEnough: CGFloat = 40
    /// About where people read.
    private static let readingDepth: CGFloat = 300

    private(set) var isFollowing = true
    /// Until the person moves the view, growing content must not be taken for being back at the end.
    private var isHeld = false
    private var last: Position?
    private var firstRow: String?
    /// The top of every row SwiftUI has made.
    private var tops: [String: CGFloat] = [:]
    private var kept: Kept?
    /// Where the view was sent to keep something in place, to tell that from a person scrolling.
    private var asked: CGFloat?

    /// Takes a new scroll position. Returns true if the view should scroll to the end now.
    /// `isScrolling` is true while a person's finger, or the bounce after it, moves the view.
    mutating func moved(to position: Position, isScrolling: Bool = false) -> Bool {
        defer { last = position }
        if let last {
            let back = last.offset - position.offset
            let farther = position.distanceToEnd - last.distanceToEnd
            if abs(back) > 0.5, isScrolling || abs(farther - back) < 1 { isHeld = false }
            // Going back by exactly as much as the end got farther away is a person scrolling. Growing content
            // and bars that change size also move the end, but not like that. A plain mouse wheel sends no phases,
            // so `isScrolling` alone can't tell.
            if back > 0.5, isScrolling ? farther > 0 : abs(farther - back) < 1 {
                isFollowing = position.distanceToEnd <= Self.closeEnough
                return false
            }
        }
        if position.distanceToEnd <= Self.closeEnough, !isHeld { isFollowing = true }
        return isFollowing && !isScrolling && abs(position.distanceToEnd) > 1
    }

    /// Where the view has to go so that what is on screen seems not to move, or nil if it is right. Ask this before
    /// `moved`. Rows are measured only when they come near, so it takes several turns.
    mutating func offsetToStay(at position: Position) -> CGFloat? {
        begin(with: position.firstRow)
        guard !isFollowing, let kept, let last else { return nil }
        let hasGrown = abs(position.offset + position.distanceToEnd - last.offset - last.distanceToEnd) > 1
        if !hasGrown, abs(position.offset - last.offset) > 0.5, asked.map({ abs(position.offset - $0) > 1 }) ?? true {
            // A person scrolls.
            self.kept = nil
            return nil
        }
        let top = kept.row.flatMap { tops[$0] }
        if top == nil, kept.hasArrived, hasGrown {
            self.kept = nil
            return nil
        }
        let offset = top.map { $0 - kept.depth } ?? position.offset + position.distanceToEnd - kept.distanceToEnd
        guard abs(offset - position.offset) > 0.5 else {
            self.kept?.hasArrived = true
            return nil
        }
        asked = offset
        return offset
    }

    /// Takes the place of a row. Returns where the view has to go so that what is on screen seems not to move.
    mutating func offsetToStay(with row: String, at place: Place) -> CGFloat? {
        begin(with: place.firstRow)
        tops[row] = place.top
        guard !isFollowing, let kept, kept.row == row else { return nil }
        let offset = place.top - kept.depth
        if let last, last.firstRow == firstRow, abs(offset - last.offset) <= 0.5 { return nil }
        asked = offset
        return offset
    }

    /// The row is far from the screen, where nobody measures it.
    mutating func forget(_ row: String) { tops[row] = nil }

    /// Both a position and a row can be the first to tell of rows above the others, so what was before is still here.
    private mutating func begin(with firstRow: String?) {
        guard firstRow != self.firstRow else { return }
        if self.firstRow != nil, kept == nil, !isFollowing, let last {
            let row = tops.min { abs($0.value - last.offset - Self.readingDepth) < abs($1.value - last.offset - Self.readingDepth) }
            kept = Kept(row: row?.key, depth: row.map { $0.value - last.offset } ?? 0, distanceToEnd: last.distanceToEnd)
        }
        self.firstRow = firstRow
        tops = [:]
    }

    /// For when something opens in place: what the person is looking at must stay put.
    mutating func hold() { (isFollowing, isHeld, kept) = (false, true, nil) }

    mutating func resume() { (isFollowing, isHeld, kept) = (true, false, nil) }
}
