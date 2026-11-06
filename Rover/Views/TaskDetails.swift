import SwiftUI

/// Secondary details and actions for a task: inline under the selected row in
/// the portrait panel (`compact`), or in the detail pane when horizontal.
struct TaskDetails: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    let task: DisplayTask
    var compact = false

    var body: some View {
        let item = task.item
        let source = task.id.source
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            if !compact {
                SourceBadge(source: source)
                Text(item.title)
                    .strikethrough(task.isConfirmedDone, color: .secondary)
                    .scaledFont(.title3, weight: .semibold)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if task.write != nil || task.changedElsewhere { SyncStateView(task: task) }
            }

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                if let reference = item.reference { row("Issue", reference) }
                if let status = item.status { row("Status", status) }
                if let container = item.container { row(source.containerNoun.capitalized, container) }
                row("Due", item.due.map { DueLabel.text(for: $0, today: .today(), overdue: false) } ?? "None")
                if let updated = item.sourceUpdatedAt {
                    row("Changed", "\(updated.formatted(.relative(presentation: .named))) in \(source.name)")
                }
            }
            .scaledFont(compact ? .caption : .callout)

            if source == .slack {
                Text("A Slack List item. Changes are saved to the List in Slack.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            actions(item)
        }
        .onAppear { store.markSeen(task.id) }
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A completion that hasn't saved yet can be called off rather than "reopened".
    private func completeTitle(_ item: TaskItem) -> String {
        if let pending = task.write?.change.completed { return pending ? "Cancel Completing" : "Cancel Reopening" }
        return item.isCompleted ? "Reopen" : "Complete"
    }

    @ViewBuilder
    private func actions(_ item: TaskItem) -> some View {
        let source = task.id.source.name
        let complete = item.capabilities.complete
        FlowLayout(spacing: 6, lineSpacing: 6) {
            Button(completeTitle(item), systemImage: item.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                store.setCompleted(task.id, !item.isCompleted)
            }
            .disabled(!complete.isSupported)
            .help(complete.reason ?? "")

            Button("Edit…", systemImage: "pencil") { ui.editing = task.id }

            if let url = item.openURL {
                Button("Open in \(source)", systemImage: "arrow.up.forward.app") { openURL(url) }
            }
            if let message = item.messageURL {
                Button("Open Message", systemImage: "text.bubble") { openURL(message) }
                    .help("Open the Slack message this item links to")
            }
        }
        .scaledFont(compact ? .callout : .body)
        .buttonStyle(.scaled)

        if let reason = complete.reason {
            Label(reason, systemImage: "info.circle")
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
