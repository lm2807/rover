import SwiftUI

/// The quick due date button in a task's details: one click opens common
/// choices (Today, Tomorrow, This Weekend, Next Week), a calendar for any
/// other day and, where the source keeps one, a time (and In 1 Hour, In 3 Hours). Saves straight to the
/// source, like any other edit.
struct DueDateButton: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.textScale) private var scale
    let task: DisplayTask
    @State private var open = false

    var body: some View {
        let item = task.item
        let support = item.capabilities.editDue
        Button {
            open = true
        } label: {
            Label(item.due.map { "Due " + DueLabel.text(for: $0, today: .today(), overdue: false) } ?? "Set Due Date",
                  systemImage: "calendar")
        }
        .disabled(!support.isSupported)
        .help(support.reason ?? "Change when it's due in \(task.id.source.name)")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            DuePicker(item: item) { change in
                open = false
                guard change.value != item.due else { return }
                store.edit(task.id, due: change)
            }
            .environment(\.textScale, scale)
        }
        .task {
            guard LaunchOptions.sheet == "due" else { return }
            try? await Task.sleep(for: .milliseconds(600))
            open = true
        }
    }
}

/// The popover's contents. Its own view, holding its own state: the popover doesn't
/// redraw for changes to state its parent never reads.
private struct DuePicker: View {
    @Environment(\.textScale) private var scale
    let item: TaskItem
    let apply: (TaskChange.DueChange) -> Void
    /// The day picked in the calendar.
    @State private var custom: Date
    /// Whether it's due at a time, and which (for sources that keep one).
    @State private var timed: Bool
    @State private var clock: Date

    init(item: TaskItem, apply: @escaping (TaskChange.DueChange) -> Void) {
        self.item = item
        self.apply = apply
        _custom = State(initialValue: item.due.map { $0.time ?? $0.day.date() } ?? .now)
        _timed = State(initialValue: item.capabilities.dueTime && item.due?.time != nil)
        // Without a time yet, the next whole hour.
        let nextHour = Calendar.current.nextDate(after: .now, matching: DateComponents(minute: 0), matchingPolicy: .nextTime)
        _clock = State(initialValue: item.due?.time ?? nextHour ?? .now)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if item.capabilities.dueTime {
                ForEach(DueShortcut.laterToday, id: \.self) { hours in
                    let at = DueShortcut.in(hours: hours)
                    choice(hours == 1 ? "In 1 Hour" : "In \(hours) Hours",
                           detail: at.formatted(Calendar.current.isDateInToday(at) ? .dateTime.hour().minute() : .dateTime.weekday(.abbreviated).hour().minute()),
                           Due(day: CalendarDay(at), time: at))
                }
            }
            ForEach(DueShortcut.options(today: .today()), id: \.title) { option in
                choice(option.title, detail: option.day.date().formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()), due(option.day))
            }
            Divider()
            DatePicker("Due date", selection: $custom, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            if item.capabilities.dueTime {
                HStack {
                    Toggle("At a time", isOn: $timed)
                    Spacer()
                    DatePicker("Time", selection: $clock, displayedComponents: .hourAndMinute)
                        .labelsHidden()
                        .disabled(!timed)
                    // Round times in one click, rather than stepping the hour and minutes.
                    Menu {
                        ForEach(DueShortcut.halfHours(on: custom), id: \.self) { time in
                            Button(time.formatted(.dateTime.hour().minute())) {
                                clock = time
                                timed = true
                            }
                        }
                    } label: {
                        Label("Choose a Time", systemImage: "clock")
                    }
                    .labelStyle(.iconOnly)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .help("Choose a time on the hour or half hour")
                }
            }
            HStack {
                if item.due != nil {
                    Button("No Due Date") { apply(.clear) }
                }
                Spacer()
                let chosen = due(CalendarDay(custom))
                Button("Set \(chosen.time.map { $0.formatted(.dateTime.month(.abbreviated).day().hour().minute()) } ?? custom.formatted(.dateTime.month(.abbreviated).day()))") {
                    apply(.set(chosen))
                }
                .keyboardShortcut(.defaultAction)
                .disabled(Self.same(item.due, chosen))
            }
        }
        .buttonStyle(.scaled)
        .scaledFont(.callout)
        .padding(14)
        .frame(width: (280 * TextScale.widthFactor(scale)).rounded())
    }

    private func choice(_ title: String, detail: String, _ due: Due) -> some View {
        Button {
            apply(.set(due))
        } label: {
            HStack {
                Text(title)
                Spacer(minLength: 16)
                Text(detail).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
        }
        .disabled(Self.same(item.due, due))
    }

    /// A day, at the time chosen below the calendar (at first, the time it already had).
    private func due(_ day: CalendarDay) -> Due {
        guard item.capabilities.dueTime, timed else { return Due(day: day) }
        var parts = day.components
        let time = Calendar.current.dateComponents([.hour, .minute], from: clock)
        parts.hour = time.hour
        parts.minute = time.minute
        return Due(day: day, time: Calendar.current.date(from: parts))
    }

    /// The same day and time, to the minute (a reminder's time can carry seconds the picker doesn't show).
    static func same(_ old: Due?, _ new: Due) -> Bool {
        guard let old, old.day == new.day else { return false }
        switch (old.time, new.time) {
        case (nil, nil): return true
        case let (a?, b?): return Calendar.current.isDate(a, equalTo: b, toGranularity: .minute)
        default: return false
        }
    }
}

/// The quick choices, worked out from today.
nonisolated enum DueShortcut {
    /// In 1 Hour and In 3 Hours, like the Slack shortcut, for sources that keep a time.
    static let laterToday = [1, 3]

    /// `hours` from now, to the minute.
    static func `in`(hours: Int, from now: Date = .now) -> Date {
        Date(timeIntervalSinceReferenceDate: ((now.timeIntervalSinceReferenceDate + Double(hours) * 3600) / 60).rounded() * 60)
    }

    /// The time menu: every half hour from 7 AM to 10 PM on `day`.
    static func halfHours(on day: Date, calendar: Calendar = .current) -> [Date] {
        let start = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: day) ?? day
        return (0...30).compactMap { calendar.date(byAdding: .minute, value: $0 * 30, to: start) }
    }

    struct Option: Hashable {
        var title: String
        var day: CalendarDay
    }

    static func options(today: CalendarDay, calendar: Calendar = .current) -> [Option] {
        let weekday = calendar.component(.weekday, from: today.date(calendar: calendar)) // 1 = Sunday … 7 = Saturday
        var options = [Option(title: "Today", day: today), Option(title: "Tomorrow", day: today.adding(days: 1, calendar: calendar))]
        // Saturday, unless it's already the weekend (or Saturday is tomorrow, which Tomorrow covers).
        let toSaturday = (7 - weekday + 7) % 7
        if toSaturday > 1 && weekday != 1 {
            options.append(Option(title: "This Weekend", day: today.adding(days: toSaturday, calendar: calendar)))
        }
        // The coming Monday (a week from today when today is Monday).
        let toMonday = (2 - weekday + 7) % 7
        options.append(Option(title: "Next Week", day: today.adding(days: toMonday == 0 ? 7 : toMonday, calendar: calendar)))
        return options.filter { option in options.first { $0.day == option.day } == option }
    }
}
