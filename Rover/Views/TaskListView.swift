import SwiftUI

/// The task list for the current view, source and search. Arrow keys move the
/// selection; Space completes, Return edits, Escape deselects.
///
/// Drawn by Rover rather than with List: List on macOS rebuilds a row whose
/// height changes instead of animating it, so a task couldn't open and close smoothly.
struct TaskListView: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    @Environment(\.openSettings) private var openSettings
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.textScale) private var scale
    var expandsSelection: Bool
    /// A selected task you just completed: it stays expanded while it slides away, without the selection highlight.
    @State private var leavingExpanded: TaskID?
    @FocusState private var focused: Bool

    var body: some View {
        let sections = ui.query.sections(store.tasks, slidingAway: store.slidingAway)
        ScrollViewReader { proxy in
            ScrollView {
                // Not lazy: a lazy stack builds and drops rows as they scroll by, which ghosts them mid-animation.
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(Array(section.tasks.enumerated()), id: \.element.id) { index, task in
                                let next = index + 1 < section.tasks.count ? section.tasks[index + 1].id : nil
                                row(task, separator: next != nil && ui.selection != task.id && ui.selection != next)
                            }
                        } header: {
                            header(section)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
                .animation(.snappy(duration: 0.28), value: ui.selection)
            }
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear { focused = true }
            .onKeyPress(.downArrow) { move(1, in: sections, proxy) }
            .onKeyPress(.upArrow) { move(-1, in: sections, proxy) }
            .onChange(of: ui.selection) { _, id in
                // Selected some other way (search, a link, launch): bring it into view if it's off screen.
                if let id { withAnimation(.snappy(duration: 0.25)) { proxy.scrollTo(id) } }
            }
            .onKeyPress(.escape) {
                guard !Self.isTyping, ui.selection != nil else { return .ignored }
                ui.selection = nil
                return .handled
            }
        }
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

    private func row(_ task: DisplayTask, separator: Bool) -> some View {
        let selected = ui.selection == task.id
        let key = activeState == .key
        return TaskRow(task: task, expanded: expandsSelection && (selected || leavingExpanded == task.id))
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            // The system's own selection colors, so it matches other Mac lists (and follows the accent color).
            .background {
                if selected {
                    RoundedRectangle(cornerRadius: (8 * scale).rounded())
                        .fill(Color(nsColor: key ? .selectedContentBackgroundColor : .unemphasizedSelectedContentBackgroundColor))
                }
            }
            .environment(\.backgroundProminence, selected && key ? .increased : .standard)
            .overlay(alignment: .bottom) {
                if separator { Divider().padding(.leading, (40 * scale).rounded()).padding(.trailing, 8) }
            }
            .contentShape(.rect)
            // Selects a row; off on the selected one, so its fields and text get clicks of their own.
            .gesture(TapGesture().onEnded { select(task.id) }, including: selected ? .subviews : .all)
            .contextMenu { menu(for: task) }
            .modifier(SlideAway(since: task.item.isCompleted ? store.slidingSince[task.id] : nil))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .accessibilityAction { select(task.id) }
    }

    private func header(_ section: TaskSection) -> some View {
        HStack {
            Text(section.title)
            Spacer()
            Text("\(section.tasks.count)").monospacedDigit()
        }
        .scaledFont(.caption, weight: .semibold)
        .foregroundStyle(section.id == "overdue" ? Theme.overdue : .secondary)
        .padding(.horizontal, 10)
        .padding(.top, 10)
        .padding(.bottom, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider().padding(.horizontal, 8) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func select(_ id: TaskID) {
        ui.selection = id
        focused = true
    }

    private func move(_ step: Int, in sections: [TaskSection], _ proxy: ScrollViewProxy) -> KeyPress.Result {
        guard !Self.isTyping else { return .ignored }
        let ids = sections.flatMap(\.tasks).map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let target: TaskID
        if let current = ui.selection, let index = ids.firstIndex(of: current) {
            target = ids[min(max(index + step, 0), ids.count - 1)]
        } else {
            target = step > 0 ? ids[0] : ids[ids.count - 1]
        }
        ui.selection = target
        withAnimation(.snappy(duration: 0.2)) { proxy.scrollTo(target) }
        return .handled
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
        // Only a leaving row gets the clock: wrapping every row in one made rows
        // rebuild (and restart their layout) whenever they changed.
        if let since {
            TimelineView(.animation) { context in
                let progress = Self.progress(context.date.timeIntervalSince(since))
                let slide = reduceMotion ? 0 : progress
                content
                    .visualEffect { content, proxy in content.offset(x: proxy.size.width * slide) }
                    .opacity(1 - progress)
            }
        } else {
            content
        }
    }

    /// 0 → 1 over 0.3 s after a 0.12 s pause, easing in.
    static func progress(_ elapsed: TimeInterval) -> CGFloat {
        let t = min(max((elapsed - 0.12) / 0.3, 0), 1)
        return t * t
    }
}
