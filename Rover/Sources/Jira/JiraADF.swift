import Foundation

/// Turns a Jira description (Atlassian Document Format, the JSON rich text
/// that REST v3 returns) into inline Markdown: paragraphs, lists, links,
/// bold, italic, code and mentions survive; images and other media become
/// a placeholder, since Rover only shows text.
nonisolated enum JiraADF {
    static func markdown(_ value: Any?) -> String? {
        if let string = value as? String { return nonEmpty(Markdown.escape(string)) }
        guard let doc = value as? [String: Any] else { return nil }
        return nonEmpty(blocks(doc.array("content"), indent: ""))
    }

    private static func nonEmpty(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func blocks(_ nodes: [[String: Any]], indent: String, separator: String = "\n\n") -> String {
        nodes.compactMap { block($0, indent: indent) }.filter { !$0.isEmpty }.joined(separator: separator)
    }

    private static func block(_ node: [String: Any], indent: String) -> String? {
        let content = node.array("content")
        let attrs = node.dict("attrs") ?? [:]
        switch node.string("type") {
        case "paragraph":
            return inline(content)
        case "heading":
            let text = inline(content).trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : "**\(text)**"
        case "bulletList", "orderedList":
            let ordered = node.string("type") == "orderedList"
            let start = (attrs["order"] as? Int) ?? 1
            return content.enumerated().map { index, item in
                let marker = ordered ? "\(start + index)." : "•"
                let parts = item.array("content").compactMap { block($0, indent: indent + "    ") }
                let body = parts.enumerated().map { i, part in
                    // Nested lists carry their own indent; extra paragraphs line up under the text.
                    i == 0 || part.hasPrefix(indent + "    ") ? part : indent + "    " + part
                }
                return indent + marker + " " + body.joined(separator: "\n")
            }.joined(separator: "\n")
        case "codeBlock":
            return content.compactMap { $0.string("text") }.joined().split(separator: "\n", omittingEmptySubsequences: false)
                .map { Markdown.escape(String($0)) }.joined(separator: "\n")
        case "blockquote":
            return blocks(content, indent: indent, separator: "\n").split(separator: "\n", omittingEmptySubsequences: false)
                .map { "│ " + $0 }.joined(separator: "\n")
        case "rule":
            return "———"
        case "table":
            return content.map { row in
                row.array("content").map { cell in
                    blocks(cell.array("content"), indent: "", separator: " ").replacingOccurrences(of: "\n", with: " ")
                }.joined(separator: "  |  ")
            }.joined(separator: "\n")
        case "mediaSingle", "mediaGroup", "media":
            return "*(attachment)*"
        case "blockCard", "embedCard":
            return (attrs["url"] as? String).map { link($0, $0) }
        case "expand", "nestedExpand":
            let title = (attrs["title"] as? String).map { "**\(Markdown.escape($0))**\n" } ?? ""
            return title + blocks(content, indent: indent)
        default:
            if content.contains(where: { isBlock($0) }) { return blocks(content, indent: indent) }
            return content.isEmpty ? nil : inline(content)
        }
    }

    private static func isBlock(_ node: [String: Any]) -> Bool {
        ["paragraph", "heading", "bulletList", "orderedList", "codeBlock", "blockquote", "table", "panel", "mediaSingle", "rule"]
            .contains(node.string("type") ?? "")
    }

    private static func inline(_ nodes: [[String: Any]]) -> String {
        nodes.map { node in
            let attrs = node.dict("attrs") ?? [:]
            switch node.string("type") {
            case "text": return text(node.string("text") ?? "", marks: node.array("marks"))
            case "hardBreak": return "\n"
            case "mention": return Markdown.escape((attrs["text"] as? String) ?? "@someone")
            case "emoji": return Markdown.escape((attrs["text"] as? String) ?? (attrs["shortName"] as? String) ?? "")
            case "status": return Markdown.escape((attrs["text"] as? String) ?? "")
            case "inlineCard": return (attrs["url"] as? String).map { link($0, $0) } ?? ""
            case "date":
                guard let ms = Double((attrs["timestamp"] as? String) ?? "") else { return "" }
                return Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .omitted)
            default: return inline(node.array("content"))
            }
        }.joined()
    }

    /// Text with its marks. Markers sit inside any surrounding spaces, or Markdown won't read them.
    private static func text(_ raw: String, marks: [[String: Any]]) -> String {
        let types = Set(marks.compactMap { $0.string("type") })
        let core = raw.trimmingCharacters(in: .whitespaces)
        guard !core.isEmpty else { return Markdown.escape(raw) }
        let leading = String(raw.prefix { $0 == " " }), trailing = String(raw.reversed().prefix { $0 == " " })
        var text = types.contains("code") && !core.contains("`") ? "`\(core)`" : Markdown.escape(core)
        if types.contains("em") { text = "*\(text)*" }
        if types.contains("strong") { text = "**\(text)**" }
        if types.contains("strike") { text = "~~\(text)~~" }
        if let href = marks.first(where: { $0.string("type") == "link" })?.dict("attrs")?["href"] as? String {
            text = "[\(text)](\(destination(href)))"
        }
        return leading + text + trailing
    }

    private static func link(_ text: String, _ href: String) -> String {
        "[\(Markdown.escape(text))](\(destination(href)))"
    }

    private static func destination(_ href: String) -> String {
        href.replacingOccurrences(of: " ", with: "%20").replacingOccurrences(of: "(", with: "%28").replacingOccurrences(of: ")", with: "%29")
    }
}

nonisolated enum Markdown {
    /// Plain text made safe to show as Markdown, so `*`, `_` and friends stay literal.
    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            if "\\`*_[]<>&~!#".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }
}
