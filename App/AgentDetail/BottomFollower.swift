import CoreGraphics

/// Decides whether a growing conversation should keep its end in view.
/// It follows until the person scrolls up, and again once they are back at the end.
struct BottomFollower: Equatable, Sendable {
    struct Position: Equatable, Sendable {
        var offset: CGFloat
        /// Negative when scrolled past the end, as when the content has shrunk.
        var distanceToEnd: CGFloat
        var topInset: CGFloat = 0
    }

    static let closeEnough: CGFloat = 40

    private(set) var isFollowing = true
    /// Until the person moves the view, growing content must not be taken for being back at the end.
    private var isHeld = false
    private var last: Position?
    /// How far from the end the view stays while rows are put above it.
    private var kept: CGFloat?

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

    /// For when rows are put above what is on screen: where the view has to go so that nothing seems to move. Nil if
    /// it is right. Ask this before `moved`. Rows are measured only when they come near, so it takes several turns.
    mutating func offsetAfterGrowth(to position: Position) -> CGFloat? {
        guard !isFollowing, let last else { return nil }
        let hasGrown = abs(position.offset + position.distanceToEnd - last.offset - last.distanceToEnd) > 1
        let away = position.distanceToEnd - (kept ?? last.distanceToEnd)
        if hasGrown { kept = kept ?? last.distanceToEnd } else if abs(away) > 1 { kept = nil }
        return hasGrown && abs(away) > 1 ? position.offset + away : nil
    }

    /// For when something opens in place: what the person is looking at must stay put.
    mutating func hold() { (isFollowing, isHeld) = (false, true) }

    mutating func resume() { (isFollowing, isHeld) = (true, false) }
}
