import Foundation

/// A Slack message permalink: https://acme.slack.com/archives/C0123/p1700000000123456?thread_ts=1700000000.000100
nonisolated struct SlackMessageLink: Hashable, Sendable {
    var url: URL
    var channel: String
    /// The message's timestamp ID, "1700000000.123456".
    var ts: String
    /// The thread's parent, when the message is a reply.
    var threadTS: String?

    init?(_ string: String) {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed), let host = url.host(), host.hasSuffix("slack.com") else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 3, parts[0] == "archives", parts[2].hasPrefix("p") else { return nil }
        let digits = parts[2].dropFirst()
        guard digits.count > 6, digits.allSatisfy(\.isNumber) else { return nil }
        self.url = url
        channel = parts[1]
        ts = "\(digits.dropLast(6)).\(digits.suffix(6))"
        threadTS = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "thread_ts" }?.value
    }

    /// The same message as a link for the Slack app: slack://channel?team=…&id=…&message=…
    func appURL(team: String) -> URL? {
        var components = URLComponents()
        components.scheme = "slack"
        components.host = "channel"
        components.queryItems = [.init(name: "team", value: team), .init(name: "id", value: channel), .init(name: "message", value: ts)]
            + (threadTS.map { [.init(name: "thread_ts", value: $0)] } ?? [])
        return components.url
    }
}

/// Slack's message markup made readable: <https://x|label> → label, <@U123> → @name (or @someone), &amp; → &.
nonisolated enum SlackText {
    /// `names` maps the user IDs in mentions to the names Slack shows (see `mentioned`).
    static func plain(_ text: String, names: [String: String] = [:]) -> String {
        var result = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            result += rest[..<open]
            let inner = rest[rest.index(after: open)..<close]
            let parts = inner.split(separator: "|", maxSplits: 1)
            if inner.hasPrefix("@") {
                let label = parts.count == 2 ? parts[1].drop { $0 == "@" } : ""
                result += "@" + (names[String(parts[0].dropFirst())] ?? (label.isEmpty ? "someone" : String(label)))
            } else if parts.count == 2 {
                result += parts[0].hasPrefix("#") ? "#\(parts[1])" : String(parts[1])
            } else if inner.hasPrefix("!") {
                result += "@" + inner.dropFirst()
            } else {
                result += inner
            }
            rest = rest[rest.index(after: close)...]
        }
        result += rest
        return result
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    /// The user IDs a message mentions (<@U123>), each once, in order.
    static func mentioned(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.matches(of: /<@([A-Z0-9]+)(?:\|[^>]*)?>/).map { String($0.output.1) }.filter { seen.insert($0).inserted }
    }

    /// The name Slack shows for someone (users.info's `user`): their display name, else their full name.
    static func shownName(_ user: [String: Any]) -> String? {
        [user.dict("profile")?.string("display_name"), user.dict("profile")?.string("real_name"), user.string("real_name"), user.string("name")]
            .compactMap { $0 }.first { !$0.isEmpty }
    }

    /// A short title from a message: its first non-empty line, trimmed.
    static func title(fromMessage text: String, limit: Int = 200) -> String {
        let line = plain(text).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}
