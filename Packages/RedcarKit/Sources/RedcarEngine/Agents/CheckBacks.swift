#if os(macOS)
import Foundation

/// When Claude has arranged to look at something again. It keeps these times only in its process, and
/// reports them nowhere but in the calls that make them.
struct CheckBacks {
    private var calls: [String: ClaudeMessage.ToolCall] = [:]
    /// When each is due. In the distant future for what repeats.
    private var times: [String: Date] = [:]

    /// The process must live until then.
    var last: Date? { times.values.max().map { $0 == .distantFuture ? $0 : $0 + Self.lateness } }

    /// Claude began something nobody asked for. If a check-back was due, that was it.
    mutating func claudeCameBack(now: Date) {
        guard let next = times.min(by: { $0.value < $1.value }), next.value <= now + Self.earliness else { return }
        times[next.key] = nil
    }

    mutating func began(_ call: ClaudeMessage.ToolCall) {
        if ["CronCreate", "CronDelete", "ScheduleWakeup"].contains(call.name) { calls[call.id] = call }
    }

    mutating func ended(_ result: ClaudeMessage.ToolResult, now: Date, calendar: Calendar = Calendar(identifier: .gregorian)) {
        guard let call = calls.removeValue(forKey: result.toolUseID), !result.isError, !result.wasDenied else { return }
        switch call.name {
        case "CronCreate":
            // "Scheduled one-shot task c7ed1c95 (36 13 22 12 *)." and "Scheduled recurring job 7d9d51e6 (…)."
            let id = result.text.firstMatch(of: /(?:task|job) (\w+)/).map { String($0.output.1) } ?? call.id
            let isOnce = call.input["recurring"]?.bool == false
            times[id] = (isOnce ? Self.time(call.input["cron"]?.string ?? "", after: now, calendar) : nil) ?? .distantFuture
        case "CronDelete":
            if let id = call.input["id"]?.string { times[id] = nil }
        default:
            // There is only ever one.
            times["wakeup"] = now.addingTimeInterval((call.input["delaySeconds"]?.number ?? 3600))
        }
    }

    /// Claude Code spreads scheduled work out by up to half an hour.
    private static let lateness: TimeInterval = 45 * 60
    /// And begins some of it a little before its time.
    private static let earliness: TimeInterval = 2 * 60

    /// When "36 13 22 12 *" comes round. Nil for anything less exact.
    private static func time(_ cron: String, after now: Date, _ calendar: Calendar) -> Date? {
        let fields = cron.split(separator: " ").prefix(4).map { Int($0) }
        guard fields.count == 4, let minute = fields[0], let hour = fields[1], let day = fields[2], let month = fields[3] else { return nil }
        // From a minute ago: it may be due within this one.
        return calendar.nextDate(after: now.addingTimeInterval(-60), matching: DateComponents(month: month, day: day, hour: hour, minute: minute), matchingPolicy: .nextTime)
    }
}
#endif
