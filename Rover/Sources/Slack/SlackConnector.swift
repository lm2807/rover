#if os(macOS)
import AppKit
#endif
import EventKit
import Foundation
import Observation

/// Slack tasks: Slack messages you want to act on, kept as reminders in a Reminders list named
/// "Slack", so they sync between your Mac and iPhone through iCloud like any reminder. Slack itself
/// never changes. They come from Slack's "Add to Rover" message shortcut (collected from the
/// rover-slack Worker's inbox on each refresh) or from a message link in New Task. The Slack token
/// reads a linked message's text and author, and proves to the Worker that Rover is yours.
@MainActor
@Observable
final class SlackConnector: SourceConnector {
    let kind = SourceKind.slack
    /// The Reminders list Slack tasks live in. Rover's Reminders source leaves it out.
    nonisolated static let listTitle = "Slack"

    private(set) var workspace: String?
    private(set) var userName: String?
    private(set) var userID: String?
    /// The ID the Slack app signs in with: the organization's on Enterprise Grid, else the workspace's.
    private(set) var teamID: String?
    private(set) var reminderAccess: EKAuthorizationStatus
    /// Why the shortcut's messages couldn't be collected on the last refresh.
    private(set) var inboxProblem: String?

    private static let tokenAccount = "slack-user-token"
    private let defaults: UserDefaults
    private let http: HTTP
    private var token: String?
    @ObservationIgnored private let store = EKEventStore()

    init(defaults: UserDefaults = .rover, http: HTTP = HTTP(), loadToken: Bool = true) {
        self.defaults = defaults
        self.http = http
        workspace = defaults.string(forKey: "slack.workspace")
        userName = defaults.string(forKey: "slack.user")
        userID = defaults.string(forKey: "slack.userID")
        teamID = defaults.string(forKey: "slack.teamID")
        reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
        token = loadToken ? Keychain.get(Self.tokenAccount) : nil
    }

    /// Takes settings and the token changed on the other device (through iCloud).
    func reloadSettings() {
        workspace = defaults.string(forKey: "slack.workspace")
        userName = defaults.string(forKey: "slack.user")
        userID = defaults.string(forKey: "slack.userID")
        teamID = defaults.string(forKey: "slack.teamID")
        token = workspace == nil && userName == nil ? nil : Keychain.get(Self.tokenAccount)
    }

    static let remindersNeeded = "Slack tasks are kept in a Reminders list named \u{201C}Slack\u{201D}, so Rover needs access to Reminders. Allow it in Settings › Slack."

    var connection: ConnectionState {
        guard token != nil else { return .notConnected }
        guard reminderAccess == .fullAccess else { return .needsAttention(Self.remindersNeeded) }
        let who = [userName, workspace].compactMap { $0 }.joined(separator: " in ")
        return .connected(account: who.isEmpty ? "Slack" : who)
    }

    var warning: String? { inboxProblem }

    // MARK: - Connecting

    func connect(token rawToken: String) async throws {
        let token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("xoxp-") || token.hasPrefix("xoxe.xoxp-") else {
            throw SourceError.unsupported("Paste the User OAuth Token (it starts with xoxp-) from your Slack app's OAuth & Permissions page.")
        }
        let me = try await call("auth.test", form: [:], token: token)
        guard Keychain.set(token, for: Self.tokenAccount) else {
            throw SourceError.server("Rover couldn't save the token in your Keychain.")
        }
        self.token = token
        workspace = me.string("team")
        userName = me.string("user")
        userID = me.string("user_id")
        defaults.set(workspace, forKey: "slack.workspace")
        defaults.set(userName, forKey: "slack.user")
        defaults.set(userID, forKey: "slack.userID")
        rememberTeam(me)
        if reminderAccess != .fullAccess { try? await allowReminders() }
    }

    /// Asks for Reminders access, where Slack tasks are kept.
    func allowReminders() async throws {
        do {
            _ = try await store.requestFullAccessToReminders()
        } catch {
            throw SourceError.server("Rover couldn't ask for Reminders access: \(error.localizedDescription)")
        }
        refreshAuthorization()
        guard reminderAccess == .fullAccess else { throw SourceError.forbidden(RemindersConnector.deniedMessage) }
    }

    /// Re-reads the permission (it may have changed in System Settings).
    func refreshAuthorization() {
        reminderAccess = EKEventStore.authorizationStatus(for: .reminder)
    }

    /// Forgets the token. Slack tasks stay in Reminders.
    func disconnect() {
        Keychain.delete(Self.tokenAccount)
        token = nil
        workspace = nil
        userName = nil
        userID = nil
        teamID = nil
        inboxProblem = nil
        for key in ["slack.workspace", "slack.user", "slack.userID", "slack.teamID"] { defaults.removeObject(forKey: key) }
    }

    private func rememberTeam(_ me: [String: Any]) {
        teamID = [me.string("enterprise_id"), me.string("team_id")].compactMap { $0 }.first { !$0.isEmpty }
        defaults.set(teamID, forKey: "slack.teamID")
    }

    /// A message link that opens in the Slack app itself (slack://), when it's installed,
    /// rather than in the browser first. Slack documents slack:// links to channels; the
    /// message and thread_ts parameters, which jump to the message, are what its own app uses.
    func appURL(forMessage url: URL) -> URL {
        #if os(macOS)
        guard let teamID, let link = SlackMessageLink(url.absoluteString), let appURL = link.appURL(team: teamID),
              NSWorkspace.shared.urlForApplication(toOpen: appURL) != nil else { return url }
        return appURL
        #else
        return url // On iPhone, Slack's app already opens its own https links.
        #endif
    }

    // MARK: - The Slack list in Reminders

    nonisolated static func isSlackList(_ calendar: EKCalendar) -> Bool {
        calendar.title == listTitle
    }

    private func requireReminders() throws {
        refreshAuthorization()
        guard reminderAccess == .fullAccess else { throw SourceError.unauthorized(.slack, Self.remindersNeeded) }
    }

    /// The Slack list, in the account new reminders go to (iCloud, usually). Made when first needed.
    private func slackList(creating: Bool) throws -> EKCalendar? {
        let home = store.defaultCalendarForNewReminders()?.source
        let lists = store.calendars(for: .reminder).filter(Self.isSlackList)
        if let list = lists.first(where: { $0.source == home }) ?? lists.first { return list }
        guard creating else { return nil }
        guard let source = home ?? store.sources.first(where: { $0.sourceType == .calDAV }) else {
            throw SourceError.server("Rover couldn't find a Reminders account to keep Slack tasks in.")
        }
        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = Self.listTitle
        list.source = source
        do {
            try store.saveCalendar(list, commit: true)
        } catch {
            throw SourceError.server("Reminders didn't make the Slack list: \(error.localizedDescription)")
        }
        return list
    }

    // MARK: - Reading

    func fetchAll() async throws -> [TaskItem] {
        try requireReminders()
        await collectInbox()
        if teamID == nil, token != nil, let me = try? await call("auth.test", form: [:]) { rememberTeam(me) }
        guard let list = try slackList(creating: false) else { return [] }
        let open = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: [list])
        let done = store.predicateForCompletedReminders(withCompletionDateStarting: .now.addingTimeInterval(-14 * 24 * 3600),
                                                        ending: .now, calendars: [list])
        return await Self.items(in: store, matching: open) + Self.items(in: store, matching: done)
    }

    func fetch(_ id: TaskID) async throws -> TaskItem? {
        try requireReminders()
        return (store.calendarItem(withIdentifier: id.itemID) as? EKReminder).map(Self.item(from:))
    }

    nonisolated private static func items(in store: EKEventStore, matching predicate: NSPredicate) async -> [TaskItem] {
        await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { continuation.resume(returning: ($0 ?? []).map(item(from:))) }
        }
    }

    /// Saves messages sent with the shortcut as Slack tasks, then tells the Worker they're saved.
    /// One already saved (by Rover on your other device) isn't saved twice.
    private func collectInbox() async {
        guard let token else { return }
        let inbox = SlackInbox(http: http, token: token)
        do {
            let messages = try await inbox.waiting()
            if !messages.isEmpty {
                guard let list = try slackList(creating: true) else { return }
                let saved = await Self.items(in: store, matching: store.predicateForReminders(in: [list]))
                var known = Set(saved.compactMap(\.messageURL))
                for message in messages where !known.contains(message.link) {
                    let reminder = EKReminder(eventStore: store)
                    reminder.calendar = list
                    reminder.title = message.title
                    reminder.dueDateComponents = message.due?.value.map(RemindersConnector.components(for:))
                    reminder.notes = SlackNote.compose(text: message.text, author: message.author, channel: message.channel, link: message.link)
                    reminder.url = message.link
                    try store.save(reminder, commit: false)
                    known.insert(message.link)
                }
                try store.commit()
                try await inbox.done(messages.map(\.id))
            }
            inboxProblem = nil
        } catch {
            store.reset()
            inboxProblem = "Messages added with Slack's shortcut couldn't be collected. \(SourceError.from(error, source: .slack).localizedDescription)"
        }
    }

    nonisolated static func item(from reminder: EKReminder) -> TaskItem {
        let note = SlackNote(parsing: reminder.notes)
        return TaskItem(
            id: TaskID(source: .slack, itemID: reminder.calendarItemIdentifier),
            title: reminder.title ?? "",
            isCompleted: reminder.isCompleted,
            completedAt: reminder.completionDate,
            due: RemindersConnector.due(from: reminder.dueDateComponents),
            container: note.channel.map { "#\($0)" },
            containerID: reminder.calendar?.calendarIdentifier,
            notes: note.body.map(Markdown.escape),
            messageURL: reminder.url.flatMap { SlackMessageLink($0.absoluteString)?.url } ?? note.link,
            sourceUpdatedAt: reminder.lastModifiedDate,
            alertsItself: reminder.hasAlarms ? true : nil,
            capabilities: Capabilities(dueTime: true, editAssignee: .no("Slack tasks aren't assigned to anyone."))
        )
    }

    // MARK: - Writing

    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem {
        try requireReminders()
        guard let reminder = store.calendarItem(withIdentifier: item.id.itemID) as? EKReminder else {
            throw SourceError.notFound("This Slack task no longer exists. It may have been deleted in Reminders.")
        }
        if let title = change.title { reminder.title = title }
        if let due = change.due { reminder.dueDateComponents = due.value.map(RemindersConnector.components(for:)) }
        if let completed = change.completed { reminder.isCompleted = completed }
        do {
            try store.save(reminder, commit: true)
        } catch {
            store.reset()
            throw SourceError.server("Reminders didn't save the change: \(error.localizedDescription)")
        }
        return Self.item(from: reminder)
    }

    func createTargets() async throws -> [CreateTarget] {
        try requireReminders()
        return [CreateTarget(source: .slack, id: Self.listTitle, name: Self.listTitle)]
    }

    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm {
        CreateForm(supportsDue: true, supportsDueTime: true, supportsMessageLink: true)
    }

    func create(_ task: NewTask) async throws -> TaskItem {
        try requireReminders()
        guard let list = try slackList(creating: true) else { throw SourceError.server("Rover couldn't make the Slack list in Reminders.") }
        let link = task.messageURL ?? task.link
        var text = task.notes
        var author: String?
        if let message = link.flatMap({ SlackMessageLink($0.absoluteString) }), let read = try? await self.message(message) {
            text = text ?? read.text
            author = read.author
        }
        let reminder = EKReminder(eventStore: store)
        reminder.calendar = list
        reminder.title = task.title
        reminder.dueDateComponents = task.due.map(RemindersConnector.components(for:))
        reminder.notes = SlackNote.compose(text: text, author: author, channel: nil, link: link)
        reminder.url = link
        do {
            try store.save(reminder, commit: true)
        } catch {
            throw SourceError.server("Reminders didn't save the Slack task: \(error.localizedDescription)")
        }
        return Self.item(from: reminder)
    }

    // MARK: - Messages

    /// The text of a message, to suggest a title for a task made from it.
    func messageText(_ link: SlackMessageLink) async throws -> String {
        SlackText.title(fromMessage: try await message(link).text)
    }

    /// A message's text (readable, without Slack's markup) and its author's name.
    private func message(_ link: SlackMessageLink) async throws -> (text: String, author: String?) {
        var form = ["channel": link.channel, "latest": link.ts, "oldest": link.ts, "inclusive": "true", "limit": "1"]
        let method: String
        if let thread = link.threadTS, thread != link.ts {
            method = "conversations.replies"
            form["ts"] = thread
        } else {
            method = "conversations.history"
        }
        do {
            let response = try await call(method, form: form)
            let message = response.array("messages").first { $0.string("ts") == link.ts } ?? response.array("messages").first
            guard let text = message?.string("text") else {
                throw SourceError.notFound("Slack didn't return that message.")
            }
            var author = message?.string("username")
            if let user = message?.string("user"), let info = try? await call("users.info", form: ["user": user]).dict("user") {
                author = [info.dict("profile")?.string("real_name"), info.string("real_name"), info.string("name")]
                    .compactMap { $0 }.first { !$0.isEmpty }
            }
            return (SlackText.plain(text).trimmingCharacters(in: .whitespacesAndNewlines), author)
        } catch SourceError.notFound {
            throw SourceError.notFound("Rover can't read that message. Check that you're in the channel and that Rover's Slack app has the history permissions.")
        }
    }

    // MARK: - HTTP

    private func call(_ method: String, form: [String: String], token: String? = nil) async throws -> [String: Any] {
        guard let token = token ?? self.token else { throw SourceError.notConnected(.slack) }
        var request = URLRequest(url: URL(string: "https://slack.com/api/\(method)")!)
        request.httpMethod = "POST"
        var components = URLComponents()
        components.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let response: HTTP.Response
        do {
            response = try await http.send(request)
        } catch {
            throw SourceError.from(error, source: .slack)
        }
        if response.status == 429 { throw SourceError.rateLimited(.slack, retryAfter: response.retryAfter) }
        guard (200..<300).contains(response.status) else {
            throw SourceError.server("Slack had a problem (HTTP \(response.status)). Try again shortly.")
        }
        let body = try response.json()
        if body.bool("ok") == true { return body }
        throw Self.error(code: body.string("error") ?? "unknown_error", needed: body.string("needed"))
    }

    nonisolated static func error(code: String, needed: String?) -> SourceError {
        switch code {
        case "invalid_auth", "not_authed", "account_inactive", "token_revoked", "token_expired":
            return .unauthorized(.slack, "Slack didn't accept Rover's token. It may have expired or been revoked. Reconnect Slack in Settings.")
        case "missing_scope":
            return .forbidden("Rover's Slack app is missing a permission\(needed.map { " (\($0))" } ?? ""). Add it in the app's settings, reinstall the app, and reconnect.")
        case "channel_not_found", "not_in_channel", "message_not_found", "thread_not_found":
            return .notFound("Slack couldn't find that message.")
        case "ratelimited":
            return .rateLimited(.slack, retryAfter: nil)
        default:
            return .server("Slack returned an error: \(code).")
        }
    }
}

/// A Slack task's notes in Reminders: the message, who wrote it and where, and its link, so the
/// task reads well in the Reminders app too. Rover reads the channel and link back out of them.
///
///     Can you check the staging certs before Friday?
///
///     From Jane Doe in #platform
///     https://acme.slack.com/archives/C0123/p1700000000123456
nonisolated struct SlackNote: Equatable, Sendable {
    var body: String?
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

    init(body: String? = nil, channel: String? = nil, link: URL? = nil) {
        self.body = body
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
        if let last = lines.last?.trimmingCharacters(in: .whitespaces), last.hasPrefix("From ") || last.hasPrefix("In #") {
            if let mark = last.range(of: "#", options: .backwards), last[..<mark.lowerBound].hasSuffix("in ") || last[..<mark.lowerBound].hasSuffix("In ") {
                channel = String(last[mark.upperBound...])
            }
            lines.removeLast()
        }
        let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        self.body = body.isEmpty ? nil : body
    }
}
