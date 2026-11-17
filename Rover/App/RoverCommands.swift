import SwiftUI

/// Menu bar commands and their shortcuts. They act on the selected task.
struct RoverCommands: Commands {
    let app: AppModel
    @Environment(\.openURL) private var openURL

    private var store: TaskStore { app.store }
    private var ui: UIState { app.ui }
    private var selected: DisplayTask? { ui.selection.flatMap(store.task) }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Task…") { ui.creating = .init(source: ui.source) }
                .keyboardShortcut("n")
                .disabled(store.connectedSources.isEmpty)
        }

        CommandMenu("Task") {
            Button(selected?.item.isCompleted == true ? "Reopen" : "Mark Complete") {
                if let task = selected { store.setCompleted(task.id, !task.item.isCompleted) }
            }
            .keyboardShortcut("k")
            .disabled(!(selected?.item.capabilities.complete.isSupported ?? false))

            Button("Edit…") { ui.editing = ui.selection }
                .keyboardShortcut("e")
                .disabled(selected == nil)

            Button("Open in \(selected?.id.source.name ?? "Source")") {
                if let url = selected?.item.openURL { openURL(url) }
            }
            .keyboardShortcut("o")
            .disabled(selected?.item.openURL == nil)

            if selected?.item.messageURL != nil {
                Button("Open Slack Message") {
                    if let item = selected?.item, let url = store.messageURL(for: item) { openURL(url) }
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }

            Divider()

            Button("Retry Saving") { if let id = ui.selection { store.retry(id) } }
                .disabled(!canRetry)
            Button("Discard Unsaved Change") { if let id = ui.selection { store.discard(id) } }
                .disabled(selected?.write == nil)
        }

        CommandGroup(before: .toolbar) {
            ForEach(Array(TaskView.allCases.enumerated()), id: \.element) { index, view in
                Button(view.title) { ui.view = view }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
            Divider()
            Button("Refresh") { app.refresh() }
                .keyboardShortcut("r")
            Button("Find") { ui.focusSearch = true }
                .keyboardShortcut("f")
            Divider()
            Button("Bigger Text") { ui.textSizeIndex += 1 }
                .keyboardShortcut("=")
                .disabled(ui.textSizeIndex >= TextScale.steps.count - 1)
            Button("Smaller Text") { ui.textSizeIndex -= 1 }
                .keyboardShortcut("-")
                .disabled(ui.textSizeIndex <= 0)
            Button("Default Text Size") { ui.textSizeIndex = TextScale.defaultIndex }
                .keyboardShortcut("0")
                .disabled(ui.textSizeIndex == TextScale.defaultIndex)
            Divider()
            Button(ui.showsSidebar ? "Hide Sidebar" : "Show Sidebar") { ui.showsSidebar.toggle() }
                .keyboardShortcut("s", modifiers: [.command, .control])
                .disabled(!ui.isWide)
            Button("Portrait Layout") { app.window.switchTo(horizontal: false) }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Horizontal Layout") { app.window.switchTo(horizontal: true) }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Divider()
        }

        CommandGroup(after: .windowArrangement) {
            Toggle("Keep on Top", isOn: Binding(get: { app.window.keepOnTop }, set: { app.window.keepOnTop = $0 }))
                .keyboardShortcut("t", modifiers: [.command, .option])
        }
    }

    private var canRetry: Bool {
        guard let state = selected?.write?.state else { return false }
        switch state {
        case .failed, .waiting: return true
        default: return false
        }
    }
}
