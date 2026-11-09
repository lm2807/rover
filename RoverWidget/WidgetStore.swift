import Foundation

/// What the widget shows and remembers, kept apart from the app's own copy (tasks.json) so the
/// two never write over each other's unsaved changes. The widget reads whichever is newer: the
/// app's copy, or the tasks it fetched itself.
nonisolated struct WidgetCache: Codable, Sendable {
    var items: [TaskItem] = []
    var fetchedAt: Date = .distantPast
    /// Completed from the widget, by `TaskID.description`: hidden until the source agrees.
    var completed: [String: Date] = [:]
    /// Why completing from the widget didn't work, by `TaskID.description`; the app can finish it.
    var problems: [String: String] = [:]
}

@MainActor
enum WidgetStore {
    private static var folder: URL? { AppGroup.container?.appending(path: "Rover", directoryHint: .isDirectory) }
    private static var cacheURL: URL? { folder?.appending(path: "widget.json") }

    static func load() -> WidgetCache {
        guard let url = cacheURL, let data = try? Data(contentsOf: url),
              let cache = try? JSONDecoder().decode(WidgetCache.self, from: data) else { return WidgetCache() }
        return cache
    }

    static func save(_ cache: WidgetCache) {
        guard let url = cacheURL else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(cache).write(to: url, options: .atomic)
    }

    /// The app's copy, with its unsaved changes applied, and when it was written.
    private static func appSnapshot() -> (items: [TaskItem], at: Date)? {
        let url = Persistence.defaultURL
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return nil }
        let at = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let pending = Dictionary(snapshot.pending.map { ($0.id, $0) }) { first, _ in first }
        return (snapshot.items.map { pending[$0.id]?.displayItem ?? $0 }, at)
    }

    /// The newest tasks either side has.
    static func items(_ cache: WidgetCache) -> [TaskItem] {
        guard let app = appSnapshot(), app.at > cache.fetchedAt else { return cache.items }
        return app.items
    }

    /// Asks each connected source for its tasks, within `limit`, and keeps them for next time.
    /// Returns nil when nothing could be read (offline, nothing connected).
    static func fetch(limit: Duration = .seconds(20)) async -> [TaskItem]? {
        let connectors = RoverServices.connectors().filter { $0.connection.isUsable }
        guard !connectors.isEmpty else { return nil }
        // All sources at once; any still going after `limit` is cancelled (its requests stop).
        let reads = connectors.map { connector in Task { try? await connector.fetchAll() } }
        let deadline = Task {
            try? await Task.sleep(for: limit)
            reads.forEach { $0.cancel() }
        }
        var items: [TaskItem] = []
        var anyRead = false
        for read in reads {
            if let result = await read.value { items += result; anyRead = true }
        }
        deadline.cancel()
        guard anyRead else { return nil }
        var cache = load()
        cache.items = items
        cache.fetchedAt = .now
        // Forget widget completions the source has caught up with (or that are old).
        let open = Set(items.filter { !$0.isCompleted }.map(\.id.description))
        cache.completed = cache.completed.filter { open.contains($0.key) && $0.value > .now.addingTimeInterval(-3600) }
        save(cache)
        return items
    }
}

/// What a widget shows: overdue first, then due today.
nonisolated struct DueTasks: Sendable {
    var tasks: [TaskItem]
    var problems: [String: String]
    var connected: Bool

    init(items: [TaskItem], cache: WidgetCache, connected: Bool, today: CalendarDay = .today()) {
        self.connected = connected
        problems = cache.problems
        tasks = items
            .filter { !$0.isCompleted && cache.completed[$0.id.description] == nil }
            .filter { ($0.due?.day).map { $0 <= today } ?? false }
            .sorted { ($0.due!, $0.title) < ($1.due!, $1.title) }
    }

    var overdueCount: Int { tasks.filter { ($0.due?.day).map { $0 < .today() } ?? false }.count }
}

extension TaskID {
    /// Back from `description` ("jira:10042").
    nonisolated init?(string: String) {
        guard let colon = string.firstIndex(of: ":"), let source = SourceKind(rawValue: String(string[..<colon])) else { return nil }
        self.init(source: source, itemID: String(string[string.index(after: colon)...]))
    }

    /// Opens the task in Rover.
    nonisolated var appURL: URL {
        var components = URLComponents()
        components.scheme = "rover"
        components.host = "task"
        components.path = "/\(source.rawValue)/\(itemID)"
        return components.url ?? URL(string: "rover://")!
    }
}

