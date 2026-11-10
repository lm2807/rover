import Foundation

/// A calendar day with no time zone attached, the way Jira and Slack store due
/// dates ("2026-11-10"). Kept separate from `Date` so a due date never slides a
/// day when the Mac changes time zones.
nonisolated struct CalendarDay: Codable, Hashable, Sendable, Comparable {
    var year: Int
    var month: Int
    var day: Int

    init(year: Int, month: Int, day: Int) {
        self.year = year
        self.month = month
        self.day = day
    }

    init(_ date: Date, calendar: Calendar = .current) {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        self.init(year: parts.year!, month: parts.month!, day: parts.day!)
    }

    /// Parses "yyyy-MM-dd" (anything after the day, like a time, is ignored).
    init?(iso: String) {
        let parts = iso.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        self.init(year: parts[0], month: parts[1], day: parts[2])
    }

    var iso: String { String(format: "%04d-%02d-%02d", year, month, day) }

    var components: DateComponents { DateComponents(year: year, month: month, day: day) }

    /// The start of this day in the current time zone.
    func date(calendar: Calendar = .current) -> Date {
        calendar.date(from: components) ?? .distantFuture
    }

    static func today(calendar: Calendar = .current, now: Date = .now) -> CalendarDay {
        CalendarDay(now, calendar: calendar)
    }

    func adding(days: Int, calendar: Calendar = .current) -> CalendarDay {
        CalendarDay(calendar.date(byAdding: .day, value: days, to: date(calendar: calendar))!, calendar: calendar)
    }

    static func < (a: CalendarDay, b: CalendarDay) -> Bool {
        (a.year, a.month, a.day) < (b.year, b.month, b.day)
    }
}

/// When a task is due: always a day, plus a time when the source has one.
nonisolated struct Due: Codable, Hashable, Sendable, Comparable {
    var day: CalendarDay
    /// The exact moment, for sources that keep a time (Reminders).
    var time: Date?

    init(day: CalendarDay, time: Date? = nil) {
        self.day = day
        self.time = time
    }

    var sortDate: Date { time ?? day.date() }

    /// Past due: an earlier day, or today once its time has passed.
    func isOverdue(today: CalendarDay = .today(), now: Date = .now) -> Bool {
        day < today || (day == today && time.map { $0 <= now } ?? false)
    }

    static func < (a: Due, b: Due) -> Bool { a.sortDate < b.sortDate }
}
