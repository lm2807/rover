#if os(macOS)
import AppKit
#endif
import Foundation
import Observation

/// Slack tasks: Slack messages you want to act on, kept by the rover-slack Worker (worker/) so a
/// change on one device shows on the other within a second or so. Slack itself never changes.
/// They come from Slack's "Add to Rover" message shortcut (which saves them in the Worker) or from
/// a message link in New Task. The Slack token reads a linked message's text and author, and
/// proves to the Worker that Rover is yours.
@MainActor
@Observable
final class SlackConnector: SourceConnector {
    let kind = SourceKind.slack

    private(set) var workspace: String?
    private(set) var userName: String?
    private(set) var userID: String?
    /// The ID the Slack app signs in with: the organization's on Enterprise Grid, else the workspace's.
    private(set) var teamID: String?
    /// Why Slack tasks couldn't be moved out of the old Reminders list on the last refresh.
    private(set) var importProblem: String?
    /// Called when the Worker says a Slack task changed (or the live connection was made).
    var onLiveChange: (() -> Void)? {
        get { live.onChange }
        set { live.onChange = newValue }
    }

    private static let tokenAccount = "slack-user-token"
    /// This iPhone gets due alerts for Slack tasks pushed by the Worker, so Rover doesn't schedule its own.
    /// Per device (not synced): the Mac keeps alerting by itself.
    nonisolated static let pushesKey = "slack.pushesDueAlerts"
    private let defaults: UserDefaults
    private let http: HTTP
    private var token: String? {
        didSet { updateLive() }
    }
    /// Moves the old Reminders list's tasks on refresh (the app does; Siri, the widget and the share sheet don't).
    private let movesReminders: Bool
    @ObservationIgnored private let live = SlackLive()
    @ObservationIgnored private var wantsLive = false

    init(defaults: UserDefaults = .rover, http: HTTP = HTTP(), loadToken: Bool = true, movesReminders: Bool = false) {
        self.defaults = defaults
        self.http = http
        workspace = defaults.string(forKey: "slack.workspace")
        userName = defaults.string(forKey: "slack.user")
        userID = defaults.string(forKey: "slack.userID")
        teamID = defaults.string(forKey: "slack.teamID")
        self.movesReminders = movesReminders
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

    var connection: ConnectionState {
        guard token != nil else { return .notConnected }
        let who = [userName, workspace].compactMap { $0 }.joined(separator: " in ")
        return .connected(account: who.isEmpty ? "Slack" : who)
    }

    var warning: String? { importProblem }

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
    }

    /// Forgets the token. Slack tasks stay in the Worker.
    func disconnect() {
        Keychain.delete(Self.tokenAccount)
        defaults.removeObject(forKey: Self.pushesKey)
        token = nil
        workspace = nil
        userName = nil
        userID = nil
        teamID = nil
        importProblem = nil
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

    // MARK: - Live

    /// Keeps a connection to the Worker open while there's a token, so changes show at once.
    func goLive() {
        wantsLive = true
        updateLive()
    }

    func stopLive() {
        wantsLive = false
        live.stop()
    }

    private func updateLive() {
        guard wantsLive, let request = token.map({ SlackTaskServer(http: http, token: $0) })?.liveRequest else {
            live.stop()
            return
        }
        live.start(request)
    }

    // MARK: - Reading

    private func server() throws -> SlackTaskServer {
        guard let token else { throw SourceError.notConnected(.slack) }
        return SlackTaskServer(http: http, token: token)
    }

    func fetchAll() async throws -> [TaskItem] {
        let server = try server()
        if teamID == nil, let me = try? await call("auth.test", form: [:]) { rememberTeam(me) }
        if movesReminders {
            do {
                try await SlackReminderImport.run(server)
                importProblem = nil
            } catch {
                importProblem = "Rover couldn't move your Slack tasks out of the Slack list in Reminders yet; it'll try again. \(SourceError.from(error, source: .slack).localizedDescription)"
            }
        }
        return try await server.all().map(item(from:))
    }

    func fetch(_ id: TaskID) async throws -> TaskItem? {
        try await server().task(id.itemID).map(item(from:))
    }

    /// The task, marked as alerting by itself when the Worker pushes this iPhone its due alerts.
    private func item(from task: SlackTaskRecord) -> TaskItem {
        var item = Self.item(from: task)
        if defaults.bool(forKey: Self.pushesKey) { item.alertsItself = true }
        return item
    }

    // MARK: - Push

    /// A reminder or Jira issue changed: the Worker wakes Rover on the iPhone in the background to
    /// update its badge (Slack tasks need no help; the Worker sees those change itself).
    func wakeOtherDevices() async {
        try? await server().wakeOtherDevices()
    }

    /// Gives the Worker this iPhone's push token (from APNs) and time zone, so it alerts when a
    /// Slack task comes due even if Rover here hasn't run since the task was added.
    func registerDevice(_ deviceToken: Data) async {
        guard let server = try? server() else { return }
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        #if DEBUG
        let environment = "sandbox"
        #else
        let environment = "production"   // The Worker switches to the sandbox when Apple says so.
        #endif
        do {
            try await server.registerDevice(token: hex, environment: environment, timeZone: TimeZone.current.identifier)
            defaults.set(true, forKey: Self.pushesKey)
        } catch {
            // Rover keeps scheduling its own alerts for Slack tasks until this works.
            defaults.set(false, forKey: Self.pushesKey)
        }
    }

    nonisolated static func item(from task: SlackTaskRecord) -> TaskItem {
        TaskItem(
            id: TaskID(source: .slack, itemID: task.id),
            title: task.title,
            isCompleted: task.completed,
            completedAt: task.completedAt.map { Date(timeIntervalSince1970: $0) },
            due: task.due?.value,
            container: task.channel.map { "#\($0)" },
            notes: task.text.map(Markdown.escape),
            messageURL: task.link.flatMap { SlackMessageLink($0.absoluteString)?.url } ?? task.link,
            sourceUpdatedAt: Date(timeIntervalSince1970: task.updatedAt),
            capabilities: Capabilities(dueTime: true, editAssignee: .no("Slack tasks aren't assigned to anyone."))
        )
    }

    // MARK: - Writing

    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem {
        var body: [String: Any] = [:]
        if let title = change.title { body["title"] = title }
        if let due = change.due { body["due"] = due.value.map { SlackTaskRecord.WireDue(due: $0).json as Any } ?? NSNull() }
        if let completed = change.completed { body["completed"] = completed }
        guard !body.isEmpty else { return item }
        return Self.item(from: try await server().update(item.id.itemID, body))
    }

    func createTargets() async throws -> [CreateTarget] {
        _ = try server()
        return [CreateTarget(source: .slack, id: SlackReminderImport.listTitle, name: "Slack")]
    }

    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm {
        CreateForm(supportsDue: true, supportsDueTime: true, supportsMessageLink: true)
    }

    func create(_ task: NewTask) async throws -> TaskItem {
        let server = try server()
        let link = task.messageURL ?? task.link
        var text = task.notes
        var author: String?
        if let message = link.flatMap({ SlackMessageLink($0.absoluteString) }), let read = try? await self.message(message) {
            text = text ?? read.text
            author = read.author
        }
        let draft = SlackTaskDraft(title: task.title, text: text, link: link, author: author, due: task.due)
        return Self.item(from: try await server.create(draft))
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
            return (SlackText.plain(text, names: await names(in: text)).trimmingCharacters(in: .whitespacesAndNewlines), author)
        } catch SourceError.notFound {
            throw SourceError.notFound("Rover can't read that message. Check that you're in the channel and that Rover's Slack app has the history permissions.")
        }
    }

    /// The names of the people a message mentions, so its task reads "@dan" rather than "@someone".
    /// Someone Slack won't look up is left out and stays @someone.
    private func names(in text: String) async -> [String: String] {
        var names: [String: String] = [:]
        for id in SlackText.mentioned(text).prefix(20) {
            if let user = try? await call("users.info", form: ["user": id]).dict("user"), let name = SlackText.shownName(user) {
                names[id] = name
            }
        }
        return names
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
