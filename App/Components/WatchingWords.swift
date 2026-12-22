import Foundation
import RedcarModel

/// Says how a trigger's last check went.
enum WatchingWords {
    static func status(_ status: TriggerStatus, now: Date = .now) -> String {
        var parts: [String] = []
        if let checked = status.lastChecked { parts.append("Checked \(ago(checked, now))") }
        if let next = status.nextCheck { parts.append(isSchedule(status) ? "Next \(soon(next, now))" : "next check \(soon(next, now))") }
        parts.append(status.lastFired.map { "last fired \(ago($0, now))" } ?? "hasn’t fired yet")
        let line = parts.joined(separator: ", ")
        return line.prefix(1).uppercased() + line.dropFirst()
    }

    private static func isSchedule(_ status: TriggerStatus) -> Bool {
        if case .schedule = status.trigger.when { true } else { false }
    }

    // MARK: Times

    static func ago(_ date: Date, _ now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        return seconds < 60 ? "just now" : "\(length(seconds)) ago"
    }

    static func soon(_ date: Date, _ now: Date) -> String {
        let seconds = date.timeIntervalSince(now)
        if seconds < 60 { return "in under a minute" }
        if seconds < 3600 { return "in \(length(seconds))" }
        let time = date.formatted(date: .omitted, time: .shortened)
        if Calendar.current.isDate(date, inSameDayAs: now) { return "today at \(time)" }
        if let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: now), Calendar.current.isDate(date, inSameDayAs: tomorrow) { return "tomorrow at \(time)" }
        return "\(date.formatted(.dateTime.weekday(.wide))) at \(time)"
    }

    private static func length(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        let (count, unit) = minutes < 60 ? (minutes, "minute") : minutes < 24 * 60 ? (minutes / 60, "hour") : (minutes / (24 * 60), "day")
        return "\(count) \(unit)\(count == 1 ? "" : "s")"
    }
}
