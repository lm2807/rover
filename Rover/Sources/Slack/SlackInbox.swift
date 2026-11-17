import CryptoKit
import Foundation

/// Messages sent with Slack's "Add to Rover" shortcut, waiting in the rover-slack Worker
/// (worker/) until Rover on the Mac or iPhone saves them as Slack tasks.
nonisolated struct SlackInboxMessage: Codable, Hashable, Sendable {
    var id: String
    var title: String
    var text: String?
    var link: URL
    var author: String?
    /// The channel's name, without "#"; nil for direct messages.
    var channel: String?
    /// Picked in the shortcut's window: the day in your Slack time zone, and the moment.
    var due: WireDue?

    struct WireDue: Codable, Hashable, Sendable {
        /// "2026-11-12"
        var day: String
        /// Unix seconds.
        var time: Double?

        var value: Due? {
            CalendarDay(iso: day).map { Due(day: $0, time: time.map { Date(timeIntervalSince1970: $0) }) }
        }
    }
}

@MainActor
struct SlackInbox {
    let http: HTTP
    let token: String

    /// The Worker's address (Config.xcconfig's ROVER_SLACK_WORKER).
    static var base: URL? {
        (Bundle.main.object(forInfoDictionaryKey: "RoverSlackWorker") as? String).flatMap { $0.isEmpty ? nil : URL(string: "https://\($0)") }
    }

    /// What the Worker checks: SHA-256 of "rover-inbox:" + the Slack user token, in hex. Both
    /// sides hold the token already, and it never travels. Must match inboxKey in worker/src/slack.js.
    nonisolated static func key(token: String) -> String {
        SHA256.hash(data: Data("rover-inbox:\(token)".utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func waiting() async throws -> [SlackInboxMessage] {
        guard let base = Self.base else { return [] }
        let response = try await send(URLRequest(url: base.appending(path: "inbox")))
        struct Page: Decodable { var messages: [SlackInboxMessage] }
        return try JSONDecoder().decode(Page.self, from: response.data).messages
    }

    /// Tells the Worker these are saved, so no other device saves them again.
    func done(_ ids: [String]) async throws {
        guard let base = Self.base, !ids.isEmpty else { return }
        _ = try await send(URLRequest(url: base.appending(path: "inbox/done"), method: "POST", json: ["ids": ids]))
    }

    private func send(_ request: URLRequest) async throws -> HTTP.Response {
        var request = request
        request.setValue(Self.key(token: token), forHTTPHeaderField: "X-Rover-Inbox")
        let response = try await http.send(request)
        switch response.status {
        case 200..<300: return response
        case 401: throw SourceError.server("The shortcut's Worker didn't recognize Rover. Its Slack token and Rover's have to be the same; put Rover's in the Worker with wrangler secret put SLACK_USER_TOKEN.")
        default: throw SourceError.server("The shortcut's Worker had a problem (HTTP \(response.status)).")
        }
    }
}
