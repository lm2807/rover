import SwiftUI

/// Secondary details and actions for a task: inline under the selected row in
/// the portrait panel (`compact`), or in the detail pane when horizontal.
struct TaskDetails: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    let task: DisplayTask
    var compact = false

    @Environment(\.textScale) private var scale
    @State private var width: CGFloat = 0

    var body: some View {
        let item = task.item
        // Jira issues always get the space, so an empty description reads as empty rather than missing.
        let notes = item.notes ?? (task.id.source == .jira ? "" : nil)
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            if !compact {
                SourceBadge(source: task.id.source)
                Text(item.title)
                    .strikethrough(task.isConfirmedDone, color: .secondary)
                    .scaledFont(.title3, weight: .semibold)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if task.write != nil || task.changedElsewhere { SyncStateView(task: task) }
            }

            if compact, let notes, width >= 560 * scale {
                // The expanded row is wide: the description fills the space beside the details.
                HStack(alignment: .top, spacing: (24 * scale).rounded()) {
                    summary(item)
                        .frame(width: min(300 * scale, width * 0.5), alignment: .leading)
                    VStack(alignment: .leading, spacing: 14) {
                        NotesView(source: task.id.source, markdown: notes, compact: true)
                        if task.id.source == .jira { CommentsView(task: task, compact: true) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                summary(item)
                if let notes {
                    if !compact { Divider() }
                    NotesView(source: task.id.source, markdown: notes, compact: compact)
                }
                if task.id.source == .jira {
                    if !compact { Divider() }
                    CommentsView(task: task, compact: compact)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .onAppear { store.markSeen(task.id) }
    }

    /// Status, place, due date and the actions.
    @ViewBuilder
    private func summary(_ item: TaskItem) -> some View {
        let source = task.id.source
        VStack(alignment: .leading, spacing: compact ? 8 : 14) {
            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 10, verticalSpacing: 5) {
                if let reference = item.reference { row("Issue", reference) }
                if let type = item.itemType { row("Type", type) }
                if let status = item.status { row("Status", status) }
                if let assignees = item.assignees {
                    row("Assignee", assignees.isEmpty ? "Unassigned" : ListFormatter.localizedString(byJoining: assignees.map(\.name)))
                }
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
    }

    private func row(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private func actions(_ item: TaskItem) -> some View {
        let source = task.id.source.name
        let complete = item.capabilities.complete
        // Completing is the circle (or Space, ⌘K); this spot is for the due date.
        FlowLayout(spacing: 6, lineSpacing: 6) {
            DueDateButton(task: task)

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

/// A Jira description or a reminder's notes. Read-only: edit them in the source.
struct NotesView: View {
    let source: SourceKind
    let markdown: String
    var compact: Bool
    @State private var showsAll = false

    private var isLong: Bool {
        markdown.count > 600 || markdown.reduce(0) { $1 == "\n" ? $0 + 1 : $0 } > 9
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(source == .jira ? "Description" : "Notes")
                .scaledFont(.caption, weight: .semibold)
                .foregroundStyle(.secondary)
            if markdown.isEmpty {
                Text("No description in Jira. Service desk requests often keep their details in the request form; open the issue in Jira to see them.")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                text
            }
            if compact && isLong {
                Button(showsAll ? "Show Less" : "Show More") { showsAll.toggle() }
                    .buttonStyle(.plain)
                    .underline()
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var text: some View {
        Text(Self.attributed(markdown))
            .scaledFont(compact ? .callout : .body)
            .tint(.primary)
            .lineLimit(compact && !showsAll ? 10 : nil)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
    }

    nonisolated static func attributed(_ markdown: String) -> AttributedString {
        var text = (try? AttributedString(markdown: markdown, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(markdown)
        let links = text.runs.filter { $0.link != nil }.map(\.range)
        for range in links { text[range].underlineStyle = .single }
        return text
    }
}
