import Foundation

/// Rover's sources, for the places that run without the main window: Siri, the widget and
/// the share sheet. When the app itself is running, its store is used, so a task added by
/// Siri shows in the list straight away.
@MainActor
enum RoverServices {
    /// Set by the app while it runs.
    static weak var appStore: TaskStore?

    static func connectors() -> [any SourceConnector] {
        if let store = appStore { return SourceKind.allCases.compactMap { store.connector(for: $0) } }
        return [JiraConnector(), SlackConnector(), RemindersConnector()]
    }

    static func creator() -> TaskCreator {
        if let store = appStore {
            return TaskCreator(connectors: connectors()) { try await store.create($0) }
        }
        return TaskCreator(connectors: connectors())
    }
}
