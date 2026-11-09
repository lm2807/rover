import SwiftUI

/// The list, with All / Today / Upcoming / Done above it; a task opens on its own screen.
struct PhoneRootView: View {
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @State private var showingSettings = LaunchOptions.settings
    @State private var path: [TaskID] = []

    var body: some View {
        @Bindable var ui = ui
        NavigationStack(path: $path) {
            Group {
                if store.connectedSources.isEmpty && store.tasks.isEmpty {
                    PhoneWelcomeView()
                } else {
                    PhoneTaskList()
                }
            }
            .navigationTitle(ui.source?.fullName ?? "Rover")
            .toolbar { toolbar }
            .navigationDestination(for: TaskID.self) { id in
                PhoneTaskScreen(id: id)
            }
        }
        .environment(\.showSettings, { showingSettings = true })
        .sheet(isPresented: $showingSettings) { PhoneSettingsView() }
        .sheet(item: $ui.editing) { id in EditTaskSheet(id: id) }
        .sheet(item: $ui.creating) { request in CreateTaskSheet(preset: request.source) }
        .overlay(alignment: .bottom) {
            if let toast = ui.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy, value: ui.toast)
        .onChange(of: ui.selection) { _, id in
            // Opened from elsewhere (a widget, a launch option): show it.
            if let id, path.last != id { path = [id] }
        }
        .onOpenURL { url in open(url) }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Settings", systemImage: "gearshape") { showingSettings = true }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if !store.connectedSources.isEmpty {
                SourceMenu()
                Button("New Task", systemImage: "plus") { ui.creating = .init(source: ui.source) }
            }
        }
    }

    /// rover://task/<source>/<id> (from the widget) opens that task; rover://new starts one.
    private func open(_ url: URL) {
        guard url.scheme == "rover" else { return }
        switch url.host() {
        case "new": ui.creating = .init(source: nil)
        case "task":
            let parts = url.pathComponents.filter { $0 != "/" }
            guard parts.count >= 2, let source = SourceKind(rawValue: parts[0]) else { return }
            let id = TaskID(source: source, itemID: parts.dropFirst().joined(separator: "/"))
            path = [id]
        default: break
        }
    }
}

/// Shows one source, or all of them.
private struct SourceMenu: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        Menu {
            Picker("Source", selection: $ui.source) {
                Label("All Sources", systemImage: "square.stack").tag(SourceKind?.none)
                ForEach(store.connectedSources) { source in
                    Label(source.fullName, systemImage: source.symbol).tag(Optional(source))
                }
            }
        } label: {
            Label("Source", systemImage: ui.source == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .accessibilityLabel("Source filter: \(ui.source?.fullName ?? "All sources")")
    }
}

/// First run on iPhone. Usually the Mac's connections arrive through iCloud on their own.
private struct PhoneWelcomeView: View {
    @Environment(\.showSettings) private var openSettings

    var body: some View {
        ContentUnavailableView {
            Label {
                Text("Rover")
            } icon: {
                Image("RoverMark").resizable().scaledToFit().frame(width: 88, height: 88)
            }
        } description: {
            Text("Your tasks from Jira, Slack Lists and Apple Reminders, together. If you've connected them in Rover on your Mac, they'll appear here through iCloud in a moment.")
        } actions: {
            Button("Connect a Source") { openSettings() }
                .buttonStyle(.borderedProminent)
        }
    }
}
