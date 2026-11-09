import AppIntents
import WidgetKit

/// The widget's round button: completes the task in its source, the way the app does. When
/// the source wants a choice first (several Jira transitions), it leaves the task and says so,
/// and tapping the task opens Rover to finish it.
struct CompleteTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete Task"
    static let isDiscoverable = false

    @Parameter(title: "Task") var taskID: String

    init() {}
    init(taskID: String) { self.taskID = taskID }

    @MainActor
    func perform() async throws -> some IntentResult {
        guard let id = TaskID(string: taskID) else { return .result() }
        var cache = WidgetStore.load()
        guard let item = WidgetStore.items(cache).first(where: { $0.id == id }) else { return .result() }
        cache.completed[taskID] = .now
        cache.problems[taskID] = nil
        WidgetStore.save(cache)
        do {
            guard let connector = RoverServices.connectors().first(where: { $0.kind == id.source }),
                  connector.connection.isUsable else { throw SourceError.notConnected(id.source) }
            let options = try await connector.completionChoices(for: item)
            if let options, options.choices.count > 1 || (options.choices.count == 1 && !options.unavailable.isEmpty) {
                throw SourceError.unsupported("Choose how to finish it in Rover.")
            }
            _ = try await connector.apply(TaskChange(completed: true, completionChoice: options?.choices.first), to: item)
        } catch {
            var cache = WidgetStore.load()
            cache.completed[taskID] = nil
            cache.problems[taskID] = SourceError.from(error, source: id.source).localizedDescription
            WidgetStore.save(cache)
        }
        return .result()
    }
}
