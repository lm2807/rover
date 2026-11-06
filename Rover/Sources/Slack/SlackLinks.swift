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
}

/// A Slack List link (https://acme.slack.com/lists/T0123/F0456) or a bare List ID (F0456).
nonisolated enum SlackListLink {
    static func listID(from string: String) -> String? {
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        let isListID = { (value: String) in
            value.hasPrefix("F") && value.count >= 8 && value.allSatisfy { $0.isLetter || $0.isNumber }
        }
        if isListID(trimmed) { return trimmed }
        guard let url = URL(string: trimmed), url.host()?.hasSuffix("slack.com") == true else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard let index = parts.firstIndex(of: "lists") else { return nil }
        return parts[(index + 1)...].first(where: isListID)
    }
}

/// Slack's message markup made readable: <https://x|label> → label, <@U123> → @someone, &amp; → &.
nonisolated enum SlackText {
    static func plain(_ text: String) -> String {
        var result = ""
        var rest = Substring(text)
        while let open = rest.firstIndex(of: "<"), let close = rest[open...].firstIndex(of: ">") {
            result += rest[..<open]
            let inner = rest[rest.index(after: open)..<close]
            let parts = inner.split(separator: "|", maxSplits: 1)
            if parts.count == 2 {
                result += parts[0].hasPrefix("#") ? "#\(parts[1])" : String(parts[1])
            } else if inner.hasPrefix("@") {
                result += "@someone"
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

    /// A short title from a message: its first non-empty line, trimmed.
    static func title(fromMessage text: String, limit: Int = 200) -> String {
        let line = plain(text).split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty } ?? ""
        return line.count > limit ? String(line.prefix(limit - 1)) + "…" : line
    }
}
