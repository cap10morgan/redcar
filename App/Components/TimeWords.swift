import Foundation

/// Moments in words, the same everywhere.
enum TimeWords {
    /// "just now", "6 minutes ago", "3 days ago"
    static func ago(_ date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        return seconds < 60 ? "just now" : "\(length(seconds)) ago"
    }

    /// "in 5 minutes", "today at 8:30 AM", "tomorrow at 8:30 AM", "on Friday at 8:30 AM", "on March 3 at 8:30 AM"
    static func soon(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return "in under a minute" }
        if seconds < 3600 { return "in \(length(seconds))" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        let day = switch days {
        case 0: "today"
        case 1: "tomorrow"
        case ..<7: "on \(date.formatted(.dateTime.weekday(.wide)))"
        default: "on \(date.formatted(.dateTime.month(.wide).day()))"
        }
        return "\(day) at \(date.formatted(date: .omitted, time: .shortened))"
    }

    private static func length(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let (count, unit) = minutes < 60 ? (minutes, "minute") : minutes < 24 * 60 ? (minutes / 60, "hour") : (minutes / (24 * 60), "day")
        return "\(count) \(unit)\(count == 1 ? "" : "s")"
    }
}
