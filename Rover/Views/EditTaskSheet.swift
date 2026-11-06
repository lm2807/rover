import SwiftUI

/// Edits a task's title and due date. Says which source will change, asks
/// that source what it allows, and greys out (with a reason) what it doesn't.
struct EditTaskSheet: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let id: TaskID

    @State private var title = ""
    @State private var hasDue = false
    @State private var dueDate = Date.now
    @State private var hasTime = false
    @State private var capabilities: Capabilities?
    @State private var checkError: String?
    @State private var loaded = false

    var body: some View {
        let task = store.task(id)
        let source = id.source
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                SourceBadge(source: source)
                Text("Edit \(source == .jira ? "Issue" : source == .slack ? "List Item" : "Reminder")")
                    .scaledFont(.headline)
                Spacer()
                if capabilities == nil { ProgressView().controlSize(.small) }
            }
            Label(saveTarget(task?.item), systemImage: "arrow.up.circle")
                .scaledFont(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            let caps = capabilities ?? task?.item.capabilities ?? .all
            Form {
                Section {
                    TextField("Title", text: $title, axis: .vertical)
                        .lineLimit(1...4)
                        .disabled(!caps.editTitle.isSupported)
                    reason(caps.editTitle)
                }
                Section {
                    Toggle("Due date", isOn: $hasDue)
                        .disabled(!caps.editDue.isSupported)
                    if hasDue {
                        DatePicker("Date", selection: $dueDate, displayedComponents: hasTime ? [.date, .hourAndMinute] : .date)
                            .disabled(!caps.editDue.isSupported)
                        if caps.dueTime {
                            Toggle("Time", isOn: $hasTime).disabled(!caps.editDue.isSupported)
                        }
                    }
                    reason(caps.editDue)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .frame(minHeight: 220)

            if let checkError {
                Label(checkError, systemImage: "exclamationmark.triangle")
                    .scaledFont(.caption)
                    .foregroundStyle(Theme.warning)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save to \(source.name)") { save(task) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(task == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .scaledFrame(width: 380)
        .task { await load(task) }
    }

    private func saveTarget(_ item: TaskItem?) -> String {
        guard let item else { return "This task is no longer available." }
        let place = [item.reference, item.container].compactMap { $0 }.joined(separator: " in ")
        return "Saves to \(id.source.fullName)\(place.isEmpty ? "" : " (\(place))"). Rover shows it as saved once \(id.source.name) confirms."
    }

    @ViewBuilder
    private func reason(_ support: Support) -> some View {
        if let reason = support.reason {
            Text(reason).scaledFont(.caption).foregroundStyle(.secondary)
        }
    }

    private func load(_ task: DisplayTask?) async {
        guard let task, !loaded else { return }
        loaded = true
        title = task.item.title
        if let due = task.item.due {
            hasDue = true
            hasTime = due.time != nil
            dueDate = due.time ?? due.day.date()
        }
        do {
            capabilities = try await store.connector(for: id.source)?.editCapabilities(for: task.base) ?? task.item.capabilities
        } catch {
            capabilities = task.item.capabilities
            checkError = "Couldn't check what \(id.source.name) allows (\(SourceError.from(error, source: id.source).localizedDescription)). It will reject anything it doesn't."
        }
    }

    private func save(_ task: DisplayTask?) {
        guard let task else { return }
        let caps = capabilities ?? task.item.capabilities
        let newTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var change = TaskChange()
        if caps.editTitle.isSupported, newTitle != task.item.title { change.title = newTitle }
        if caps.editDue.isSupported {
            let due: Due? = hasDue ? Due(day: CalendarDay(dueDate), time: caps.dueTime && hasTime ? dueDate : nil) : nil
            if due != task.item.due { change.due = due.map { .set($0) } ?? .clear }
        }
        if !change.isEmpty { store.perform(change, on: id) }
        dismiss()
    }
}
