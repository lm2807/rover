import SwiftUI

/// The tasks for the current view, source and search, as an iPhone list: swipe right to
/// complete, left to edit, pull down to refresh, and tap a task to see all of it.
struct PhoneTaskList: View {
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    @Environment(\.showSettings) private var openSettings

    var body: some View {
        @Bindable var ui = ui
        let sections = ui.query.sections(store.tasks, slidingAway: store.slidingAway)
        List {
            Section {
                Picker("View", selection: $ui.view) {
                    ForEach(TaskView.allCases) { view in
                        Text(view == .completed ? "Done" : view.title).tag(view)
                    }
                }
                .pickerStyle(.segmented)
                .listRowInsets(EdgeInsets())
                .listRowBackground(Color.clear)
            }
            ForEach(sections) { section in
                Section {
                    ForEach(section.tasks) { task in
                        row(task)
                    }
                } header: {
                    HStack {
                        Text(section.title)
                        Spacer()
                        Text("\(section.tasks.count)").monospacedDigit()
                    }
                    .foregroundStyle(section.id == "overdue" ? Theme.overdue : .secondary)
                }
            }
            if let status = statusLine {
                Section {
                    Text(status).font(.footnote).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .scrollContentBackground(.hidden)
        .background(Theme.surface)
        .searchable(text: $ui.search, prompt: "Search")
        .refreshable { await store.refresh() }
        .overlay {
            if sections.isEmpty { emptyState }
        }
        .animation(.snappy, value: store.slidingAway)
    }

    private func row(_ task: DisplayTask) -> some View {
        let item = task.item
        return NavigationLink(value: task.id) {
            TaskRow(task: task)
        }
        .listRowBackground(Theme.panel)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if item.capabilities.complete.isSupported {
                Button(item.isCompleted ? "Reopen" : "Complete", systemImage: item.isCompleted ? "arrow.uturn.backward" : "checkmark") {
                    store.setCompleted(task.id, !item.isCompleted)
                }
                .tint(item.isCompleted ? .gray : Theme.signal)
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Edit", systemImage: "pencil") { ui.editing = task.id }
                .tint(.blue)
            if let url = item.openURL {
                Button("Open in \(task.id.source.name)", systemImage: "arrow.up.forward.app") { openURL(url) }
            }
        }
        .contextMenu { menu(for: task) }
    }

    @ViewBuilder
    private func menu(for task: DisplayTask) -> some View {
        let item = task.item
        let source = task.id.source.name
        Button(item.isCompleted ? "Reopen in \(source)" : "Complete in \(source)",
               systemImage: item.isCompleted ? "arrow.uturn.backward" : "checkmark.circle") {
            store.setCompleted(task.id, !item.isCompleted)
        }
        .disabled(!item.capabilities.complete.isSupported)
        Button("Edit", systemImage: "pencil") { ui.editing = task.id }
        if let url = item.openURL {
            Button("Open in \(source)", systemImage: "arrow.up.forward.app") { openURL(url) }
            Button("Copy Link", systemImage: "link") { Clipboard.copy(url.absoluteString) }
        }
        if let message = item.messageURL {
            Button("Open Slack Message", systemImage: "text.bubble") { openURL(message) }
        }
        if task.write != nil {
            Button("Retry Saving", systemImage: "arrow.clockwise") { store.retry(task.id) }
            Button("Discard Unsaved Change", systemImage: "trash", role: .destructive) { store.discard(task.id) }
        }
    }

    /// "Updated 2 minutes ago", or what's wrong, under the list.
    private var statusLine: String? {
        if !store.isOnline {
            guard let last = store.lastSync else { return "Offline" }
            return "Offline · showing your copy from \(last.formatted(date: .omitted, time: .shortened))"
        }
        let problems = store.connectedSources.compactMap { source in
            (store.status[source]?.authProblem ?? store.status[source]?.lastError).map { "\(source.name): \($0)" }
        }
        if let problem = problems.first { return problem }
        guard let last = store.lastSync else { return nil }
        return "Updated \(last.formatted(.relative(presentation: .named)))"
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
}

/// One task on its own screen: everything the Mac's detail pane shows.
struct PhoneTaskScreen: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openURL) private var openURL
    let id: TaskID

    var body: some View {
        Group {
            if let task = store.task(id) {
                ScrollView {
                    TaskDetails(task: task)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .background(Theme.surface)
                .toolbar {
                    ToolbarItemGroup(placement: .topBarTrailing) {
                        if task.item.capabilities.complete.isSupported {
                            Button(task.item.isCompleted ? "Reopen" : "Complete",
                                   systemImage: task.item.isCompleted ? "arrow.uturn.backward.circle" : "checkmark.circle") {
                                store.setCompleted(id, !task.item.isCompleted)
                            }
                        }
                        Button("Edit") { ui.editing = id }
                    }
                }
            } else {
                ContentUnavailableView("Task Not Found", systemImage: "questionmark.circle",
                                       description: Text("It may have been completed or deleted in its source."))
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { store.markSeen(id) }
        .onDisappear { if ui.selection == id { ui.selection = nil } }
    }
}
