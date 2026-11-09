import AppIntents
import Foundation

/// The three services, for Siri and Shortcuts.
enum RoverService: String, AppEnum {
    case jira, slack, reminders

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Service")
    static let caseDisplayRepresentations: [RoverService: DisplayRepresentation] = [
        .jira: DisplayRepresentation(title: "Jira", synonyms: ["Jira ticket", "Jira issue", "ticket"]),
        .slack: DisplayRepresentation(title: "Slack Lists", synonyms: ["Slack", "Slack list"]),
        .reminders: DisplayRepresentation(title: "Apple Reminders", synonyms: ["Reminders", "reminder"]),
    ]

    var source: SourceKind { SourceKind(rawValue: rawValue) ?? .jira }
}

/// "Add a task in Rover": Siri asks what the task is, then Rover adds it where Quick Add
/// points (Settings › Quick Add; Jira's IT project unless changed) and says what it made.
struct AddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Add Task"
    static let description = IntentDescription("Adds a task to Jira, Slack Lists or Apple Reminders through Rover, in the project or list set in Rover's Quick Add settings.")

    @Parameter(title: "Task", requestValueDialog: "What's the task?")
    var title: String

    @Parameter(title: "Service", description: "Leave empty for Rover's Quick Add service.")
    var service: RoverService?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$title) to \(\.$service)")
    }

    init() {}

    init(title: String, service: RoverService? = nil) {
        self.title = title
        self.service = service
    }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<String> {
        let source = service?.source ?? CreateDefaults.quickSource()
        let (item, prepared) = try await RoverServices.creator().create(title: title, source: source, targetID: nil)
        let reference = item.reference.map { " as \($0)" } ?? ""
        return .result(value: item.openURL?.absoluteString ?? item.title,
                       dialog: "Added to \(prepared.target.name)\(reference).")
    }
}

struct RoverShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AddTaskIntent(),
            phrases: [
                "Add a task in \(.applicationName)",
                "Add a task to \(.applicationName)",
                "Add a \(.applicationName) task",
                "New \(.applicationName) task",
                "Add a \(\.$service) task in \(.applicationName)",
                "Add a task to \(\.$service) in \(.applicationName)",
            ],
            shortTitle: "Add Task",
            systemImageName: "plus.circle"
        )
    }
}
