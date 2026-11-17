import Foundation

/// One actionable item as its source last confirmed it. Rover never edits
/// these directly: changes go through a `PendingWrite` until the source says yes.
nonisolated struct TaskItem: Identifiable, Codable, Hashable, Sendable {
    var id: TaskID
    var title: String
    var isCompleted: Bool
    var completedAt: Date?
    var due: Due?
    /// Jira project, Reminders list, or a Slack task's channel ("#platform").
    var container: String?
    var containerID: String?
    /// A short source reference, such as a Jira issue key ("PLAT-412").
    var reference: String?
    /// The source's own status name when it has one beyond done/not done (Jira).
    var status: String?
    /// The Jira issue type (Task, Sub-task, Epic…).
    var itemType: String?
    /// Who it's assigned to; empty when no one, nil when the source has no assignees (Reminders).
    var assignees: [Person]?
    /// The Jira description or the reminder's notes, as inline Markdown (read-only in Rover).
    var notes: String?
    /// Where "Open in …" goes: a web page, or an app URL (Reminders).
    var openURL: URL?
    /// The Slack message a Slack task links back to, when it has one.
    var messageURL: URL?
    /// When the source last changed this item, used to spot edits made elsewhere.
    var sourceUpdatedAt: Date?
    /// The source alerts when it's due on its own (a reminder with an alarm), so Rover doesn't.
    var alertsItself: Bool?
    var capabilities: Capabilities

    var source: SourceKind { id.source }

    init(
        id: TaskID, title: String, isCompleted: Bool = false, completedAt: Date? = nil, due: Due? = nil,
        container: String? = nil, containerID: String? = nil, reference: String? = nil, status: String? = nil, itemType: String? = nil, assignees: [Person]? = nil, notes: String? = nil,
        openURL: URL? = nil, messageURL: URL? = nil, sourceUpdatedAt: Date? = nil, alertsItself: Bool? = nil,
        capabilities: Capabilities = .all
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
        self.assignees = assignees
        self.notes = notes
        self.openURL = openURL
        self.messageURL = messageURL
        self.sourceUpdatedAt = sourceUpdatedAt
        self.alertsItself = alertsItself
        self.capabilities = capabilities
    }
}

/// A change the user asked for. Only the fields that are set change.
nonisolated struct TaskChange: Codable, Hashable, Sendable {
    var title: String?
    var due: DueChange?
    var completed: Bool?
    var assignee: AssigneeChange?
    /// Move a Jira issue to another status.
    var transition: StatusChoice?
    /// How to complete or reopen, when the source offers more than one way (a Jira transition).
    var completionChoice: CompletionChoice?

    enum DueChange: Codable, Hashable, Sendable {
        case set(Due)
        case clear

        var value: Due? { if case .set(let due) = self { due } else { nil } }
    }

    enum AssigneeChange: Codable, Hashable, Sendable {
        case set(Person)
        case clear

        var value: Person? { if case .set(let person) = self { person } else { nil } }
        var ids: [String] { value.map { [$0.id] } ?? [] }
    }

    init(title: String? = nil, due: DueChange? = nil, completed: Bool? = nil, assignee: AssigneeChange? = nil,
         transition: StatusChoice? = nil, completionChoice: CompletionChoice? = nil) {
        self.title = title
        self.due = due
        self.completed = completed
        self.assignee = assignee
        self.transition = transition
        self.completionChoice = completionChoice
    }

    var isEmpty: Bool { title == nil && due == nil && completed == nil && assignee == nil && transition == nil }

    /// This change followed by `later`: later values win.
    func merged(with later: TaskChange) -> TaskChange {
        var result = self
        if let title = later.title { result.title = title }
        if let due = later.due { result.due = due }
        if let assignee = later.assignee { result.assignee = assignee }
        if let transition = later.transition { result.transition = transition }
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
        if let assignee { item.assignees = assignee.value.map { [$0] } ?? [] }
        if let transition {
            item.status = transition.toStatus
            item.isCompleted = transition.toDone
            item.completedAt = transition.toDone ? (item.completedAt ?? .now) : nil
        }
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
        if let assignee = result.assignee, assignee.ids == (item.assignees ?? []).map(\.id) { result.assignee = nil }
        if let transition = result.transition, transition.toStatus == item.status { result.transition = nil }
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
        if assignee != nil, remote.assignees?.map(\.id) != base.assignees?.map(\.id) { fields.append("assignee") }
        if transition != nil, remote.status != base.status { fields.append("status") }
        return fields
    }
}

/// One way to complete or reopen an item, such as a Jira workflow transition.
/// A Jira status an issue can move to now, through one of its workflow's transitions.
nonisolated struct StatusChoice: Codable, Hashable, Sendable, Identifiable {
    /// The transition's ID.
    var transitionID: String
    /// "Start Progress → In Progress", or "Close → Done · Won't Do" with a resolution.
    var label: String
    var toStatus: String
    var toDone: Bool
    /// A resolution the transition requires (Jira resolution ID).
    var resolutionID: String?

    var id: String { transitionID + "/" + (resolutionID ?? "") }
}

/// A comment on a task, newest last.
nonisolated struct TaskComment: Identifiable, Hashable, Sendable {
    var id: String
    var author: String
    var created: Date?
    /// Inline Markdown.
    var markdown: String
    /// A service desk note only agents see.
    var isInternal: Bool
}

nonisolated struct CommentThread: Hashable, Sendable {
    /// Oldest first.
    var comments: [TaskComment]
    /// A service desk request: comments either reply to the customer or stay internal.
    var hasCustomers: Bool
}

/// How an item can be completed right now, as its source says.
nonisolated struct CompletionOptions: Hashable, Sendable {
    var choices: [CompletionChoice]
    /// Ways to finish Rover can't use here, with why ("Resolved (needs Root cause)").
    var unavailable: [String] = []
}

nonisolated struct CompletionChoice: Codable, Hashable, Sendable, Identifiable {
    var id: String
    /// "Done", or "Done · Won't Do" when a resolution comes with it.
    var label: String
    /// Extra source data the choice needs (a Jira resolution ID).
    var detail: String?
}

/// Where a new task can go: a Jira project, a Reminders list, or Slack (one place: its Reminders list).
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
    /// Pick-one fields the source takes, such as a Jira project's "Effort" dropdown.
    var choices: [CreateChoice] = []

    /// The required choices left unpicked, by name.
    func missingChoices(in picked: [String: String]) -> [String] {
        choices.filter { $0.required && picked[$0.id] == nil }.map(\.name)
    }
}

/// A pick-one field offered when creating. A required one blocks creating until it's picked.
nonisolated struct CreateChoice: Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    var required: Bool
    var options: [Option]
    /// What the source picks when nothing is sent.
    var defaultID: String?

    struct Option: Hashable, Sendable, Identifiable {
        var id: String
        var name: String
    }
}

nonisolated struct NewTask: Hashable, Sendable {
    var target: CreateTarget
    var kindID: String?
    var title: String
    var due: Due?
    var messageURL: URL?
    /// People to assign, by the source's IDs.
    var assigneeIDs: [String] = []
    /// Picked options by `CreateChoice` ID.
    var choices: [String: String] = [:]
    /// Text for the description or notes, where the source has one (from the share sheet).
    var notes: String?
    /// A link to keep with the task (a shared web page): in the description or the reminder's URL.
    var link: URL?

    /// Notes and link together, for sources that only have a description.
    var description: String? {
        [notes, link?.absoluteString].compactMap { $0 }.joined(separator: "\n\n").nonEmpty
    }
}
