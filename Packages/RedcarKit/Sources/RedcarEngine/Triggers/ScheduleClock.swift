#if os(macOS)
import Foundation
import RedcarModel

extension Trigger.Schedule {
    /// The time on `day`. A time that a clock change skips happens right after the gap, and one
    /// that a clock change repeats happens the first time.
    func time(on day: Date, in calendar: Calendar) -> Date? {
        guard weekdays.contains(calendar.component(.weekday, from: day)) else { return nil }
        let start = calendar.startOfDay(for: day)
        if hour == 0, minute == 0 { return start }
        guard let time = calendar.nextDate(after: start, matching: DateComponents(hour: hour, minute: minute, second: 0), matchingPolicy: .nextTime, repeatedTimePolicy: .first),
              calendar.isDate(time, inSameDayAs: day) else { return nil }
        return time
    }

    /// The next time after `date` on a day that hasn't had its run yet.
    func next(after date: Date, lastRunDay: String?, in calendar: Calendar) -> Date? {
        (0...8).lazy
            .compactMap { calendar.date(byAdding: .day, value: $0, to: date) }
            .filter { Self.name(of: $0, in: calendar) != lastRunDay }
            .compactMap { time(on: $0, in: calendar) }
            .first { $0 > date }
    }

    /// A time that has come, hasn't run, and isn't too long ago to be useful. `since` is when the
    /// trigger was turned on: nothing before that counts as missed.
    func due(at now: Date, since: Date, lastRunDay: String?, isMorningSummary: Bool, in calendar: Calendar) -> Date? {
        // Yesterday too, for a time shortly before midnight.
        for offset in [0, -1] {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now), let time = time(on: day, in: calendar),
                  time <= now, time >= since, Self.name(of: time, in: calendar) != lastRunDay else { continue }
            var latest = time.addingTimeInterval(2 * 3600)
            if isMorningSummary, let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: time), time < noon { latest = noon }
            if now < latest { return time }
        }
        return nil
    }

    /// Days are remembered by name, so a flight across time zones neither repeats nor skips one.
    static func name(of day: Date, in calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}
#endif
