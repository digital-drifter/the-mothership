import Foundation

/// Decides which tools should start by themselves. The app asks every few seconds while it is open.
public enum ToolScheduler {
    /// A set time missed by more than this (the app was closed, or the Mac asleep) is skipped, not caught up.
    public static let missedGrace: TimeInterval = 600

    /// The tools to start at `now`, with what started each. `lastStart` is each tool's most recent run by
    /// `ToolRef.id`; `running` names the tools with a run under way; `previousTick` is when this was last
    /// asked, or nil the first time.
    public static func due(
        tools: [(ref: ToolRef, tool: ToolConfig)], lastStart: [String: Date], running: Set<String>,
        previousTick: Date?, now: Date, calendar: Calendar = .current
    ) -> [(ref: ToolRef, trigger: ToolRun.Trigger)] {
        tools.compactMap { ref, tool in
            guard runsByItself(tool), !running.contains(ref.id) else { return nil }
            let last = lastStart[ref.id]
            // Only a time that came up since the last look counts, and never one from long ago.
            let windowStart = max(previousTick ?? .distantPast, now.addingTimeInterval(-missedGrace))
            let timeIsDue = tool.times.contains { time in
                guard let occurrence = latestOccurrence(of: time, atOrBefore: now, calendar: calendar) else { return false }
                return occurrence > windowStart && (last.map { $0 < occurrence } ?? true)
            }
            if timeIsDue { return (ref, .time) }
            if let interval = interval(of: tool), last.map({ now.timeIntervalSince($0) >= interval }) ?? true {
                return (ref, .interval)
            }
            return nil
        }
    }

    /// When the tool will next start by itself, or nil when it won't.
    public static func nextRun(tool: ToolConfig, lastStart: Date?, now: Date, calendar: Calendar = .current) -> Date? {
        guard runsByItself(tool) else { return nil }
        var candidates = tool.times.compactMap { nextOccurrence(of: $0, after: now, calendar: calendar) }
        if let interval = interval(of: tool) {
            candidates.append(lastStart.map { max($0.addingTimeInterval(interval), now) } ?? now)
        }
        return candidates.min()
    }

    /// Only background tools run unattended: a live session needs someone at it.
    private static func runsByItself(_ tool: ToolConfig) -> Bool {
        tool.mode == .background && !tool.isPaused
    }

    private static func interval(of tool: ToolConfig) -> TimeInterval? {
        guard let minutes = tool.intervalMinutes, minutes >= 1 else { return nil }
        return TimeInterval(minutes * 60)
    }

    private static func latestOccurrence(of time: ScheduledTime, atOrBefore now: Date, calendar: Calendar) -> Date? {
        occurrence(of: time, near: now, calendar: calendar, days: stride(from: 0, through: -7, by: -1)) { $0 <= now }
    }

    private static func nextOccurrence(of time: ScheduledTime, after now: Date, calendar: Calendar) -> Date? {
        occurrence(of: time, near: now, calendar: calendar, days: stride(from: 0, through: 7, by: 1)) { $0 > now }
    }

    /// The first day in `days` (offsets from today) on which the time falls on one of its weekdays and
    /// passes `accept`.
    private static func occurrence(
        of time: ScheduledTime, near now: Date, calendar: Calendar, days: StrideThrough<Int>, accept: (Date) -> Bool
    ) -> Date? {
        for offset in days {
            guard let day = calendar.date(byAdding: .day, value: offset, to: now),
                  let moment = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day),
                  time.weekdays.contains(calendar.component(.weekday, from: moment)), accept(moment)
            else { continue }
            return moment
        }
        return nil
    }
}
