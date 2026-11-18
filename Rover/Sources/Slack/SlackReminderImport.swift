import EventKit
import Foundation

/// From 2026-11-10 to 11-17, Slack tasks were reminders in a Reminders list named "Slack", synced
/// through iCloud, which could take hours to reach the other device. Rover moves them to the
/// rover-slack Worker once (open ones, and ones completed in the last 14 days), then deletes the
/// list. Each is keyed by the reminder's iCloud identifier, which is the same on every device, so
/// the Mac and iPhone both moving them adds each one once.
@MainActor
enum SlackReminderImport {
    nonisolated static let listTitle = "Slack"
    private static let doneKey = "slack.movedFromReminders"

    nonisolated static func isSlackList(_ calendar: EKCalendar) -> Bool {
        calendar.title == listTitle
    }

    /// Moves the list's tasks to the Worker and deletes it, once per device. Without Reminders
    /// access there's nothing to move, and Rover doesn't ask just for this. Throws when it didn't
    /// work: the list stays, and the next refresh tries again.
    static func run(_ server: SlackTaskServer, defaults: UserDefaults = .rover) async throws {
        guard !defaults.bool(forKey: doneKey), EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return }
        let store = EKEventStore()
        let lists = store.calendars(for: .reminder).filter(isSlackList)
        if !lists.isEmpty {
            let open = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: lists)
            let done = store.predicateForCompletedReminders(withCompletionDateStarting: .now.addingTimeInterval(-14 * 24 * 3600),
                                                            ending: .now, calendars: lists)
            let drafts = await drafts(in: store, matching: open) + drafts(in: store, matching: done)
            if !drafts.isEmpty { try await server.importTasks(drafts) }
            for list in lists { try store.removeCalendar(list, commit: false) }
            try store.commit()
        }
        defaults.set(true, forKey: doneKey)
    }

    private static func drafts(in store: EKEventStore, matching predicate: NSPredicate) async -> [SlackTaskDraft] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: ($0 ?? []).map(draft(from:))) }
        }
    }

    nonisolated static func draft(from reminder: EKReminder) -> SlackTaskDraft {
        let note = SlackNote(parsing: reminder.notes)
        return SlackTaskDraft(
            title: reminder.title?.isEmpty == false ? reminder.title! : "Slack message",
            text: note.body,
            link: reminder.url.flatMap { SlackMessageLink($0.absoluteString)?.url } ?? note.link,
            author: note.author,
            channel: note.channel,
            due: RemindersConnector.due(from: reminder.dueDateComponents),
            completedAt: reminder.isCompleted ? (reminder.completionDate ?? .now) : nil,
            createdAt: reminder.creationDate,
            importKey: "reminder:\(reminder.calendarItemExternalIdentifier ?? reminder.calendarItemIdentifier)"
        )
    }
}

/// A Slack task's notes in Reminders: the message, who wrote it and where, and its link.
///
///     Can you check the staging certs before Friday?
///
///     From Jane Doe in #platform
///     https://acme.slack.com/archives/C0123/p1700000000123456
nonisolated struct SlackNote: Equatable, Sendable {
    var body: String?
    var author: String?
    var channel: String?
    var link: URL?

    static func compose(text: String?, author: String?, channel: String?, link: URL?) -> String? {
        var footer = [author.map { "From \($0)" }, channel.map { "in #\($0)" }].compactMap { $0 }.joined(separator: " ")
        if let first = footer.first { footer = first.uppercased() + footer.dropFirst() }
        let tail = [footer.isEmpty ? nil : footer, link?.absoluteString].compactMap { $0 }.joined(separator: "\n")
        let text = text?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [text?.isEmpty == false ? text : nil, tail.isEmpty ? nil : tail].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    init(body: String? = nil, author: String? = nil, channel: String? = nil, link: URL? = nil) {
        self.body = body
        self.author = author
        self.channel = channel
        self.link = link
    }

    init(parsing notes: String?) {
        var lines = (notes ?? "").components(separatedBy: .newlines)
        func dropTrailingBlanks() { while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() } }
        dropTrailingBlanks()
        if let last = lines.last, let link = SlackMessageLink(last) {
            self.link = link.url
            lines.removeLast()
            dropTrailingBlanks()
        }
        if var last = lines.last?.trimmingCharacters(in: .whitespaces), last.hasPrefix("From ") || last.hasPrefix("In #") {
            lines.removeLast()
            if let mark = last.range(of: "#", options: .backwards), last[..<mark.lowerBound].hasSuffix("in ") || last[..<mark.lowerBound].hasSuffix("In ") {
                channel = String(last[mark.upperBound...])
                last = String(last[..<mark.lowerBound].dropLast(3)).trimmingCharacters(in: .whitespaces)
            }
            if last.hasPrefix("From ") { author = String(last.dropFirst(5)).trimmingCharacters(in: .whitespaces) }
            if author?.isEmpty == true { author = nil }
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.body = body.isEmpty ? nil : body
    }
}
