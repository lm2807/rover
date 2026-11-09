import Foundation
import Observation

/// A Slack List Rover follows. Slack has no API that lists your Lists, so you add each by its link.
nonisolated struct SlackListRef: Codable, Hashable, Sendable, Identifiable {
    var id: String
    var title: String
    var permalink: URL?
}

/// Slack Lists through the public Lists API (slackLists.*), with a user token
/// from your own Slack app. List items are real Slack items: completing or
/// editing one changes it in Slack. Messages are never tasks by themselves;
/// "Add from a message" creates a List item that links to the message.
@MainActor
@Observable
final class SlackConnector: SourceConnector {
    let kind = SourceKind.slack

    private(set) var workspace: String?
    private(set) var userName: String?
    /// Your Slack member ID (U…), so the message shortcut can tell it's you.
    private(set) var userID: String?
    /// Assign List items to you when they show up unassigned (made in Rover or in Slack).
    var autoAssignToMe: Bool {
        didSet { defaults.set(autoAssignToMe, forKey: "slack.autoAssign") }
    }
    /// Item IDs seen in each List, so a refresh can tell which items are new.
    private var knownItems: [String: Set<String>]
    /// New, unassigned items from the last fetch, waiting for `automaticChanges`.
    private var newUnassigned: [TaskID] = []
    /// Called after Disconnect, so the message shortcut stops too.
    var onDisconnect: (() -> Void)?
    private(set) var lists: [SlackListRef]
    /// Lists that couldn't be read on the last refresh, by ID.
    private(set) var listErrors: [String: String] = [:]

    private static let tokenAccount = "slack-user-token"
    private let defaults: UserDefaults
    private let http: HTTP
    private var token: String?
    private var schemas: [String: SlackListSchema] = [:]
    /// Workspace members by ID, read once per session (users:read).
    private var directoryCache: [String: Person]?

    init(defaults: UserDefaults = .rover, http: HTTP = HTTP(), loadToken: Bool = true) {
        self.defaults = defaults
        self.http = http
        workspace = defaults.string(forKey: "slack.workspace")
        userName = defaults.string(forKey: "slack.user")
        userID = defaults.string(forKey: "slack.userID")
        autoAssignToMe = defaults.object(forKey: "slack.autoAssign") as? Bool ?? true
        knownItems = (defaults.dictionary(forKey: "slack.knownItems") as? [String: [String]] ?? [:]).mapValues(Set.init)
        lists = (defaults.data(forKey: "slack.lists")).flatMap { try? JSONDecoder().decode([SlackListRef].self, from: $0) } ?? []
        token = loadToken ? Keychain.get(Self.tokenAccount) : nil
    }

    /// Takes settings and the token changed on the other device (through iCloud).
    func reloadSettings() {
        workspace = defaults.string(forKey: "slack.workspace")
        userName = defaults.string(forKey: "slack.user")
        userID = defaults.string(forKey: "slack.userID")
        let assign = defaults.object(forKey: "slack.autoAssign") as? Bool ?? true
        if assign != autoAssignToMe { autoAssignToMe = assign }
        knownItems = (defaults.dictionary(forKey: "slack.knownItems") as? [String: [String]] ?? [:]).mapValues(Set.init)
        lists = (defaults.data(forKey: "slack.lists")).flatMap { try? JSONDecoder().decode([SlackListRef].self, from: $0) } ?? []
        schemas = schemas.filter { id, _ in lists.contains { $0.id == id } }
        token = workspace == nil && userName == nil ? nil : Keychain.get(Self.tokenAccount)
    }

    var connection: ConnectionState {
        guard token != nil else { return .notConnected }
        let who = [userName, workspace].compactMap { $0 }.joined(separator: " in ")
        return .connected(account: who.isEmpty ? "Slack" : who)
    }

    var warning: String? {
        guard !listErrors.isEmpty else { return nil }
        return listErrors.count == 1 ? "1 Slack List couldn't be read." : "\(listErrors.count) Slack Lists couldn't be read."
    }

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
    }

    /// Your member ID, asked of Slack once if Rover connected before it kept it.
    func myUserID() async throws -> String {
        if let userID { return userID }
        guard let id = try await call("auth.test", form: [:]).string("user_id") else {
            throw SourceError.server("Slack didn't say who you are.")
        }
        userID = id
        defaults.set(id, forKey: "slack.userID")
        return id
    }

    /// A message's link, from Slack (which knows about threads), or nil if Slack won't say.
    func permalink(channel: String, ts: String) async -> URL? {
        let response = try? await call("chat.getPermalink", form: ["channel": channel, "message_ts": ts])
        return response?.string("permalink").flatMap(URL.init(string:))
    }

    func canAssign(listID: String) async throws -> Bool {
        try await schema(for: listID).assignee != nil
    }

    /// Adds a List by its link (or ID) after checking Rover can read it.
    func addList(_ link: String) async throws {
        guard let id = SlackListLink.listID(from: link) else {
            throw SourceError.unsupported("That doesn't look like a Slack List link. In Slack, open the List and choose Copy link.")
        }
        guard !lists.contains(where: { $0.id == id }) else { return }
        let page = try await call("slackLists.items.list", json: ["list_id": id, "limit": 1, "include_list": true])
        let list = page.dict("list") ?? [:]
        lists.append(SlackListRef(id: id, title: Self.title(of: list) ?? "Slack List",
                                  permalink: list.string("permalink").flatMap(URL.init(string:))))
        schemas[id] = SlackListSchema(list: list)
        saveLists()
    }

    func removeList(_ id: String) {
        lists.removeAll { $0.id == id }
        knownItems[id] = nil
        saveKnownItems()
        listErrors[id] = nil
        saveLists()
    }

    func disconnect() {
        Keychain.delete(Self.tokenAccount)
        token = nil
        workspace = nil
        userName = nil
        userID = nil
        lists = []
        schemas = [:]
        knownItems = [:]
        newUnassigned = []
        directoryCache = nil
        listErrors = [:]
        for key in ["slack.workspace", "slack.user", "slack.userID", "slack.lists", "slack.knownItems"] { defaults.removeObject(forKey: key) }
        onDisconnect?()
    }

    private func saveLists() {
        defaults.set(try? JSONEncoder().encode(lists), forKey: "slack.lists")
    }

    private static func title(of list: [String: Any]) -> String? {
        [list.string("title"), list.string("name")].compactMap { $0 }.first { !$0.isEmpty }
    }

    // MARK: - Reading

    func fetchAll() async throws -> [TaskItem] {
        var items: [TaskItem] = []
        var firstError: Error?
        for ref in lists {
            do {
                let (listItems, ids) = try await fetchList(ref)
                // Only a List Rover has read before can have new items; one just added is left as it is.
                if let known = knownItems[ref.id] {
                    newUnassigned += listItems.filter {
                        !known.contains(Self.split($0.id).row) && $0.assignees == [] && !$0.isCompleted
                    }.map(\.id)
                }
                knownItems[ref.id] = ids
                items += listItems
                listErrors[ref.id] = nil
            } catch {
                let error = SourceError.from(error, source: .slack)
                if error.isAuthProblem || error == .offline { throw error }
                listErrors[ref.id] = error.localizedDescription
                firstError = firstError ?? error
            }
        }
        saveKnownItems()
        // Every list failed: say so rather than showing an empty Slack.
        if let firstError, items.isEmpty, listErrors.count == lists.count { throw firstError }
        return await named(items)
    }

    private func saveKnownItems() {
        defaults.set(knownItems.mapValues { Array($0).sorted() }, forKey: "slack.knownItems")
    }

    func automaticChanges() async -> [TaskID: TaskChange] {
        let ids = newUnassigned
        newUnassigned = []
        guard autoAssignToMe, !ids.isEmpty, let me = await currentPerson() else { return [:] }
        return Dictionary(ids.map { ($0, TaskChange(assignee: .set(me))) }) { first, _ in first }
    }

    /// Fills in assignees' names. Without users:read they stay "Slack member".
    private func named(_ items: [TaskItem]) async -> [TaskItem] {
        guard items.contains(where: { !($0.assignees ?? []).isEmpty }),
              let directory = try? await directory() else { return items }
        return items.map { item in
            var item = item
            item.assignees = item.assignees?.map { directory[$0.id] ?? $0 }
            return item
        }
    }

    private func directory() async throws -> [String: Person] {
        if let directoryCache { return directoryCache }
        var people: [String: Person] = [:]
        var cursor: String?
        repeat {
            var form = ["limit": "200"]
            if let cursor { form["cursor"] = cursor }
            let page = try await call("users.list", form: form)
            for member in page.array("members") {
                guard let id = member.string("id"), id != "USLACKBOT",
                      member.bool("deleted") != true, member.bool("is_bot") != true else { continue }
                let profile = member.dict("profile") ?? [:]
                let real = [profile.string("real_name"), member.string("real_name")].compactMap { $0 }.first { !$0.isEmpty }
                let handle = [profile.string("display_name"), member.string("name")].compactMap { $0 }.first { !$0.isEmpty }
                people[id] = Person(id: id, name: real ?? handle ?? id, detail: handle.map { "@\($0)" })
            }
            cursor = page.dict("response_metadata")?.string("next_cursor").flatMap { $0.isEmpty ? nil : $0 }
        } while cursor != nil
        directoryCache = people
        return people
    }

    /// Members whose name or handle starts with what's been typed.
    func people(matching query: String, for item: TaskItem) async throws -> [Person] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return [] }
        let matches = try await directory().values.filter { person in
            let words = person.name.lowercased().split(separator: " ").map(String.init) + [person.name.lowercased()]
            return words.contains { $0.hasPrefix(needle) }
                || (person.detail?.lowercased().dropFirst().hasPrefix(needle) ?? false)
        }
        return Array(matches.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }.prefix(10))
    }

    func currentPerson() async -> Person? {
        guard let id = try? await myUserID() else { return nil }
        return (try? await directory())?[id] ?? Person(id: id, name: userName ?? "Me")
    }

    /// The items to show, and the IDs of every item in the List (for spotting new ones).
    private func fetchList(_ ref: SlackListRef) async throws -> ([TaskItem], Set<String>) {
        var items: [TaskItem] = []
        var ids = Set<String>()
        var cursor: String?
        var schema = schemas[ref.id] ?? SlackListSchema()
        var title = ref.title
        let recentCutoff = Date.now.addingTimeInterval(-14 * 24 * 3600)
        repeat {
            var body: [String: Any] = ["list_id": ref.id, "limit": 1000]
            if let cursor { body["cursor"] = cursor } else { body["include_list"] = true }
            let page = try await call("slackLists.items.list", json: body)
            if let list = page.dict("list") {
                schema = SlackListSchema(list: list)
                schemas[ref.id] = schema
                title = Self.title(of: list) ?? title
                updateRef(ref.id, title: title, permalink: list.string("permalink").flatMap(URL.init(string:)))
            }
            for record in page.array("items") {
                if let id = record.string("id") { ids.insert(id) }
                guard let item = Self.item(from: record, listID: ref.id, listTitle: title, permalink: ref.permalink, schema: schema) else { continue }
                // Like the other sources: open items, plus ones finished in the last two weeks.
                if item.isCompleted, (item.sourceUpdatedAt ?? .distantPast) < recentCutoff { continue }
                items.append(item)
            }
            cursor = page.dict("response_metadata")?.string("next_cursor").flatMap { $0.isEmpty ? nil : $0 }
        } while cursor != nil
        return (items, ids)
    }

    private func updateRef(_ id: String, title: String, permalink: URL?) {
        guard let index = lists.firstIndex(where: { $0.id == id }) else { return }
        let updated = SlackListRef(id: id, title: title, permalink: permalink ?? lists[index].permalink)
        if lists[index] != updated {
            lists[index] = updated
            saveLists()
        }
    }

    func fetch(_ id: TaskID) async throws -> TaskItem? {
        let (listID, rowID) = Self.split(id)
        do {
            let response = try await call("slackLists.items.info", json: ["list_id": listID, "id": rowID])
            let list = response.dict("list") ?? [:]
            let schema = SlackListSchema(list: list)
            schemas[listID] = schema
            let ref = lists.first { $0.id == listID }
            let item = Self.item(from: response.dict("record") ?? [:], listID: listID,
                                 listTitle: Self.title(of: list) ?? ref?.title ?? "Slack List",
                                 permalink: list.string("permalink").flatMap(URL.init(string:)) ?? ref?.permalink, schema: schema)
            return await named(item.map { [$0] } ?? []).first
        } catch SourceError.notFound {
            return nil
        }
    }

    static func split(_ id: TaskID) -> (list: String, row: String) {
        let parts = id.itemID.split(separator: "/", maxSplits: 1).map(String.init)
        return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
    }

    nonisolated static func item(from record: [String: Any], listID: String, listTitle: String,
                                 permalink: URL?, schema: SlackListSchema) -> TaskItem? {
        guard let rowID = record.string("id") else { return nil }
        let messageURL = SlackListSchema.messageURL(SlackListSchema.field(record, schema.message))
            ?? SlackListSchema.linkURL(SlackListSchema.field(record, schema.link)).flatMap { SlackMessageLink($0.absoluteString)?.url }
        let updated = record.string("updated_timestamp").flatMap(TimeInterval.init).map { Date(timeIntervalSince1970: $0) }
        let isCompleted = SlackListSchema.bool(SlackListSchema.field(record, schema.completed))
        let title = SlackListSchema.text(SlackListSchema.field(record, schema.title))
        return TaskItem(
            id: TaskID(source: .slack, itemID: "\(listID)/\(rowID)"),
            title: (title?.isEmpty == false ? title : nil) ?? "Untitled",
            isCompleted: isCompleted,
            // Slack doesn't say when an item was completed; its last change is the closest it offers (used only for sorting).
            completedAt: isCompleted ? updated : nil,
            due: SlackListSchema.day(SlackListSchema.field(record, schema.due)).map { Due(day: $0) },
            container: listTitle,
            containerID: listID,
            // Names come from the member directory afterwards (see `named`).
            assignees: schema.assignee == nil ? nil
                : SlackListSchema.userIDs(SlackListSchema.field(record, schema.assignee)).map { Person(id: $0, name: "Slack member") },
            // Slack doesn't document links to single List items, so Open goes to the List.
            openURL: permalink,
            messageURL: messageURL,
            sourceUpdatedAt: updated,
            capabilities: schema.capabilities
        )
    }

    // MARK: - Writing

    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem {
        let (listID, rowID) = Self.split(item.id)
        guard let schema = schemas[listID] else { throw SourceError.server("Rover hasn't read this List yet. Refresh and try again.") }
        if change.completed != nil, let reason = schema.capabilities.complete.reason { throw SourceError.unsupported(reason) }
        if change.due != nil, let reason = schema.capabilities.editDue.reason { throw SourceError.unsupported(reason) }
        if change.assignee != nil, let reason = schema.capabilities.editAssignee.reason { throw SourceError.unsupported(reason) }
        let cells = schema.cells(title: change.title, completed: change.completed, due: change.due,
                                 assignees: change.assignee?.ids).map { cell in
            cell.merging(["row_id": rowID]) { $1 }
        }
        if !cells.isEmpty {
            _ = try await call("slackLists.items.update", json: ["list_id": listID, "cells": cells])
        }
        guard let confirmed = try await fetch(item.id) else {
            throw SourceError.notFound("Slack saved the change, but the item is no longer in the List.")
        }
        return confirmed
    }

    func createTargets() async throws -> [CreateTarget] {
        lists.map { CreateTarget(source: .slack, id: $0.id, name: $0.title) }
    }

    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm {
        let schema = try await schema(for: target.id)
        var blockers: [String] = []
        if schema.title == nil { blockers.append("Rover couldn't find this List's title column.") }
        return CreateForm(
            supportsDue: schema.due != nil,
            supportsMessageLink: schema.message != nil || schema.link != nil,
            blockers: blockers,
            note: schema.completed == nil ? "This List has no Completed column, so Rover can't complete items in it." : nil
        )
    }

    private func schema(for listID: String) async throws -> SlackListSchema {
        if let schema = schemas[listID] { return schema }
        let page = try await call("slackLists.items.list", json: ["list_id": listID, "limit": 1, "include_list": true])
        let schema = SlackListSchema(list: page.dict("list") ?? [:])
        schemas[listID] = schema
        return schema
    }

    func create(_ task: NewTask) async throws -> TaskItem {
        let schema = try await schema(for: task.target.id)
        var assignees = task.assigneeIDs
        if assignees.isEmpty, autoAssignToMe, schema.assignee != nil, let me = try? await myUserID() { assignees = [me] }
        let fields = schema.cells(title: task.title, due: task.due.map { .set($0) }, messageURL: task.messageURL,
                                   assignees: assignees.isEmpty ? nil : assignees)
        let response = try await call("slackLists.items.create", json: ["list_id": task.target.id, "initial_fields": fields])
        let ref = lists.first { $0.id == task.target.id }
        guard let record = response.dict("item"),
              let item = Self.item(from: record, listID: task.target.id, listTitle: ref?.title ?? task.target.name,
                                   permalink: ref?.permalink, schema: schema) else {
            throw SourceError.server("Slack created the item but Rover couldn't read it. Refresh to see it.")
        }
        knownItems[task.target.id, default: []].insert(Self.split(item.id).row)
        saveKnownItems()
        return (await named([item])).first ?? item
    }

    /// The text of a message, to suggest a title for a task made from it.
    func messageText(_ link: SlackMessageLink) async throws -> String {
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
            return SlackText.title(fromMessage: text)
        } catch SourceError.notFound {
            throw SourceError.notFound("Rover can't read that message. Check that you're in the channel and that Rover's Slack app has the history permissions.")
        }
    }

    // MARK: - HTTP

    private func call(_ method: String, json: [String: Any]) async throws -> [String: Any] {
        guard let token else { throw SourceError.notConnected(.slack) }
        let request = try URLRequest(url: URL(string: "https://slack.com/api/\(method)")!, method: "POST", json: json)
        return try await send(request, token: token)
    }

    private func call(_ method: String, form: [String: String], token: String? = nil) async throws -> [String: Any] {
        guard let token = token ?? self.token else { throw SourceError.notConnected(.slack) }
        var request = URLRequest(url: URL(string: "https://slack.com/api/\(method)")!)
        request.httpMethod = "POST"
        var components = URLComponents()
        components.queryItems = form.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        request.httpBody = Data((components.percentEncodedQuery ?? "").utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        return try await send(request, token: token)
    }

    private func send(_ request: URLRequest, token: String) async throws -> [String: Any] {
        var request = request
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
        case "list_not_found":
            return .notFound("Slack couldn't find that List, or you don't have access to it.")
        case "record_not_found", "record_deleted", "row_not_found":
            return .notFound("That item no longer exists in the Slack List.")
        case "channel_not_found", "not_in_channel", "message_not_found", "thread_not_found":
            return .notFound("Slack couldn't find that message.")
        case "access_denied", "permission_denied", "team_access_not_granted", "restricted_action":
            return .forbidden("Slack says you don't have permission to do that in this List.")
        case "invalid_input_type", "invalid_column_id", "invalid_arguments":
            return .server("Slack didn't accept one of the values Rover sent (\(code)).")
        case "uneditable_column":
            return .unsupported("Slack won't let Rover edit that column.")
        case "paid_only", "feature_not_enabled", "not_allowed":
            return .unsupported("Slack Lists need a paid Slack plan, and your workspace has to allow them.")
        case "ratelimited":
            return .rateLimited(.slack, retryAfter: nil)
        default:
            return .server("Slack returned an error: \(code).")
        }
    }
}
