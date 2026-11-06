import Foundation

/// A change the user made that its source hasn't confirmed yet. It's kept (on
/// disk too) until the source says yes or the user discards it, so nothing is
/// lost to a failure, a quit, or an expired token.
nonisolated struct PendingWrite: Codable, Hashable, Sendable, Identifiable {
    var id: TaskID
    /// The item as the source had it when the user started changing it.
    var base: TaskItem
    var change: TaskChange
    var state: State
    var updatedAt: Date = .now

    nonisolated enum State: Codable, Hashable, Sendable {
        /// Being written to the source now.
        case saving
        /// Will be sent automatically once possible (offline, rate limited).
        case waiting(String)
        /// The source said no; Retry or Discard.
        case failed(String)
        /// The source item changed in the same fields since the user's edit.
        case conflict(remote: TaskItem, fields: [String])
        /// The source offers several ways to do this (Jira transitions); the user picks one.
        case needsChoice([CompletionChoice])
    }

    var displayItem: TaskItem { change.applied(to: base) }

    var message: String? {
        switch state {
        case .saving: nil
        case .waiting(let message), .failed(let message): message
        case .conflict(_, let fields):
            "Changed in \(id.source.name) since your edit (\(ListFormatter.localizedString(byJoining: fields)))."
        case .needsChoice: "Choose how to finish this in \(id.source.name)."
        }
    }
}

/// Per-source sync status shown in the status bar and Settings.
nonisolated struct SourceStatus: Codable, Hashable, Sendable {
    var lastSync: Date?
    var lastError: String?
    /// The source rejected our credentials; the user needs to reconnect.
    var authProblem: String?
    var isSyncing = false

    enum CodingKeys: String, CodingKey { case lastSync, lastError, authProblem }
}
