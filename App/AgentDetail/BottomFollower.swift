import CoreGraphics

/// Decides whether a growing conversation should keep its end in view.
/// It follows until the person scrolls up, and again once they are back at the end.
struct BottomFollower: Equatable, Sendable {
    struct Position: Equatable, Sendable {
        var offset: CGFloat
        var distanceToEnd: CGFloat
    }

    static let closeEnough: CGFloat = 40

    private(set) var isFollowing = true
    private var last: Position?

    /// Takes a new scroll position. Returns true if the view should scroll to the end now.
    mutating func moved(to position: Position) -> Bool {
        defer { last = position }
        if position.distanceToEnd <= Self.closeEnough {
            isFollowing = true
            return false
        }
        // Growing content increases the distance but doesn't move the offset back. Only a person does both.
        if let last, position.offset < last.offset - 1, position.distanceToEnd > last.distanceToEnd {
            isFollowing = false
        }
        return isFollowing
    }

    /// For when something opens in place: what the person is looking at must stay put.
    mutating func hold() { isFollowing = false }

    mutating func resume() { isFollowing = true }
}
