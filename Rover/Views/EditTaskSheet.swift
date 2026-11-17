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
    @State private var assignee: Person?
    @State private var assigneeTouched = false
    @State private var me: Person?
    @State private var statusChoices: [StatusChoice] = []
    @State private var blockedStatuses: [String] = []
    @State private var statusID: String?
    @State private var statusMessage: String?
    @State private var loadingStatuses = false

    private var task: DisplayTask? { store.task(id) }
    private var caps: Capabilities { capabilities ?? task?.item.capabilities ?? .all }
    private var kindName: String { id.source == .jira ? "Issue" : id.source == .slack ? "Slack Task" : "Reminder" }

    var body: some View {
        layout.task { await load(task) }
    }

    #if os(macOS)
    private var layout: some View {
        let task = task
        let source = id.source
        return VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 8) {
                SourceBadge(source: source)
                Text("Edit \(kindName)")
                    .scaledFont(.headline)
                Spacer()
                if capabilities == nil { ProgressView().controlSize(.small) }
            }
            Label(saveTarget(task?.item), systemImage: "arrow.up.circle")
                .scaledFont(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Form {
                fields
            }
            .formStyle(.grouped)
            .frame(minHeight: (task?.item.assignees == nil ? 220 : 430) + (source == .jira ? 90 : 0))

            notes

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
    }
    #else
    private var layout: some View {
        NavigationStack {
            Form {
                fields
                Section {
                    notes
                } footer: {
                    Text(saveTarget(task?.item))
                }
            }
            .navigationTitle("Edit \(kindName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", role: .cancel) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(task) }
                        .disabled(task == nil || title.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                if capabilities == nil { ToolbarItem(placement: .principal) { ProgressView() } }
            }
        }
    }
    #endif

    @ViewBuilder
    private var fields: some View {
        let task = task
        let source = id.source
        let caps = caps
        if source == .jira { statusSection(task?.item) }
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
        if let original = task?.item.assignees {
            AssigneeField(source: source, original: original, selection: $assignee, touched: $assigneeTouched,
                          me: me, support: caps.editAssignee) { query in
                guard let task, let connector = store.connector(for: source) else { return [] }
                return try await connector.people(matching: query, for: task.item)
            }
        }
    }

    @ViewBuilder
    private var notes: some View {
        if leavesJiraFilter {
            Label("Your Jira filter shows issues assigned to you, so this one will leave Rover once Jira saves it.",
                  systemImage: "info.circle")
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }

        if let checkError {
            Label(checkError, systemImage: "exclamationmark.triangle")
                .scaledFont(.caption)
                .foregroundStyle(Theme.warning)
                .fixedSize(horizontal: false, vertical: true)
        }

    }

    @ViewBuilder
    private func statusSection(_ item: TaskItem?) -> some View {
        Section {
            Picker("Status", selection: $statusID) {
                Text(item?.status ?? "Current status").tag(String?.none)
                if !statusChoices.isEmpty { Divider() }
                ForEach(statusChoices) { Text($0.label).tag(Optional($0.id)) }
            }
            .disabled(statusChoices.isEmpty)
            if loadingStatuses {
                Text("Asking Jira where it can go…").scaledFont(.caption).foregroundStyle(.secondary)
            } else if statusChoices.isEmpty && statusMessage == nil {
                Text("Jira doesn't offer you any status changes for this issue right now.")
                    .scaledFont(.caption).foregroundStyle(.secondary)
            }
            if !blockedStatuses.isEmpty {
                Text("Not offered here because Jira needs fields Rover can't fill: \(ListFormatter.localizedString(byJoining: blockedStatuses)). Use Open in Jira for those.")
                    .scaledFont(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let statusMessage {
                Text(statusMessage).scaledFont(.caption).foregroundStyle(Theme.warning).fixedSize(horizontal: false, vertical: true)
            }
        } footer: {
            Text("The moves your project's workflow allows from \(item?.status ?? "here"), as Jira lists them.")
                .scaledFont(.caption).foregroundStyle(.secondary)
        }
    }

    private var leavesJiraFilter: Bool {
        guard id.source == .jira, assigneeTouched, assignee?.id != me?.id,
              let jira = store.connector(for: .jira) as? JiraConnector else { return false }
        return jira.filter.localizedCaseInsensitiveContains("currentUser()")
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
        if let assignees = task.item.assignees, assignees.count == 1 { assignee = assignees.first }
        if task.item.assignees != nil { me = await store.connector(for: id.source)?.currentPerson() }
        if id.source == .jira, let connector = store.connector(for: id.source) {
            loadingStatuses = true
            do {
                (statusChoices, blockedStatuses) = try await connector.statusChoices(for: task.base)
            } catch {
                statusMessage = "Couldn't ask Jira about statuses. \(SourceError.from(error, source: id.source).localizedDescription)"
            }
            loadingStatuses = false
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
        if caps.editAssignee.isSupported, assigneeTouched, let original = task.item.assignees,
           (assignee.map { [$0.id] } ?? []) != original.map(\.id) {
            change.assignee = assignee.map { .set($0) } ?? .clear
        }
        if let statusID, let choice = statusChoices.first(where: { $0.id == statusID }) { change.transition = choice }
        if !change.isEmpty { store.perform(change, on: id) }
        dismiss()
    }
}
