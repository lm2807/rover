import SwiftUI

/// The window's content. Narrow windows get the portrait panel; at
/// `WindowController.horizontalWidth(scale:)` and wider, a sidebar + list + detail
/// layout with the same tasks and actions.
struct MainView: View {
    @Environment(AppModel.self) private var app
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var ui = ui
        GeometryReader { geometry in
            let wide = geometry.size.width >= WindowController.horizontalWidth(scale: ui.textScale)
            Group {
                if !hasContent {
                    WelcomeView()
                } else if wide {
                    HorizontalLayout()
                } else {
                    PortraitLayout()
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .onChange(of: wide, initial: true) { _, wide in ui.isWide = wide }
        }
        .frame(minWidth: 300, minHeight: 420)
        .background(Theme.surface)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                if ui.isWide && hasContent {
                    Button(ui.showsSidebar ? "Hide Sidebar" : "Show Sidebar", systemImage: "sidebar.left") {
                        withAnimation(.snappy) { ui.showsSidebar.toggle() }
                    }
                    .help(ui.showsSidebar ? "Hide the sidebar (⌃⌘S)" : "Show the sidebar (⌃⌘S)")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") { app.refresh() }
                    .disabled(store.isSyncing || store.connectedSources.isEmpty)
                    .help("Refresh all sources (⌘R)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button("New Task", systemImage: "plus") { ui.creating = .init(source: ui.source) }
                    .disabled(store.connectedSources.isEmpty)
                    .help("New task (⌘N)")
            }
        }
        .sheet(item: $ui.editing) { id in
            EditTaskSheet(id: id)
        }
        .sheet(item: $ui.creating) { request in
            CreateTaskSheet(preset: request.source)
        }
        .overlay(alignment: .bottom) {
            if let toast = ui.toast {
                Label(toast, systemImage: "checkmark.circle.fill")
                    .scaledFont(.callout, weight: .medium)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.regularMaterial, in: .capsule)
                    .padding(.bottom, 44)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.snappy, value: ui.toast)
        .task { if LaunchOptions.settings { openSettings() } }
    }

    private var hasContent: Bool { !(store.connectedSources.isEmpty && store.tasks.isEmpty) }
}

extension TaskID: Identifiable {
    public var id: String { description }
}

// MARK: - Portrait

struct PortraitLayout: View {
    @Environment(UIState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        VStack(spacing: 0) {
            VStack(spacing: 8) {
                ViewPicker()
                HStack(spacing: 6) {
                    SearchField()
                    SourceFilterMenu()
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            TaskListView(expandsSelection: true)
            Divider()
            StatusBar()
        }
    }
}

/// All / Today / Upcoming / Done as a segmented control.
struct ViewPicker: View {
    @Environment(UIState.self) private var ui
    @Environment(\.textScale) private var scale

    var body: some View {
        @Bindable var ui = ui
        // A segmented control drawn here: the system one keeps a fixed font size.
        HStack(spacing: 2) {
            ForEach(TaskView.allCases) { view in
                let selected = ui.view == view
                Button {
                    ui.view = view
                } label: {
                    Text(view == .completed ? "Done" : view.title)
                        .fontWeight(selected ? .semibold : .regular)
                        .lineLimit(1)
                        .padding(.vertical, (4 * scale).rounded())
                        .padding(.horizontal, (8 * scale).rounded())
                        .frame(maxWidth: .infinity)
                        .background(selected ? Theme.panel : .clear, in: .rect(cornerRadius: (6 * scale).rounded()))
                        .shadow(color: .black.opacity(selected ? 0.15 : 0), radius: 1, y: 0.5)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .foregroundStyle(selected ? .primary : .secondary)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: (8 * scale).rounded()))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }
}

struct SearchField: View {
    @Environment(UIState.self) private var ui
    @FocusState private var focused: Bool

    var body: some View {
        @Bindable var ui = ui
        HStack(spacing: 5) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search", text: $ui.search)
                .textFieldStyle(.plain)
                .focused($focused)
                .onExitCommand { ui.search = ""; focused = false }
            if !ui.search.isEmpty {
                Button("Clear Search", systemImage: "xmark.circle.fill") { ui.search = "" }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 4)
        .background(Theme.panel, in: .rect(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.hairline))
        .onChange(of: ui.focusSearch) { _, wanted in
            if wanted { focused = true; ui.focusSearch = false }
        }
    }
}

struct SourceFilterMenu: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui

    var body: some View {
        @Bindable var ui = ui
        Menu {
            Picker("Source", selection: $ui.source) {
                Text("All Sources").tag(SourceKind?.none)
                ForEach(store.connectedSources) { source in
                    Label(source.fullName, systemImage: source.symbol).tag(Optional(source))
                }
            }
            .pickerStyle(.inline)
        } label: {
            Label(ui.source?.name ?? "All", systemImage: ui.source == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("Show one source")
        .accessibilityLabel("Source filter: \(ui.source?.fullName ?? "All sources")")
    }
}

// MARK: - Horizontal

struct HorizontalLayout: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui

    var body: some View {
        HStack(spacing: 0) {
            if ui.showsSidebar {
                Sidebar()
                    .scaledFrame(width: 210)
                    .transition(.move(edge: .leading))
                Divider()
            }
            VStack(spacing: 0) {
                HStack {
                    if ui.showsSidebar {
                        Text(ui.source.map { "\(ui.view.title) · \($0.fullName)" } ?? ui.view.title)
                            .scaledFont(.headline)
                    } else {
                        // Without the sidebar, its view and source choices move here.
                        ViewPicker().fixedSize()
                        SourceFilterMenu()
                    }
                    Spacer()
                    SearchField().frame(maxWidth: 240)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                Divider()
                TaskListView(expandsSelection: false)
                Divider()
                StatusBar()
            }
            .frame(minWidth: 280)
            Divider()
            Group {
                if let id = ui.selection, let task = store.task(id) {
                    ScrollView {
                        TaskDetails(task: task)
                            .padding(18)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .id(id)
                } else {
                    ContentUnavailableView("No Task Selected", systemImage: "scope",
                                           description: Text("Select a task to see its details."))
                }
            }
            .scaledFrame(width: 320)
            .background(Theme.panel.opacity(0.5))
        }
    }
}

struct Sidebar: View {
    @Environment(TaskStore.self) private var store
    @Environment(UIState.self) private var ui
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        @Bindable var ui = ui
        List {
            Section("Views") {
                ForEach(TaskView.allCases) { view in
                    sidebarRow(view.title, systemImage: view.symbol, count: count(view), selected: ui.view == view) {
                        ui.view = view
                    }
                }
            }
            Section("Sources") {
                sidebarRow("All Sources", systemImage: "square.stack", count: nil, selected: ui.source == nil) { ui.source = nil }
                ForEach(store.connectedSources) { source in
                    sidebarRow(source.fullName, systemImage: source.symbol, count: nil, selected: ui.source == source,
                               problem: store.status[source]?.authProblem ?? store.status[source]?.lastError) {
                        ui.source = source
                    }
                }
                Button("Connect Sources…", systemImage: "plus.circle") { openSettings() }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
            }
        }
        .listStyle(.sidebar)
    }

    private func count(_ view: TaskView) -> Int? {
        guard view != .completed else { return nil }
        let count = TaskQuery(view: view, source: ui.source).count(store.tasks, recentlyCompleted: store.recentlyCompleted)
        return count
    }

    private func sidebarRow(_ title: String, systemImage: String, count: Int?, selected: Bool, problem: String? = nil,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: systemImage)
                Spacer()
                if problem != nil {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(Theme.warning)
                        .help(problem ?? "")
                        .accessibilityLabel("Needs attention")
                }
                if let count, count > 0 {
                    Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 2)
            .padding(.horizontal, 6)
            .background(selected ? Theme.signal.opacity(0.14) : .clear, in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
