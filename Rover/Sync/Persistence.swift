import Foundation
#if os(iOS)
import WidgetKit
#endif

/// The local copy: the last items each source sent (so Rover shows something
/// offline), unsaved changes, and sync times. One JSON file in Rover's
/// sandboxed Application Support folder; nothing leaves the Mac.
nonisolated struct Snapshot: Codable, Sendable {
    var items: [TaskItem] = []
    var pending: [PendingWrite] = []
    var status: [SourceKind: SourceStatus] = [:]
}

@MainActor
final class Persistence {
    private let url: URL
    private var saveTask: Task<Void, Never>?

    init(url: URL) {
        self.url = url
    }

    /// On iPhone, in the app group, so the widget can show it.
    static var defaultURL: URL {
        let folder = (AppGroup.container ?? URL.applicationSupportDirectory).appending(path: "Rover", directoryHint: .isDirectory)
        return folder.appending(path: "tasks.json")
    }

    func load() -> Snapshot {
        guard let data = try? Data(contentsOf: url),
              let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data) else { return Snapshot() }
        return snapshot
    }

    /// Saves shortly after the last change, so a burst of edits writes once.
    func save(_ snapshot: Snapshot) {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            writeNow(snapshot)
        }
    }

    func writeNow(_ snapshot: Snapshot) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: url, options: .atomic)
            #if os(iOS)
            // The Due Today widget reads this copy.
            WidgetCenter.shared.reloadAllTimelines()
            #endif
        } catch {
            NSLog("Rover couldn't save its local copy: %@", error.localizedDescription)
        }
    }
}
