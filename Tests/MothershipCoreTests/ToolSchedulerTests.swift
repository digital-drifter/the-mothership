import Foundation
import Testing
@testable import MothershipCore

struct ToolSchedulerTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    /// A Wednesday.
    private func date(_ hour: Int, _ minute: Int, day: Int = 9) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: minute))!
    }

    private let ref = ToolRef(scope: .app, slug: "t")

    private func tool(interval: Int? = nil, times: [ScheduledTime] = []) -> ToolConfig {
        var tool = ToolConfig(slug: "t", name: "T", instructions: "x")
        tool.intervalMinutes = interval
        tool.times = times
        return tool
    }

    private func due(
        _ tool: ToolConfig, lastStart: Date? = nil, running: Bool = false, previousTick: Date?, now: Date
    ) -> ToolRun.Trigger? {
        ToolScheduler.due(
            tools: [(ref, tool)], lastStart: lastStart.map { [ref.id: $0] } ?? [:], running: running ? [ref.id] : [],
            previousTick: previousTick, now: now, calendar: calendar
        ).first?.trigger
    }

    @Test func testAToolWithoutAScheduleIsNeverDue() -> Void {
        #expect(due(tool(), previousTick: date(9, 0), now: date(9, 1)) == nil)
    }

    @Test func testAnIntervalToolIsDueOnceTheIntervalHasPassed() -> Void {
        let every5 = tool(interval: 5)
        #expect(due(every5, lastStart: date(9, 0), previousTick: date(9, 3), now: date(9, 4)) == nil)
        #expect(due(every5, lastStart: date(9, 0), previousTick: date(9, 4), now: date(9, 5)) == .interval)
        #expect(due(every5, lastStart: date(9, 0), previousTick: date(9, 4), now: date(11, 0)) == .interval)
    }

    @Test func testAnIntervalToolThatHasNeverRunIsDueAtOnce() -> Void {
        #expect(due(tool(interval: 30), previousTick: nil, now: date(9, 0)) == .interval)
    }

    @Test func testARunningOrPausedOrSessionToolIsNotDue() -> Void {
        #expect(due(tool(interval: 5), lastStart: date(8, 0), running: true, previousTick: date(9, 0), now: date(9, 1)) == nil)
        var paused = tool(interval: 5)
        paused.isPaused = true
        #expect(due(paused, lastStart: date(8, 0), previousTick: date(9, 0), now: date(9, 1)) == nil)
        var session = tool(interval: 5)
        session.mode = .session
        #expect(due(session, lastStart: date(8, 0), previousTick: date(9, 0), now: date(9, 1)) == nil)
    }

    @Test func testAnIntervalBelowOneMinuteIsIgnored() -> Void {
        #expect(due(tool(interval: 0), previousTick: nil, now: date(9, 0)) == nil)
    }

    @Test func testASetTimeIsDueWhenItFallsSinceTheLastTick() -> Void {
        // Wednesday is weekday 4.
        let at930 = tool(times: [ScheduledTime(weekdays: [4], hour: 9, minute: 30)])
        #expect(due(at930, previousTick: date(9, 28), now: date(9, 29)) == nil)
        #expect(due(at930, previousTick: date(9, 29), now: date(9, 30)) == .time)
        #expect(due(at930, previousTick: date(9, 30), now: date(9, 31)) == nil)
    }

    @Test func testASetTimeOnAnotherWeekdayIsNotDue() -> Void {
        let thursdays = tool(times: [ScheduledTime(weekdays: [5], hour: 9, minute: 30)])
        #expect(due(thursdays, previousTick: date(9, 29), now: date(9, 30)) == nil)
    }

    @Test func testASetTimeMissedByALittleStillRunsButNotOneMissedByALot() -> Void {
        let at930 = tool(times: [ScheduledTime(weekdays: [4], hour: 9, minute: 30)])
        // The app opens (no earlier tick) 5 minutes late: it runs. 20 minutes late: it doesn't.
        #expect(due(at930, previousTick: nil, now: date(9, 35)) == .time)
        #expect(due(at930, previousTick: nil, now: date(9, 50)) == nil)
        // The Mac slept through it: the tick before was long ago.
        #expect(due(at930, previousTick: date(7, 0), now: date(9, 50)) == nil)
        #expect(due(at930, previousTick: date(7, 0), now: date(9, 36)) == .time)
    }

    @Test func testASetTimeDoesNotFireTwice() -> Void {
        let at930 = tool(times: [ScheduledTime(weekdays: [4], hour: 9, minute: 30)])
        #expect(due(at930, lastStart: date(9, 30), previousTick: nil, now: date(9, 32)) == nil)
    }

    @Test func testASetTimeWinsOverTheIntervalWhenBothAreDue() -> Void {
        let both = tool(interval: 5, times: [ScheduledTime(weekdays: [4], hour: 9, minute: 30)])
        #expect(due(both, lastStart: date(9, 0), previousTick: date(9, 29), now: date(9, 30)) == .time)
    }

    @Test func testNextRunIsTheSoonerOfIntervalAndSetTime() -> Void {
        let both = tool(interval: 60, times: [ScheduledTime(weekdays: [4, 5], hour: 9, minute: 30)])
        #expect(ToolScheduler.nextRun(tool: both, lastStart: date(9, 0), now: date(9, 10), calendar: calendar) == date(9, 30))
        #expect(ToolScheduler.nextRun(tool: both, lastStart: date(9, 31), now: date(9, 40), calendar: calendar) == date(10, 31))
        let onlyTime = tool(times: [ScheduledTime(weekdays: [4, 5], hour: 9, minute: 30)])
        #expect(ToolScheduler.nextRun(tool: onlyTime, lastStart: nil, now: date(9, 40), calendar: calendar) == date(9, 30, day: 10))
        #expect(ToolScheduler.nextRun(tool: tool(interval: 5), lastStart: nil, now: date(9, 0), calendar: calendar) == date(9, 0))
        #expect(ToolScheduler.nextRun(tool: tool(), lastStart: nil, now: date(9, 0), calendar: calendar) == nil)
        var paused = both
        paused.isPaused = true
        #expect(ToolScheduler.nextRun(tool: paused, lastStart: nil, now: date(9, 0), calendar: calendar) == nil)
    }

    @Test func testATimeWithNoWeekdaysNeverRuns() -> Void {
        let never = tool(times: [ScheduledTime(weekdays: [], hour: 9, minute: 30)])
        #expect(due(never, previousTick: date(9, 29), now: date(9, 30)) == nil)
        #expect(ToolScheduler.nextRun(tool: never, lastStart: nil, now: date(9, 0), calendar: calendar) == nil)
    }
}
