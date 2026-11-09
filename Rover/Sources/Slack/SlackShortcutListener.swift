import Foundation
import Observation

/// The "Add to Rover" message shortcut in Slack. Rover hears it over Slack's
/// Socket Mode: a connection Rover opens out to Slack, so there's no server.
/// The flip side is that it only works while Rover is open on this Mac; when
/// it isn't, Slack says the app didn't respond.
@MainActor
@Observable
final class SlackShortcutListener {
    enum State: Equatable {
        case off
        case connecting
        case ready
        case failed(String)
    }

    static let callbackID = SlackSettings.shortcutCallbackID
    private static let tokenAccount = "slack-app-token"

    private(set) var state: State = .off
    /// What happened the last time the shortcut was used, shown in Settings.
    private(set) var lastResult: String?
    /// The List the shortcut adds to. Nil means the first List.
    var listID: String? {
        didSet { defaults.set(listID, forKey: "slack.shortcutList") }
    }

    private let slack: SlackConnector
    private weak var store: TaskStore?
    private let defaults: UserDefaults
    private let http = HTTP()
    private var appToken: String?
    private var loop: Task<Void, Never>?
    private var socket: URLSessionWebSocketTask?
    private var handled: [String] = []

    init(slack: SlackConnector, store: TaskStore, defaults: UserDefaults = .rover) {
        self.slack = slack
        self.store = store
        self.defaults = defaults
        appToken = Keychain.get(Self.tokenAccount)
        listID = defaults.string(forKey: "slack.shortcutList")
    }

    var isSetUp: Bool { appToken != nil }

    var targetList: SlackListRef? {
        slack.lists.first { $0.id == listID } ?? slack.lists.first
    }

    // MARK: - Setup

    /// Checks the app-level token by opening a connection with it, then keeps it.
    func setUp(appToken raw: String) async throws {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("xapp-") else {
            throw SourceError.unsupported("Paste the App-Level Token (it starts with xapp-) from your Slack app's Basic Information page.")
        }
        _ = try await socketURL(token: token)
        guard Keychain.set(token, for: Self.tokenAccount) else {
            throw SourceError.server("Rover couldn't save the token in your Keychain.")
        }
        appToken = token
        stop()
        start()
    }

    func turnOff() {
        stop()
        Keychain.delete(Self.tokenAccount)
        appToken = nil
        lastResult = nil
    }

    func start() {
        guard loop == nil, appToken != nil else { return }
        loop = Task { [weak self] in await self?.run() }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
        state = .off
    }

    // MARK: - Connection

    private func run() async {
        var delay: Double = 2
        while !Task.isCancelled, let token = appToken {
            if state != .ready { state = .connecting }
            do {
                let socket = URLSession.shared.webSocketTask(with: try await socketURL(token: token))
                self.socket = socket
                socket.resume()
                let keepAlive = Task { await Self.keepAlive(socket) }
                defer { keepAlive.cancel() }
                try await listen(socket)
                // Slack asked Rover to reconnect (it refreshes connections every few hours).
                delay = 2
                socket.cancel(with: .normalClosure, reason: nil)
                continue
            } catch {
                if Task.isCancelled { return }
                let error = SourceError.from(error, source: .slack)
                if error.isAuthProblem {
                    state = .failed(error.localizedDescription)
                    return
                }
                state = .failed("Can't reach Slack (\(error.localizedDescription)). Trying again…")
            }
            socket?.cancel(with: .goingAway, reason: nil)
            socket = nil
            try? await Task.sleep(for: .seconds(delay))
            delay = min(delay * 2, 60)
        }
    }

    /// Returns when Slack says to reconnect; throws when the connection drops.
    private func listen(_ socket: URLSessionWebSocketTask) async throws {
        while true {
            let data: Data
            switch try await socket.receive() {
            case .string(let text): data = Data(text.utf8)
            case .data(let bytes): data = bytes
            @unknown default: continue
            }
            guard let envelope = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { continue }
            switch envelope.string("type") {
            case "hello":
                state = .ready
            case "disconnect":
                return
            default:
                guard let id = envelope.string("envelope_id") else { continue }
                // Acknowledge first, so Slack doesn't resend while Rover works.
                let ack = try JSONSerialization.data(withJSONObject: ["envelope_id": id])
                try await socket.send(.string(String(decoding: ack, as: UTF8.self)))
                guard !handled.contains(id), let payload = envelope.dict("payload") else { continue }
                handled.append(id)
                if handled.count > 100 { handled.removeFirst() }
                Task { await handle(payload) }
            }
        }
    }

    /// Pings every 30 seconds and drops a connection that stops answering (after sleep, a network change…).
    private static func keepAlive(_ socket: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            if Task.isCancelled { return }
            let answered = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                let once = Once()
                socket.sendPing { error in
                    if once.claim() { continuation.resume(returning: error == nil) }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) {
                    if once.claim() { continuation.resume(returning: false) }
                }
            }
            if !answered {
                socket.cancel(with: .goingAway, reason: nil)
                return
            }
        }
    }

    private func socketURL(token: String) async throws -> URL {
        var request = URLRequest(url: URL(string: "https://slack.com/api/apps.connections.open")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let response = try await http.send(request)
        guard (200..<300).contains(response.status) else {
            throw SourceError.server("Slack had a problem (HTTP \(response.status)).")
        }
        let body = try response.json()
        if body.bool("ok") == true, let url = body.string("url").flatMap(URL.init(string:)) { return url }
        switch body.string("error") ?? "unknown_error" {
        case "invalid_auth", "not_authed", "token_revoked", "token_expired", "account_inactive", "not_allowed_token_type":
            throw SourceError.unauthorized(.slack, "Slack didn't accept the app-level token. Generate a new one (with connections:write) and paste it again.")
        case "missing_scope":
            throw SourceError.unauthorized(.slack, "The app-level token needs the connections:write scope. Generate a new one with it.")
        case let code:
            throw SourceError.server("Slack couldn't open the shortcut connection (\(code)). Check that Socket Mode is on in your Slack app.")
        }
    }

    // MARK: - The shortcut

    private func handle(_ payload: [String: Any]) async {
        guard payload.string("type") == "message_action", payload.string("callback_id") == Self.callbackID else { return }
        let reply = await addMessage(payload)
        lastResult = reply
        // Only answer Slack's own reply address: it posts an ephemeral note that only you see.
        if let url = payload.string("response_url").flatMap(URL.init(string:)),
           url.scheme == "https", url.host()?.hasSuffix(".slack.com") == true,
           let request = try? URLRequest(url: url, method: "POST", json: ["text": reply]) {
            _ = try? await http.send(request)
        }
    }

    private func addMessage(_ payload: [String: Any]) async -> String {
        let message = payload.dict("message") ?? [:]
        guard let userID = payload.dict("user")?.string("id"),
              let channel = payload.dict("channel")?.string("id"),
              let ts = message.string("ts") else {
            return "Rover couldn't read that message."
        }
        // An internal app's shortcut shows for everyone in the workspace; only its owner's Rover should act.
        do {
            guard try await slack.myUserID() == userID else {
                return "This shortcut adds to \(slack.userName ?? "its owner")'s Rover, so it only works for them."
            }
        } catch {
            return "Rover couldn't check who you are in Slack. \(SourceError.from(error, source: .slack).localizedDescription)"
        }
        guard let list = targetList, let store else {
            return "Rover has no Slack List to add to. Add one in Rover's Settings › Slack."
        }

        var title = SlackText.title(fromMessage: message.string("text") ?? "")
        if title.isEmpty { title = "Slack message" }
        let link = await slack.permalink(channel: channel, ts: ts)
            ?? Self.fallbackLink(domain: payload.dict("team")?.string("domain"), channel: channel, ts: ts,
                                 threadTS: message.string("thread_ts"))
        let canAssign = (try? await slack.canAssign(listID: list.id)) ?? false
        var task = NewTask(target: CreateTarget(source: .slack, id: list.id, name: list.title), kindID: nil,
                           title: title, due: nil, messageURL: link, assigneeIDs: canAssign ? [userID] : [])
        do {
            _ = try await store.create(task)
            return canAssign
                ? "Added to \(list.title) and assigned to you: “\(title)”"
                : "Added to \(list.title): “\(title)”. That List has no Assignee column, so it isn't assigned."
        } catch {
            let error = SourceError.from(error, source: .slack)
            // Slack doesn't document how to fill a to-do List's own Assignee column; if it says no, add it unassigned.
            guard !task.assigneeIDs.isEmpty, !error.isAuthProblem, error != .offline else {
                return "Rover couldn't add it to \(list.title). \(error.localizedDescription)"
            }
            task.assigneeIDs = []
            do {
                _ = try await store.create(task)
                return "Added to \(list.title): “\(title)”, but Slack wouldn't let Rover assign it (\(error.localizedDescription))."
            } catch {
                return "Rover couldn't add it to \(list.title). \(SourceError.from(error, source: .slack).localizedDescription)"
            }
        }
    }

    nonisolated static func fallbackLink(domain: String?, channel: String, ts: String, threadTS: String?) -> URL? {
        guard let domain else { return nil }
        var link = "https://\(domain).slack.com/archives/\(channel)/p\(ts.replacingOccurrences(of: ".", with: ""))"
        if let threadTS, threadTS != ts { link += "?thread_ts=\(threadTS)&cid=\(channel)" }
        return URL(string: link)
    }
}

/// True for the first caller only.
private final class Once: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.withLock {
            if done { return false }
            done = true
            return true
        }
    }
}
