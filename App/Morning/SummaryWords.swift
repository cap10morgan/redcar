import Foundation
import RedcarModel

extension MorningSummary {
    /// What to call the period the summary looks back on. It ends when the summary was written, so it can take in
    /// a weekend, and some of the same day.
    func pastTitle(now: Date = .now, calendar: Calendar = .current) -> String {
        let days = Self.days(from: since, to: date, calendar)
        let isToday = calendar.isDate(date, inSameDayAs: now)
        if days < 1 { return isToday ? "Earlier today" : "Earlier that day" }
        if days == 1, isToday { return "Since yesterday" }
        return "Since " + (days < 7 ? since.formatted(.dateTime.weekday(.wide)) : since.formatted(.dateTime.month(.wide).day()))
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
