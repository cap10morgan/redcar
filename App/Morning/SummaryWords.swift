import Foundation
import RedcarModel

extension MorningSummary {
    /// What to call the period the summary looks back on: "Yesterday", or the real day when
    /// that isn't what it was, as on a Monday.
    func pastTitle(now: Date = .now, calendar: Calendar = .current) -> String {
        let days = Self.days(from: since, to: date, calendar)
        if days <= 1, calendar.isDate(date, inSameDayAs: now) { return days < 1 ? "Earlier today" : "Yesterday" }
        if days < 1 { return "Earlier that day" }
        return days < 7 ? since.formatted(.dateTime.weekday(.wide)) : "Since \(since.formatted(.dateTime.month(.wide).day()))"
    }

    func todayTitle(now: Date = .now, calendar: Calendar = .current) -> String {
        calendar.isDate(date, inSameDayAs: now) ? "Today" : date.formatted(.dateTime.weekday(.wide))
    }

    /// Plain text to paste into a standup channel. Leaves out what is only for the reader.
    func standupText(now: Date = .now) -> String {
        [(pastTitle(now: now), yesterday), (todayTitle(now: now), today), ("Blockers", blockers)]
            .filter { !$0.1.isEmpty }
            .map { title, lines in
                ([title] + lines.map { line in "• \(line.text)" + (line.url.map { " \($0.absoluteString)" } ?? "") }).joined(separator: "\n")
            }
            .joined(separator: "\n\n")
    }

    var isEmpty: Bool { yesterday.isEmpty && today.isEmpty && blockers.isEmpty && needsYou.isEmpty }

    private static func days(from start: Date, to end: Date, _ calendar: Calendar) -> Int {
        calendar.dateComponents([.day], from: calendar.startOfDay(for: start), to: calendar.startOfDay(for: end)).day ?? 0
    }
}
