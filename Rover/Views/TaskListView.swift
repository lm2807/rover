import SwiftUI

/// The task list for the current view, source and search. Arrow keys move the
/// selection; Space completes, Return edits.
struct TaskListView: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    var expandsSelection: Bool

    var body: some View {
        @Bindable var ui = ui
        let sections = ui.query.sections(store.tasks, recentlyCompleted: store.recentlyCompleted)
        List(selection: $ui.selection) {
            ForEach(sections) { section in
                Section {
                    ForEach(section.tasks) { task in
                        TaskRow(task: task, expanded: expandsSelection && ui.selection == task.id)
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
            guard let id = ui.selection, let task = store.task(id), task.item.capabilities.complete.isSupported else { return .ignored }
            store.setCompleted(id, !task.item.isCompleted)
            return .handled
        }
        .onKeyPress(.return) {
            guard ui.selection != nil else { return .ignored }
            ui.editing = ui.selection
            return .handled
        }
        .onChange(of: ui.selection) { _, id in
            if let id { store.markSeen(id) }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if !ui.search.isEmpty {
            ContentUnavailableView.search(text: ui.search)
        } else if store.isSyncing && store.tasks.isEmpty {
            ProgressView("Gathering your tasks…")
        } else {
            ContentUnavailableView {
                Label(ui.view.emptyMessage, systemImage: ui.view == .all ? "checkmark.seal" : ui.view.symbol)
            } description: {
                if let source = ui.source { Text("Showing only \(source.fullName).") }
            }
        }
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
