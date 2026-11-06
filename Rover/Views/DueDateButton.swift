import SwiftUI

/// The quick due date button in a task's details: one click opens common
/// choices (Today, Tomorrow, This Weekend, Next Week) and a calendar for any
/// other day. Saves straight to the source, like any other edit.
struct DueDateButton: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.textScale) private var scale
    let task: DisplayTask
    @State private var open = false
    @State private var custom = Date.now

    var body: some View {
        let item = task.item
        let support = item.capabilities.editDue
        Button {
            custom = item.due.map { $0.time ?? $0.day.date() } ?? .now
            open = true
        } label: {
            Label(item.due.map { "Due " + DueLabel.text(for: $0, today: .today(), overdue: false) } ?? "Set Due Date",
                  systemImage: "calendar")
        }
        .disabled(!support.isSupported)
        .help(support.reason ?? "Change when it's due in \(task.id.source.name)")
        .popover(isPresented: $open, arrowEdge: .bottom) { picker(item) }
        .task {
            guard LaunchOptions.sheet == "due" else { return }
            try? await Task.sleep(for: .milliseconds(600))
            open = true
        }
    }

    private func picker(_ item: TaskItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(DueShortcut.options(today: .today()), id: \.title) { option in
                Button {
                    set(option.day, item)
                } label: {
                    HStack {
                        Text(option.title)
                        Spacer(minLength: 16)
                        Text(option.day.date().formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .disabled(item.due?.day == option.day)
            }
            Divider()
            DatePicker("Due date", selection: $custom, displayedComponents: .date)
                .datePickerStyle(.graphical)
                .labelsHidden()
                .frame(maxWidth: .infinity)
            HStack {
                if item.due != nil {
                    Button("No Due Date") { apply(.clear, item) }
                }
                Spacer()
                Button("Set \(custom.formatted(.dateTime.month(.abbreviated).day()))") { set(CalendarDay(custom), item) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(item.due?.day == CalendarDay(custom))
            }
        }
        .buttonStyle(.scaled)
        .scaledFont(.callout)
        .padding(14)
        .frame(width: (260 * TextScale.widthFactor(scale)).rounded())
        .environment(\.textScale, scale)
    }

    /// A new day, keeping the time of day a reminder already had.
    private func set(_ day: CalendarDay, _ item: TaskItem) {
        var time: Date?
        if item.capabilities.dueTime, let old = item.due?.time {
            var parts = day.components
            let clock = Calendar.current.dateComponents([.hour, .minute], from: old)
            parts.hour = clock.hour
            parts.minute = clock.minute
            time = Calendar.current.date(from: parts)
        }
        apply(.set(Due(day: day, time: time)), item)
    }

    private func apply(_ change: TaskChange.DueChange, _ item: TaskItem) {
        open = false
        guard change.value != item.due else { return }
        store.edit(task.id, due: change)
    }
}

/// The quick choices, worked out from today.
nonisolated enum DueShortcut {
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
