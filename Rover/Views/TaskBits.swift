import SwiftUI

/// "Jira", "Slack", "Reminders" with its symbol, so the source never depends on color alone.
struct SourceBadge: View {
    let source: SourceKind
    var compact = false

    var body: some View {
        Label {
            Text(source.name)
        } icon: {
            Image(systemName: source.symbol)
        }
        .labelStyle(BadgeLabelStyle())
        .scaledFont(.caption2, weight: .semibold)
        .foregroundStyle(Theme.color(for: source))
        .padding(.horizontal, 5)
        .padding(.vertical, 1.5)
        .background(Theme.color(for: source).opacity(0.12), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("From \(source.fullName)")
    }

    private struct BadgeLabelStyle: LabelStyle {
        func makeBody(configuration: Configuration) -> some View {
            HStack(spacing: 3) {
                configuration.icon.imageScale(.small)
                configuration.title
            }
        }
    }
}

/// Due date in words, flagged when overdue.
struct DueLabel: View {
    let due: Due
    var isCompleted = false

    var body: some View {
        let today = CalendarDay.today()
        let overdue = !isCompleted && due.isOverdue(today: today)
        Label {
            Text(Self.text(for: due, today: today, overdue: overdue))
        } icon: {
            Image(systemName: overdue ? "exclamationmark.circle" : "calendar")
        }
        .labelStyle(.titleAndIcon)
        .imageScale(.small)
        .foregroundStyle(overdue ? Theme.overdue : due.day == today && !isCompleted ? Theme.signal : .secondary)
        .accessibilityLabel(overdue ? "Overdue, was due \(Self.text(for: due, today: today, overdue: false))" : "Due \(Self.text(for: due, today: today, overdue: false))")
    }

    static func text(for due: Due, today: CalendarDay, overdue: Bool) -> String {
        var text = TaskQuery.dayTitle(due.day, today: today)
        if due.day < today {
            text = due.day.year == today.year
                ? due.day.date().formatted(.dateTime.month(.abbreviated).day())
                : due.day.date().formatted(.dateTime.month(.abbreviated).day().year())
        }
        if let time = due.time { text += " " + time.formatted(date: .omitted, time: .shortened) }
        return overdue ? "Overdue · \(text)" : text
    }
}

/// The round complete/reopen button.
struct CompletionButton: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.textScale) private var scale
    let task: DisplayTask

    var body: some View {
        let done = task.item.isCompleted
        let support = task.item.capabilities.complete
        // Until the source confirms, an asked-for completion looks pending, not done.
        let unconfirmed = task.write?.change.completed != nil
        let symbol = unconfirmed ? (done ? "checkmark.circle" : "circle.dashed") : (done ? "checkmark.circle.fill" : "circle")
        let checking = store.checkingCompletion.contains(task.id)
        Button {
            store.setCompleted(task.id, !done)
        } label: {
            Image(systemName: symbol)
                .scaledFont(size: 17)
                .opacity(checking ? 0 : 1)
                .overlay { if checking { ProgressView().controlSize(.small) } }
                .foregroundStyle(done && !unconfirmed ? Theme.signal : support.isSupported ? Color.secondary : Color.secondary.opacity(0.4))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: (24 * scale).rounded(), height: (24 * scale).rounded())
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(!support.isSupported)
        .help(support.reason ?? (done ? "Reopen in \(task.id.source.name)" : "Mark complete in \(task.id.source.name)"))
        .accessibilityLabel(unconfirmed ? (done ? "Completing, not saved yet" : "Reopening, not saved yet") : done ? "Reopen" : "Mark complete")
        .accessibilityHint(support.reason ?? "Changes it in \(task.id.source.fullName)")
    }
}

/// Saving / not saved / conflict / changed elsewhere, in words with an icon.
struct SyncStateView: View {
    @Environment(TaskStore.self) private var store
    @Environment(\.openURL) private var openURL
    let task: DisplayTask

    var body: some View {
        let source = task.id.source.name
        if let write = task.write {
            switch write.state {
            case .saving:
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Saving to \(source)…")
                }
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
                .accessibilityElement(children: .combine)
            case .waiting(let message):
                stateBox(icon: "clock", tint: .secondary, title: "Not saved yet", message: message) {
                    Button("Retry") { store.retry(task.id) }
                    Button("Discard") { store.discard(task.id) }
                }
            case .failed(let message):
                stateBox(icon: "exclamationmark.triangle.fill", tint: Theme.overdue, title: "Not saved to \(source)", message: message) {
                    Button("Retry") { store.retry(task.id) }
                    Button("Discard") { store.discard(task.id) }
                }
            case .conflict(let remote, _):
                stateBox(icon: "arrow.triangle.branch", tint: Theme.warning, title: "Changed in \(source) too",
                         message: "\(source) now says “\(remote.title)”\(remote.isCompleted != task.base.isCompleted ? (remote.isCompleted ? " (completed)" : " (open)") : ""). Keep your version or use \(source)'s?") {
                    Button("Keep Mine") { store.keepMine(task.id) }
                    Button("Use \(source)'s") { store.useTheirs(task.id) }
                }
            case .needsChoice(let choices):
                let unavailable = store.completionNotes[task.id] ?? []
                let from = task.base.status.map { "From “\($0)”, \(source)" } ?? source
                stateBox(icon: "arrow.triangle.turn.up.right.circle", tint: Theme.signal, title: "Choose how to finish",
                         message: (choices.count == 1 ? "\(from) offers one way to finish." : "\(from) offers these ways to finish.")
                            + (unavailable.isEmpty ? "" : " Not available in Rover: \(ListFormatter.localizedString(byJoining: unavailable)), so use Open in \(source) for that.")) {
                    if choices.count <= 4 {
                        // A few ways (Done, Won't Do…): one click each.
                        ForEach(choices, id: \.self) { choice in
                            Button(choice.label) { store.choose(choice, for: task.id) }
                        }
                    } else {
                        // Many: one menu, grouped by transition so "Mark as canceled → Canceled" reads once.
                        Menu("Choose…") {
                            ForEach(Self.groups(choices), id: \.title) { group in
                                Section(group.title) {
                                    ForEach(group.choices, id: \.self) { choice in
                                        Button(group.choices.count > 1 ? Self.resolution(of: choice) : choice.label) {
                                            store.choose(choice, for: task.id)
                                        }
                                    }
                                }
                            }
                        }
                        .fixedSize()
                    }
                    if !unavailable.isEmpty, let url = task.item.openURL {
                        Button("Open in \(source)") { openURL(url) }
                    }
                    Button("Cancel") { store.discard(task.id) }
                }
            }
        } else if task.changedElsewhere {
            Label("Updated in \(source)", systemImage: "arrow.down.circle")
                .scaledFont(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// Choices grouped by their transition ("Mark as canceled → Canceled"), resolutions inside.
    static func groups(_ choices: [CompletionChoice]) -> [(title: String, choices: [CompletionChoice])] {
        var order: [String] = []
        var groups: [String: [CompletionChoice]] = [:]
        for choice in choices {
            let title = choice.label.components(separatedBy: " · ").first ?? choice.label
            if groups[title] == nil { order.append(title) }
            groups[title, default: []].append(choice)
        }
        return order.map { ($0, groups[$0] ?? []) }
    }

    static func resolution(of choice: CompletionChoice) -> String {
        let parts = choice.label.components(separatedBy: " · ")
        return parts.count > 1 ? parts.dropFirst().joined(separator: " · ") : choice.label
    }

    private func stateBox<Actions: View>(icon: String, tint: Color, title: String, message: String,
                                         @ViewBuilder actions: () -> Actions) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(title).fontWeight(.semibold)
            } icon: {
                Image(systemName: icon).foregroundStyle(tint)
            }
            Text(message)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            FlowLayout(spacing: 6, lineSpacing: 6) { actions() }
                .buttonStyle(.scaled)
        }
        .scaledFont(.caption)
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.08), in: .rect(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(tint.opacity(0.25)))
    }
}
