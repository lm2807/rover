import SwiftUI

/// One task in the list: done button, title, then source, reference, place and
/// due date on one line. In the portrait panel the selected row opens up to
/// show the rest (progressive disclosure); the horizontal layout uses the
/// detail pane instead.
struct TaskRow: View {
    @Environment(UIState.self) private var ui
    @Environment(\.textScale) private var scale
    let task: DisplayTask
    var expanded = false

    var body: some View {
        let nudge = (5 * scale).rounded()
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CompletionButton(task: task)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + nudge }
            VStack(alignment: .leading, spacing: 4) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(task.item.title)
                        .strikethrough(task.isConfirmedDone, color: .secondary)
                        .scaledFont(.body)
                        .foregroundStyle(task.isConfirmedDone ? .secondary : .primary)
                        .lineLimit(expanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                    MetadataLine(item: task.item)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
                // Clicking the title of the open task closes it again. Only when expanded,
                // so a click on any other row still just selects it.
                .gesture(TapGesture().onEnded { ui.selection = nil }, including: expanded ? .all : .subviews)
                .accessibilityAction(named: "Collapse") { if expanded { ui.selection = nil } }
                if task.write != nil || task.changedElsewhere {
                    SyncStateView(task: task)
                }
                if expanded {
                    // Opens downward from under the title, and folds back up.
                    TaskDetails(task: task, compact: true)
                        .padding(.top, 4)
                        .transition(.modifier(active: Unroll(shown: 0), identity: Unroll(shown: 1)).combined(with: .opacity))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 5)
        .contentShape(.rect)
        .accessibilityElement(children: .contain)
    }
}

/// "Jira · PLAT-412 · Platform · Overdue · Nov 3", wrapping as needed.
struct MetadataLine: View {
    let item: TaskItem

    var body: some View {
        FlowLayout(spacing: 6, lineSpacing: 3) {
            SourceBadge(source: item.source)
            if let reference = item.reference {
                Text(reference)
                    .scaledFont(.caption, design: .monospaced)
                    .foregroundStyle(.secondary)
            }
            if let container = item.container {
                Text(container)
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let due = item.due {
                DueLabel(due: due, isCompleted: item.isCompleted)
                    .scaledFont(.caption)
            }
            if item.messageURL != nil {
                Image(systemName: "text.bubble")
                    .scaledFont(.caption)
                    .foregroundStyle(.secondary)
                    .help("Linked to a Slack message")
                    .accessibilityLabel("Linked to a Slack message")
            }
        }
    }
}

/// Lays children out left to right, wrapping onto new lines in a narrow window.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews, width: width)
        let height = rows.reduce(0) { $0 + $1.height } + CGFloat(max(rows.count - 1, 0)) * lineSpacing
        let used = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? used, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews, width: bounds.width) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.init(width: bounds.width, height: nil))
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .init(width: min(size.width, bounds.width), height: size.height))
                x += min(size.width, bounds.width) + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.init(width: width, height: nil))
            let itemWidth = min(size.width, width)
            if !current.indices.isEmpty, current.width + spacing + itemWidth > width {
                rows.append(current)
                current = Row()
            }
            current.width += (current.indices.isEmpty ? 0 : spacing) + itemWidth
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// Shows the top `shown` fraction of a view: details unroll downward from under
/// the title and roll back up into it, without ever covering it.
private struct Unroll: ViewModifier {
    var shown: CGFloat

    func body(content: Content) -> some View {
        content.mask(alignment: .top) {
            GeometryReader { proxy in
                Rectangle().frame(height: proxy.size.height * shown)
            }
        }
    }
}
