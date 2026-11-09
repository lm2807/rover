import Foundation

/// The services Rover gathers tasks from. Each stays the source of truth for its items.
nonisolated enum SourceKind: String, Codable, CaseIterable, Identifiable, Sendable, Comparable {
    case jira, slack, reminders

    var id: String { rawValue }

    /// Short label for badges.
    var name: String {
        switch self {
        case .jira: "Jira"
        case .slack: "Slack"
        case .reminders: "Reminders"
        }
    }

    /// Full name for settings and confirmations.
    var fullName: String {
        switch self {
        case .jira: "Jira"
        case .slack: "Slack Lists"
        case .reminders: "Apple Reminders"
        }
    }

    /// SF Symbol for the source badge (never a brand logo).
    var symbol: String {
        switch self {
        case .jira: "square.stack.3d.up"
        case .slack: "number"
        case .reminders: "checklist"
        }
    }

    /// What the source calls the thing a task lives in.
    var containerNoun: String {
        switch self {
        case .jira: "project"
        case .slack: "list"
        case .reminders: "list"
        }
    }

    static func < (a: SourceKind, b: SourceKind) -> Bool {
        allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)!
    }
}

/// A task's identity: its source plus that source's own stable ID, so fetching
/// the same item twice never makes two rows.
nonisolated struct TaskID: Hashable, Codable, Sendable, CustomStringConvertible {
    var source: SourceKind
    /// Jira issue ID (not the key, which changes when an issue moves), Slack
    /// "listID/rowID", or the reminder's calendarItemIdentifier.
    var itemID: String

    var description: String { "\(source.rawValue):\(itemID)" }
}

extension TaskID: Identifiable {
    nonisolated var id: String { description }
}

/// Whether a source supports an action on an item, and why not.
nonisolated enum Support: Codable, Hashable, Sendable {
    case yes
    case no(String)

    var isSupported: Bool { if case .yes = self { true } else { false } }
    var reason: String? { if case .no(let reason) = self { reason } else { nil } }
}

nonisolated struct Capabilities: Codable, Hashable, Sendable {
    var complete: Support = .yes
    var editTitle: Support = .yes
    var editDue: Support = .yes
    /// Whether a due date can carry a time of day (Reminders only).
    var dueTime: Bool = false
    var editAssignee: Support = .yes

    static let all = Capabilities()

    init(complete: Support = .yes, editTitle: Support = .yes, editDue: Support = .yes, dueTime: Bool = false,
         editAssignee: Support = .yes) {
        self.complete = complete
        self.editTitle = editTitle
        self.editDue = editDue
        self.dueTime = dueTime
        self.editAssignee = editAssignee
    }

    /// Lenient, so a saved copy from before a capability existed still loads.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        complete = try values.decodeIfPresent(Support.self, forKey: .complete) ?? .yes
        editTitle = try values.decodeIfPresent(Support.self, forKey: .editTitle) ?? .yes
        editDue = try values.decodeIfPresent(Support.self, forKey: .editDue) ?? .yes
        dueTime = try values.decodeIfPresent(Bool.self, forKey: .dueTime) ?? false
        editAssignee = try values.decodeIfPresent(Support.self, forKey: .editAssignee) ?? .yes
    }
}

/// Someone a task can be assigned to: a Jira account or a Slack member.
nonisolated struct Person: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var name: String
    /// A second line to tell people apart (an email or @handle).
    var detail: String?
}
