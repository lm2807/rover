import AppIntents
import SwiftUI
import WidgetKit

nonisolated struct TasksEntry: TimelineEntry {
    var date: Date
    var due: DueTasks
}

/// Shows the newest tasks the app or widget has, then asks the sources for fresh ones.
struct TasksProvider: TimelineProvider {
    func placeholder(in context: Context) -> TasksEntry {
        TasksEntry(date: .now, due: DueTasks(items: Self.samples, cache: WidgetCache(), connected: true))
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (TasksEntry) -> Void) {
        if context.isPreview { return completion(placeholder(in: context)) }
        Task { @MainActor in completion(Self.entry(fresh: nil)) }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<TasksEntry>) -> Void) {
        Task { @MainActor in
            let fresh = await WidgetStore.fetch()
            let entry = Self.entry(fresh: fresh)
            // Again in half an hour, and just after midnight, when "today" changes.
            let midnight = Calendar.current.startOfDay(for: .now.addingTimeInterval(86_400)).addingTimeInterval(60)
            let next = min(Date.now.addingTimeInterval(30 * 60), midnight)
            completion(Timeline(entries: [entry], policy: .after(next)))
        }
    }

    @MainActor
    static func entry(fresh: [TaskItem]?) -> TasksEntry {
        let cache = WidgetStore.load()
        let connected = RoverServices.connectors().contains { $0.connection.isConnected }
        return TasksEntry(date: .now, due: DueTasks(items: fresh ?? WidgetStore.items(cache), cache: cache, connected: connected))
    }

    static let samples: [TaskItem] = [
        TaskItem(id: TaskID(source: .jira, itemID: "1"), title: "Rotate staging TLS certificates", due: Due(day: .today()),
                 container: "Platform", reference: "PLAT-412"),
        TaskItem(id: TaskID(source: .reminders, itemID: "2"), title: "Call the dentist", due: Due(day: .today()), container: "Personal"),
        TaskItem(id: TaskID(source: .slack, itemID: "3"), title: "Send the onsite agenda", due: Due(day: .today()), container: "Team to-dos"),
    ]
}

struct TasksWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "RoverTasks", provider: TasksProvider()) { entry in
            TasksWidgetView(entry: entry)
                .containerBackground(for: .widget) { Theme.surface }
        }
        .configurationDisplayName("Due Today")
        .description("Overdue tasks and tasks due today from Jira, Slack Lists and Reminders. Tap the circle to complete one.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryRectangular, .accessoryCircular, .accessoryInline])
    }
}

struct TasksWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: TasksEntry

    private var due: DueTasks { entry.due }

    var body: some View {
        switch family {
        case .accessoryInline:
            Text(due.tasks.isEmpty ? "Nothing due today" : "\(due.tasks.count) due today")
        case .accessoryCircular:
            VStack(spacing: 0) {
                Text("\(due.tasks.count)").font(.title2.bold())
                Text("due").font(.caption2)
            }
            .widgetURL(URL(string: "rover://"))
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 1) {
                Text(due.tasks.isEmpty ? "Nothing due today" : "\(due.tasks.count) due today")
                    .font(.headline)
                ForEach(due.tasks.prefix(2), id: \.id) { task in
                    Text(task.title).font(.caption).lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(URL(string: "rover://"))
        default:
            list
        }
    }

    private var rows: Int {
        switch family {
        case .systemSmall: 3
        case .systemLarge: 8
        default: 4
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: family == .systemSmall ? 6 : 8) {
            HStack(alignment: .firstTextBaseline) {
                Link(destination: URL(string: "rover://")!) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("Due Today").font(.headline)
                        if !due.tasks.isEmpty {
                            Text("\(due.tasks.count)").font(.headline).foregroundStyle(Theme.signal)
                        }
                    }
                }
                Spacer()
                if family != .systemSmall {
                    Link(destination: URL(string: "rover://new")!) {
                        Image(systemName: "plus.circle.fill").font(.title3).foregroundStyle(Theme.signal)
                    }
                    .accessibilityLabel("New task")
                }
            }
            if !due.connected {
                Spacer()
                Text("Open Rover to connect Jira, Slack or Reminders.").font(.caption).foregroundStyle(.secondary)
                Spacer()
            } else if due.tasks.isEmpty {
                Spacer()
                Label("Nothing due today", systemImage: "checkmark.seal").font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ForEach(due.tasks.prefix(rows), id: \.id) { task in
                    row(task)
                }
                Spacer(minLength: 0)
                if due.tasks.count > rows {
                    Text("\(due.tasks.count - rows) more").font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func row(_ task: TaskItem) -> some View {
        let problem = due.problems[task.id.description]
        let overdue = (task.due?.day).map { $0 < .today() } ?? false
        return HStack(alignment: .firstTextBaseline, spacing: 8) {
            Button(intent: CompleteTaskIntent(taskID: task.id.description)) {
                Image(systemName: problem == nil ? "circle" : "exclamationmark.circle")
                    .font(family == .systemSmall ? .body : .title3)
                    .foregroundStyle(problem == nil ? Color.secondary : Theme.warning)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Complete \(task.title)")
            Link(destination: task.id.appURL) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(task.title)
                        .font(family == .systemSmall ? .caption : .subheadline)
                        .lineLimit(family == .systemSmall ? 2 : 1)
                    if family != .systemSmall {
                        HStack(spacing: 4) {
                            Circle().fill(Theme.color(for: task.source)).frame(width: 6, height: 6)
                            Text(problem ?? [task.reference, task.container].compactMap { $0 }.joined(separator: " · "))
                                .lineLimit(1)
                            if overdue && problem == nil {
                                Text("· Overdue").foregroundStyle(Theme.overdue)
                            }
                        }
                        .font(.caption2)
                        .foregroundStyle(problem == nil ? Color.secondary : Theme.warning)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

@main
struct RoverWidgets: WidgetBundle {
    var body: some Widget {
        TasksWidget()
    }
}
