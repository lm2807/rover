import Foundation

/// One actionable item as its source last confirmed it. Rover never edits
/// these directly: changes go through a `PendingWrite` until the source says yes.
nonisolated struct TaskItem: Identifiable, Codable, Hashable, Sendable {
    var id: TaskID
    var title: String
    var isCompleted: Bool
    var completedAt: Date?
    var due: Due?
    /// Jira project, Reminders list or Slack List name.
    var container: String?
    var containerID: String?
    /// A short source reference, such as a Jira issue key ("PLAT-412").
    var reference: String?
    /// The source's own status name when it has one beyond done/not done (Jira).
    var status: String?
    /// The Jira issue type (Task, Sub-task, Epic…).
    var itemType: String?
    /// The Jira description or the reminder's notes, as inline Markdown (read-only in Rover).
    var notes: String?
    /// Where "Open in …" goes: a web page, or an app URL (Reminders).
    var openURL: URL?
    /// The Slack message a List item links back to, when it has one.
    var messageURL: URL?
    /// When the source last changed this item, used to spot edits made elsewhere.
    var sourceUpdatedAt: Date?
    var capabilities: Capabilities

    var source: SourceKind { id.source }

    init(
        id: TaskID, title: String, isCompleted: Bool = false, completedAt: Date? = nil, due: Due? = nil,
        container: String? = nil, containerID: String? = nil, reference: String? = nil, status: String? = nil, itemType: String? = nil, notes: String? = nil,
        openURL: URL? = nil, messageURL: URL? = nil, sourceUpdatedAt: Date? = nil, capabilities: Capabilities = .all
    ) {
        self.id = id
        self.title = title
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.due = due
        self.container = container
        self.containerID = containerID
        self.reference = reference
        self.status = status
        self.itemType = itemType
        self.notes = notes
        self.openURL = openURL
        self.messageURL = messageURL
        self.sourceUpdatedAt = sourceUpdatedAt
        self.capabilities = capabilities
    }
}

/// A change the user asked for. Only the fields that are set change.
nonisolated struct TaskChange: Codable, Hashable, Sendable {
    var title: String?
    var due: DueChange?
    var completed: Bool?
    /// How to complete or reopen, when the source offers more than one way (a Jira transition).
    var completionChoice: CompletionChoice?

    enum DueChange: Codable, Hashable, Sendable {
        case set(Due)
        case clear

        var value: Due? { if case .set(let due) = self { due } else { nil } }
    }

    var isEmpty: Bool { title == nil && due == nil && completed == nil }

    /// This change followed by `later`: later values win.
    func merged(with later: TaskChange) -> TaskChange {
        var result = self
        if let title = later.title { result.title = title }
        if let due = later.due { result.due = due }
        if let completed = later.completed {
            result.completed = completed
            result.completionChoice = later.completionChoice
        }
        return result
    }

    /// The item as it will look once the source accepts the change.
    func applied(to item: TaskItem) -> TaskItem {
        var item = item
        if let title { item.title = title }
        if let due { item.due = due.value }
        if let completed {
            item.isCompleted = completed
            item.completedAt = completed ? (item.completedAt ?? .now) : nil
        }
        return item
    }

    /// Drops the parts that `item` already matches.
    func removingNoOps(against item: TaskItem) -> TaskChange {
        var result = self
        if result.title == item.title { result.title = nil }
        if let due = result.due, due.value == item.due { result.due = nil }
        if result.completed == item.isCompleted {
            result.completed = nil
            result.completionChoice = nil
        }
        return result
    }

    /// Fields this change sets whose value in `remote` differs from `base`:
    /// someone else changed the same thing in the source.
    func conflictingFields(base: TaskItem, remote: TaskItem) -> [String] {
        var fields: [String] = []
        if title != nil, remote.title != base.title { fields.append("title") }
        if due != nil, remote.due != base.due { fields.append("due date") }
        if completed != nil, remote.isCompleted != base.isCompleted { fields.append("completion") }
        return fields
    }
}

/// One way to complete or reopen an item, such as a Jira workflow transition.
nonisolated struct CompletionChoice: Codable, Hashable, Sendable, Identifiable {
    var id: String
    /// "Done", or "Done · Won't Do" when a resolution comes with it.
    var label: String
    /// Extra source data the choice needs (a Jira resolution ID).
    var detail: String?
}

/// Where a new task can go: a Jira project, a Reminders list, a Slack List.
nonisolated struct CreateTarget: Codable, Hashable, Sendable, Identifiable {
    var source: SourceKind
    var id: String
    var name: String

    /// A kind of item within a target, such as a Jira issue type.
    struct Kind: Codable, Hashable, Sendable, Identifiable {
        var id: String
        var name: String
    }
}

/// What the create form may show for a target, so it never offers a field the source can't take.
nonisolated struct CreateForm: Hashable, Sendable {
    var supportsDue: Bool
    var supportsDueTime: Bool = false
    var supportsMessageLink: Bool = false
    /// Why the source won't accept a task created from Rover here (required fields Rover can't fill).
    var blockers: [String] = []
    /// A short note about what Rover will set for you ("Assigned to you").
    var note: String?
}

nonisolated struct NewTask: Hashable, Sendable {
    var target: CreateTarget
    var kindID: String?
    var title: String
    var due: Due?
    var messageURL: URL?
    /// Slack user IDs to assign, when the List has an assignee column.
    var assigneeIDs: [String] = []
}
