import Foundation

extension Date {
    /// "today at 8:30 AM", "tomorrow at 8:30 AM", "on Friday at 8:30 AM", "on March 3 at 8:30 AM"
    var dayAndTime: String {
        let calendar = Calendar.current
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: .now), to: calendar.startOfDay(for: self)).day ?? 0
        let day = switch days {
        case 0: "today"
        case 1: "tomorrow"
        case -1: "yesterday"
        case 2...6: "on \(formatted(.dateTime.weekday(.wide)))"
        default: "on \(formatted(.dateTime.month(.wide).day()))"
        }
        return "\(day) at \(formatted(date: .omitted, time: .shortened))"
    }

    /// "just now", "6 minutes ago", "yesterday"
    var ago: String {
        if Date.now.timeIntervalSince(self) < 60 { return "just now" }
        return formatted(.relative(presentation: .named, unitsStyle: .wide))
    }
}
