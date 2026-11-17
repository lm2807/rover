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

            if compact && (notes != nil || task.id.source == .jira) {
                // Beside the details when the row is wide enough, below them when it isn't. Decided
                // during layout (not by measuring first), so opening a row doesn't lay it out twice.
                SideBySide(minWidth: 560 * scale, leadingWidth: 300 * scale, spacing: (24 * scale).rounded(), stackSpacing: 8) {
                    summary(item)
                    VStack(alignment: .leading, spacing: 14) {
                        if let notes { NotesView(source: task.id.source, markdown: notes, compact: true) }
                        if task.id.source == .jira { CommentsView(task: task, compact: true) }
                    }
                }
            } else {
                summary(item)
                if !compact, let notes {
                    Divider()
                    NotesView(source: task.id.source, markdown: notes, compact: false)
                }
                if !compact, task.id.source == .jira {
                    Divider()
                    CommentsView(task: task, compact: false)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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
                if let container = item.container { row(source == .slack ? "Channel" : source.containerNoun.capitalized, container) }
                row("Due", item.due.map { DueLabel.text(for: $0, today: .today(), overdue: false) } ?? "None")
                if let updated = item.sourceUpdatedAt {
                    // Slack tasks are reminders: they change in Reminders, not in Slack.
                    row("Changed", "\(updated.formatted(.relative(presentation: .named))) in \(source == .slack ? "Reminders" : source.name)")
                }
            }
            .scaledFont(compact ? .caption : .callout)

            if source == .slack {
                Text("A Slack task, kept in the Slack list in Reminders. Changes are saved there; the message in Slack doesn't change.")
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
            if let message = store.messageURL(for: item) {
                Button("Open Message", systemImage: "text.bubble") { openURL(message) }
                    .help("Open the Slack message this task links to")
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

/// Two views side by side (the first at a fixed width, at most half) when the
/// space allows, or stacked when it doesn't.
private struct SideBySide: Layout {
    var minWidth: CGFloat
    var leadingWidth: CGFloat
    var spacing: CGFloat
    var stackSpacing: CGFloat

    private func columns(_ width: CGFloat) -> (CGFloat, CGFloat)? {
        guard width >= minWidth else { return nil }
        let leading = min(leadingWidth, width * 0.5)
        return (leading, width - leading - spacing)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? minWidth
        if let (leading, trailing) = columns(width) {
            let height = max(subviews[0].sizeThatFits(.init(width: leading, height: nil)).height,
                             subviews[1].sizeThatFits(.init(width: trailing, height: nil)).height)
            return CGSize(width: width, height: height)
        }
        let first = subviews[0].sizeThatFits(.init(width: width, height: nil)).height
        let second = subviews[1].sizeThatFits(.init(width: width, height: nil)).height
        return CGSize(width: width, height: first + (second > 0 ? stackSpacing + second : 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        if let (leading, trailing) = columns(bounds.width) {
            subviews[0].place(at: bounds.origin, proposal: .init(width: leading, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX + leading + spacing, y: bounds.minY), proposal: .init(width: trailing, height: nil))
        } else {
            let first = subviews[0].sizeThatFits(.init(width: bounds.width, height: nil)).height
            subviews[0].place(at: bounds.origin, proposal: .init(width: bounds.width, height: nil))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + first + stackSpacing), proposal: .init(width: bounds.width, height: nil))
        }
    }
}
