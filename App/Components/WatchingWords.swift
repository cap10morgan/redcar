import Foundation
import RedcarModel

/// Says how a trigger's last check went.
enum WatchingWords {
    static func status(_ status: TriggerStatus, now: Date = .now) -> String {
        var parts: [String] = []
        if let checked = status.lastChecked { parts.append("checked \(TimeWords.ago(checked, now: now))") }
        if let next = status.nextCheck { parts.append("\(isSchedule(status) ? "runs" : "next check") \(TimeWords.soon(next, now: now))") }
        parts.append(status.lastFired.map { "last fired \(TimeWords.ago($0, now: now))" } ?? "hasn’t fired yet")
        return parts.joined(separator: ", ").capitalizedFirst
    }

    private static func isSchedule(_ status: TriggerStatus) -> Bool {
        if case .schedule = status.trigger.when { true } else { false }
    }
}
