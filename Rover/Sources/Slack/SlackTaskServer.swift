import CryptoKit
import Foundation

/// A Slack task as the rover-slack Worker (worker/) keeps it. Times are Unix seconds.
nonisolated struct SlackTaskRecord: Codable, Hashable, Sendable {
    var id: String
    var title: String
    var text: String?
    var link: URL?
    var author: String?
    /// The channel's name, without "#"; nil for direct messages.
    var channel: String?
    var due: WireDue?
    var completed: Bool
    var completedAt: Double?
    var updatedAt: Double

    struct WireDue: Codable, Hashable, Sendable {
        /// "2026-11-12"
        var day: String
        /// Unix seconds.
        var time: Double?

        init(due: Due) {
            day = due.day.iso
            time = due.time?.timeIntervalSince1970
        }

        var value: Due? {
            CalendarDay(iso: day).map { Due(day: $0, time: time.map { Date(timeIntervalSince1970: $0) }) }
        }

        var json: [String: Any] { time.map { ["day": day, "time": $0] } ?? ["day": day] }
    }
}

/// A task to add, from New Task or moved in from the old Reminders list.
nonisolated struct SlackTaskDraft: Sendable {
    var title: String
    var text: String?
    var link: URL?
    var author: String?
    var channel: String?
    var due: Due?
    var completedAt: Date?
    var createdAt: Date?
    /// Moved in once, however often it's sent (the old reminder's identifier).
    var importKey: String?

    var json: [String: Any] {
        var json: [String: Any] = ["title": title]
        if let text { json["text"] = text }
        if let link { json["link"] = link.absoluteString }
        if let author { json["author"] = author }
        if let channel { json["channel"] = channel }
        if let due { json["due"] = SlackTaskRecord.WireDue(due: due).json }
        if let completedAt {
            json["completed"] = true
            json["completedAt"] = completedAt.timeIntervalSince1970
        }
        if let createdAt { json["createdAt"] = createdAt.timeIntervalSince1970 }
        if let importKey { json["importKey"] = importKey }
        return json
    }
}

/// Rover's Slack tasks, kept by the rover-slack Worker so every device sees a change at once
/// (see README › Slack). Rover proves it's yours with a key made from the Slack token.
@MainActor
struct SlackTaskServer {
    let http: HTTP
    let token: String

    /// The Worker's host (Config.xcconfig's ROVER_SLACK_WORKER).
    static var host: String? {
        (Bundle.main.object(forInfoDictionaryKey: "RoverSlackWorker") as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    static var base: URL? { host.flatMap { URL(string: "https://\($0)") } }

    /// What the Worker checks: SHA-256 of "rover-inbox:" + the Slack user token, in hex. Both
    /// sides hold the token already, and it never travels. Must match roverKey in worker/src/slack.js.
    nonisolated static func key(token: String) -> String {
        SHA256.hash(data: Data("rover-inbox:\(token)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// The live connection: the Worker says "changed" on it whenever a task does.
    var liveRequest: URLRequest? {
        #if os(iOS)
        // While the iPhone's is open, Rover is in front there and the Worker doesn't wake it.
        let path = "live?platform=ios"
        #else
        let path = "live"
        #endif
        guard let host = Self.host, let url = URL(string: "wss://\(host)/\(path)") else { return nil }
        var request = URLRequest(url: url)
        request.setValue(Self.key(token: token), forHTTPHeaderField: "X-Rover-Key")
        return request
    }

    /// Open tasks, and ones completed in the last 14 days.
    func all() async throws -> [SlackTaskRecord] {
        struct Page: Decodable { var tasks: [SlackTaskRecord] }
        return try JSONDecoder().decode(Page.self, from: try await send("tasks").data).tasks
    }

    func task(_ id: String) async throws -> SlackTaskRecord? {
        do {
            return try Self.decode(try await send("tasks/\(id)").data)
        } catch SourceError.notFound {
            return nil
        }
    }

    func create(_ draft: SlackTaskDraft) async throws -> SlackTaskRecord {
        try Self.decode(try await send("tasks", method: "POST", json: draft.json).data)
    }

    /// `change` holds only what changes: title, due (NSNull clears it), completed.
    func update(_ id: String, _ change: [String: Any]) async throws -> SlackTaskRecord {
        try Self.decode(try await send("tasks/\(id)", method: "PATCH", json: change).data)
    }

    /// Asks the Worker to push due alerts to this iPhone. `environment` is "sandbox" or "production".
    func registerDevice(token: String, environment: String, timeZone: String) async throws {
        _ = try await send("devices", method: "PUT", json: ["token": token, "environment": environment, "platform": "ios", "timeZone": timeZone])
    }

    /// Asks the Worker to wake Rover on the iPhone, so its badge counts a change only the Mac saw.
    func wakeOtherDevices() async throws {
        _ = try await send("wake", method: "POST")
    }

    /// Adds tasks moved in from elsewhere; ones already moved in (by importKey) aren't added again.
    func importTasks(_ drafts: [SlackTaskDraft]) async throws {
        _ = try await send("tasks/import", method: "POST", json: ["tasks": drafts.map(\.json)])
    }

    private static func decode(_ data: Data) throws -> SlackTaskRecord {
        struct One: Decodable { var task: SlackTaskRecord }
        return try JSONDecoder().decode(One.self, from: data).task
    }

    private func send(_ path: String, method: String = "GET", json: Any? = nil) async throws -> HTTP.Response {
        guard let base = Self.base else { throw SourceError.unsupported("This build of Rover doesn't know where its Slack tasks are kept (ROVER_SLACK_WORKER).") }
        var request = try URLRequest(url: base.appending(path: path), method: method, json: json)
        request.setValue(Self.key(token: token), forHTTPHeaderField: "X-Rover-Key")
        let response: HTTP.Response
        do {
            response = try await http.send(request)
        } catch {
            throw SourceError.from(error, source: .slack)
        }
        switch response.status {
        case 200..<300: return response
        case 400: throw SourceError.server((try? response.json().string("error")) ?? "Rover's Slack tasks didn't accept that change.")
        case 401: throw SourceError.server("The rover-slack Worker didn't recognize Rover. Its Slack token and Rover's have to be the same; put Rover's in the Worker with wrangler secret put SLACK_USER_TOKEN.")
        case 404: throw SourceError.notFound("This Slack task no longer exists.")
        case 429: throw SourceError.rateLimited(.slack, retryAfter: response.retryAfter)
        default: throw SourceError.server("The rover-slack Worker had a problem (HTTP \(response.status)). Try again shortly.")
        }
    }
}
