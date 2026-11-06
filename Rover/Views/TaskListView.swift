import SwiftUI

/// The task list for the current view, source and search. Arrow keys move the
/// selection; Space completes, Return edits.
struct TaskListView: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    @Environment(\.openSettings) private var openSettings
    var expandsSelection: Bool
    /// A selected task you just completed: it stays expanded while it slides away, without the selection highlight.
    @State private var leavingExpanded: TaskID?

    var body: some View {
        @Bindable var ui = ui
        let sections = ui.query.sections(store.tasks, slidingAway: store.slidingAway)
        List(selection: $ui.selection) {
            ForEach(sections) { section in
                Section {
                    ForEach(section.tasks) { task in
                        TaskRow(task: task, expanded: expandsSelection && (ui.selection == task.id || leavingExpanded == task.id))
                            .modifier(SlideAway(since: task.item.isCompleted ? store.slidingSince[task.id] : nil))
                            .tag(task.id)
                            .contextMenu { menu(for: task) }
                            .listRowSeparator(.visible)
                    }
                } header: {
                    HStack {
                        Text(section.title)
                        Spacer()
                        Text("\(section.tasks.count)").monospacedDigit()
                    }
                    .scaledFont(.caption, weight: .semibold)
                    .foregroundStyle(section.id == "overdue" ? Theme.overdue : .secondary)
                    .accessibilityElement(children: .combine)
                }
            }
        }
        .listStyle(.inset)
        .scrollContentBackground(.hidden)
        .animation(.snappy(duration: 0.2), value: ui.selection)
        .overlay {
            if sections.isEmpty { emptyState }
        }
        .onKeyPress(.space) {
            // Typing a comment inside the expanded row: a space is just a space.
            guard !Self.isTyping, let id = ui.selection, let task = store.task(id), task.item.capabilities.complete.isSupported else { return .ignored }
            store.setCompleted(id, !task.item.isCompleted)
            return .handled
        }
        .onKeyPress(.return) {
            guard !Self.isTyping, ui.selection != nil else { return .ignored }
            ui.editing = ui.selection
            return .handled
        }
        .onChange(of: ui.selection) { _, id in
            if let id { store.markSeen(id) }
        }
        .onChange(of: store.slidingAway) { old, new in
            // Completing the selected task: drop the highlight so it doesn't linger as an empty box.
            if let id = ui.selection, new.contains(id), !old.contains(id) {
                leavingExpanded = id
                ui.selection = nil
            }
            if let id = leavingExpanded, !new.contains(id) { leavingExpanded = nil }
        }
    }

    /// Whether a text field (a comment box, say) has the keyboard.
    private static var isTyping: Bool { NSApp.keyWindow?.firstResponder is NSText }

    @ViewBuilder
    private var emptyState: some View {
        if !ui.search.isEmpty {
            ContentUnavailableView.search(text: ui.search)
        } else if store.isSyncing && store.tasks.isEmpty {
            ProgressView("Gathering your tasks…")
        } else if slackHasNoLists && (ui.source == nil || ui.source == .slack) {
            // Connected to Slack, but there's nothing to read until a List is added.
            ContentUnavailableView {
                Label("Add a Slack List", systemImage: SourceKind.slack.symbol)
            } description: {
                Text("Slack is connected, but Rover only reads the Lists you add. In Slack, open a List and choose Copy link, then add it in Settings.")
            } actions: {
                Button("Add a List…") { openSettings() }
            }
        } else {
            ContentUnavailableView {
                Label(ui.view.emptyMessage, systemImage: ui.view == .all ? "checkmark.seal" : ui.view.symbol)
            } description: {
                if let source = ui.source { Text("Showing only \(source.fullName).") }
            }
        }
    }

    private var slackHasNoLists: Bool {
        guard let slack = store.connector(for: .slack) as? SlackConnector else { return false }
        return slack.connection.isConnected && slack.lists.isEmpty
    }

    @ViewBuilder
    private func menu(for task: DisplayTask) -> some View {
        let item = task.item
        let source = task.id.source.name
        Button(item.isCompleted ? "Reopen in \(source)" : "Complete in \(source)") {
            store.setCompleted(task.id, !item.isCompleted)
        }
        .disabled(!item.capabilities.complete.isSupported)
        Button("Edit…") { ui.editing = task.id }
        Divider()
        if let url = item.openURL {
            Button("Open in \(source)") { openURL(url) }
            Button("Copy Link") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
            }
        }
        if let message = item.messageURL {
            Button("Open Slack Message") { openURL(message) }
        }
        if task.write != nil {
            Divider()
            Button("Retry Saving") { store.retry(task.id) }
            Button("Discard Unsaved Change") { store.discard(task.id) }
        }
    }
}

/// A just-completed row: a beat to show the checkmark, then it slides off to
/// the right. Timed from when you completed it rather than animated, because
/// the list rebuilds a row whose height changes, which would cut an animation short.
private struct SlideAway: ViewModifier {
    var since: Date?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        TimelineView(.animation(minimumInterval: nil, paused: since == nil)) { context in
            let progress = since.map { Self.progress(context.date.timeIntervalSince($0)) } ?? 0
            let slide = reduceMotion ? 0 : progress
            content
                .visualEffect { content, proxy in content.offset(x: proxy.size.width * slide) }
                .opacity(1 - progress)
        }
    }

    /// 0 → 1 over 0.3 s after a 0.12 s pause, easing in.
    static func progress(_ elapsed: TimeInterval) -> CGFloat {
        let t = min(max((elapsed - 0.12) / 0.3, 0), 1)
        return t * t
    }
}
