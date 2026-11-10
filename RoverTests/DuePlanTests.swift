import Foundation
import Testing
@testable import Rover

@Suite("Due notifications and badge")
struct DuePlanTests {
    let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        return calendar
    }()

    func day(_ d: Int) -> CalendarDay { CalendarDay(year: 2026, month: 11, day: d) }

    func at(_ d: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: hour, minute: minute))!
    }

    func task(_ id: String, due: Due?, done: Bool = false, alertsItself: Bool? = nil, source: SourceKind = .jira) -> DisplayTask {
        let item = TaskItem(id: TaskID(source: source, itemID: id), title: "Task \(id)", isCompleted: done, due: due,
                            reference: source == .jira ? "IT-\(id)" : nil, alertsItself: alertsItself)
        return DisplayTask(item: item, base: item, write: nil, changedElsewhere: false)
    }

    @Test func countsOnlyOpenTasksDueBeforeToday() {
        let plan = DuePlan([
            task("1", due: Due(day: day(5))),
            task("2", due: Due(day: day(8))),
            task("3", due: Due(day: day(9))),            // today: not overdue yet
            task("4", due: Due(day: day(6)), done: true),
            task("5", due: nil),
        ], now: at(9, 14), calendar: calendar)
        #expect(plan.overdue == 2)
    }

    @Test func aTaskWithATimeIsOverdueOnceItPasses() {
        let plan = DuePlan([
            task("1", due: Due(day: day(9), time: at(9, 11)), alertsItself: true, source: .reminders),
            task("2", due: Due(day: day(9), time: at(9, 13, 59)), source: .reminders),
            task("3", due: Due(day: day(9), time: at(9, 16)), source: .reminders),   // later today
        ], now: at(9, 14), calendar: calendar)
        #expect(plan.overdue == 2)
        #expect(plan.badges == [at(9, 16): 3])
    }

    @Test func alertsAtTheDueTimeOrNineOnDateOnlyDays() {
        let plan = DuePlan([
            task("1", due: Due(day: day(10))),
            task("2", due: Due(day: day(9), time: at(9, 16, 30)), source: .reminders),
            task("3", due: Due(day: day(9))),             // 9 AM today has passed
            task("4", due: Due(day: day(8))),             // overdue: no new alert
        ], now: at(9, 14), calendar: calendar)
        #expect(plan.alerts.map(\.id.itemID) == ["2", "1"])
        #expect(plan.alerts[0].at == at(9, 16, 30))
        #expect(plan.alerts[0].body == "Due now · Reminders")
        #expect(plan.alerts[1].at == at(10, 9))
        #expect(plan.alerts[1].body == "Due today · Jira · IT-1")
    }

    @Test func leavesRemindersWithTheirOwnAlarmToReminders() {
        let plan = DuePlan([task("1", due: Due(day: day(10), time: at(10, 8)), alertsItself: true, source: .reminders)],
                           now: at(9, 14), calendar: calendar)
        #expect(plan.alerts.isEmpty)
    }

    @Test func badgeGrowsAtEachMidnightAfterADueDay() {
        let plan = DuePlan([
            task("1", due: Due(day: day(7))),
            task("2", due: Due(day: day(9))),
            task("3", due: Due(day: day(9))),
            task("4", due: Due(day: day(12))),
        ], now: at(9, 14), calendar: calendar)
        #expect(plan.overdue == 1)
        #expect(plan.badges == [at(10, 0): 3, at(13, 0): 4])
    }

    @Test func badgeMovesAtDueTimesAndMidnights() {
        let plan = DuePlan([
            task("1", due: Due(day: day(10), time: at(10, 8)), source: .reminders),
            task("2", due: Due(day: day(10))),
            task("3", due: Due(day: day(10), time: at(10, 8)), source: .reminders),
        ], now: at(9, 14), calendar: calendar)
        #expect(plan.overdue == 0)
        #expect(plan.badges == [at(10, 8): 2, at(11, 0): 3])
    }

    @Test func stopsAtTheSystemsLimit() {
        let tasks = (1...80).map { task("\($0)", due: Due(day: day(10), time: at(10, 0, 0).addingTimeInterval(Double($0) * 60))) }
        let plan = DuePlan(tasks, now: at(9, 14), calendar: calendar)
        #expect(plan.alerts.count == DuePlan.alertLimit)
        #expect(plan.alerts.first?.id.itemID == "1")
        #expect(plan.alerts.count + plan.badges.count <= 64)
    }
}
