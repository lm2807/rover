import Foundation

/// The built-in views. Each only uses dates the sources actually provide.
nonisolated enum TaskView: String, CaseIterable, Identifiable, Codable, Sendable {
    case all, today, upcoming, completed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: "All"
        case .today: "Today"
        case .upcoming: "Upcoming"
        case .completed: "Completed"
        }
    }

    var symbol: String {
        switch self {
        case .all: "tray.full"
        case .today: "sun.max"
        case .upcoming: "calendar"
        case .completed: "checkmark.circle"
        }
    }

    var emptyMessage: String {
        switch self {
        case .all: "Nothing open. Ready for the next thing."
        case .today: "Nothing due today."
        case .upcoming: "Nothing with an upcoming due date."
        case .completed: "Nothing completed in the last two weeks."
        }
    }
}

nonisolated struct TaskSection: Identifiable, Hashable, Sendable {
    var id: String
    var title: String
    var tasks: [DisplayTask]
}

/// Filters, groups and sorts tasks for a view.
nonisolated struct TaskQuery: Sendable {
    var view: TaskView = .all
    var source: SourceKind?
    var search = ""

    /// Whether an item belongs in the open views: still open, sliding away
    /// just after you completed it, or completed but not saved: a completion
    /// that fails (or waits, or needs a choice) comes back so it isn't lost.
    static func isOpen(_ task: DisplayTask, slidingAway: Set<TaskID>) -> Bool {
        guard task.item.isCompleted else { return true }
        if slidingAway.contains(task.id) { return true }
        guard let write = task.write else { return false }
        if case .saving = write.state { return false }
        return true
    }

    func matches(_ task: DisplayTask) -> Bool {
        if let source, task.id.source != source { return false }
        let needle = search.trimmingCharacters(in: .whitespaces)
        guard !needle.isEmpty else { return true }
        let haystack = [task.item.title, task.item.reference, task.item.container, task.item.status]
            .compactMap { $0 }.joined(separator: " ")
        return haystack.localizedStandardContains(needle)
    }

    func sections(_ tasks: [DisplayTask], slidingAway: Set<TaskID>, today: CalendarDay = .today(), now: Date = .now) -> [TaskSection] {
        let tasks = tasks.filter(matches)
        let open = tasks.filter { Self.isOpen($0, slidingAway: slidingAway) }
        switch view {
        case .all:
            return Self.byDue(open, today: today, now: now, includeUndated: true)
        case .today:
            return Self.byDue(open.filter { ($0.item.due?.day).map { $0 <= today } ?? false }, today: today, now: now, includeUndated: false)
        case .upcoming:
            let later = open.filter { ($0.item.due?.day).map { $0 > today } ?? false }
            let byDay = Dictionary(grouping: later) { $0.item.due!.day }
            return byDay.keys.sorted().map { day in
                TaskSection(id: day.iso, title: Self.dayTitle(day, today: today), tasks: Self.sorted(byDay[day]!))
            }
        case .completed:
            let done = tasks.filter { $0.item.isCompleted }.sorted {
                ($0.item.completedAt ?? .distantPast) > ($1.item.completedAt ?? .distantPast)
            }
            return done.isEmpty ? [] : [TaskSection(id: "completed", title: "Last two weeks", tasks: done)]
        }
    }

    func count(_ tasks: [DisplayTask], slidingAway: Set<TaskID>, today: CalendarDay = .today()) -> Int {
        sections(tasks, slidingAway: slidingAway, today: today).reduce(0) { $0 + $1.tasks.count }
    }

    private static func byDue(_ tasks: [DisplayTask], today: CalendarDay, now: Date, includeUndated: Bool) -> [TaskSection] {
        var overdue: [DisplayTask] = [], dueToday: [DisplayTask] = [], later: [DisplayTask] = [], undated: [DisplayTask] = []
        for task in tasks {
            guard let due = task.item.due else { undated.append(task); continue }
            if due.isOverdue(today: today, now: now) { overdue.append(task) } else if due.day == today { dueToday.append(task) } else { later.append(task) }
        }
        var sections: [TaskSection] = []
        if !overdue.isEmpty { sections.append(TaskSection(id: "overdue", title: "Overdue", tasks: sorted(overdue))) }
        if !dueToday.isEmpty { sections.append(TaskSection(id: "today", title: "Today", tasks: sorted(dueToday))) }
        if !later.isEmpty { sections.append(TaskSection(id: "later", title: "Upcoming", tasks: sorted(later))) }
        if includeUndated, !undated.isEmpty { sections.append(TaskSection(id: "undated", title: "No due date", tasks: sorted(undated))) }
        return sections
    }

    /// Earliest due first, then most recently changed in its source.
    static func sorted(_ tasks: [DisplayTask]) -> [DisplayTask] {
        tasks.sorted { a, b in
            switch (a.item.due, b.item.due) {
            case let (x?, y?) where x != y: return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                let (x, y) = (a.item.sourceUpdatedAt ?? .distantPast, b.item.sourceUpdatedAt ?? .distantPast)
                return x != y ? x > y : a.item.title.localizedStandardCompare(b.item.title) == .orderedAscending
            }
        }
    }

    static func dayTitle(_ day: CalendarDay, today: CalendarDay) -> String {
        if day == today { return "Today" }
        if day == today.adding(days: 1) { return "Tomorrow" }
        let date = day.date()
        if day < today.adding(days: 7) { return date.formatted(.dateTime.weekday(.wide)) }
        if day.year == today.year { return date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }
        return date.formatted(.dateTime.month(.abbreviated).day().year())
    }
}
