import Foundation

/// Which columns of a Slack List Rover reads and writes. To-do lists have
/// built-in Completed and Due date columns (todo_completed, todo_due_date);
/// other lists may have their own. A list with no completion column can be
/// shown, but Rover won't pretend it can complete its items.
nonisolated struct SlackListSchema: Hashable, Sendable {
    struct Column: Hashable, Sendable {
        var id: String
        var type: String
        var name: String
    }

    var title: Column?
    var completed: Column?
    var due: Column?
    var message: Column?
    var link: Column?
    /// Who the item is assigned to: a to-do List's Assignee column, or a people column named like one.
    var assignee: Column?

    init(title: Column? = nil, completed: Column? = nil, due: Column? = nil, message: Column? = nil, link: Column? = nil,
         assignee: Column? = nil) {
        self.title = title
        self.completed = completed
        self.due = due
        self.message = message
        self.link = link
        self.assignee = assignee
    }

    /// From a list object's `list_metadata.schema`.
    init(list: [String: Any]) {
        let columns: [(Column, primary: Bool)] = (list.dict("list_metadata")?.array("schema") ?? []).compactMap { column in
            guard let id = column.string("id"), let type = column.string("type") else { return nil }
            return (Column(id: id, type: type, name: column.string("name") ?? ""), column.bool("is_primary_column") ?? false)
        }
        let all = columns.map(\.0)
        func first(types: [String]) -> Column? {
            for type in types { if let column = all.first(where: { $0.type == type }) { return column } }
            return nil
        }
        func named(_ type: String, _ pattern: String) -> Column? {
            all.first { $0.type == type && $0.name.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        }
        title = columns.first(where: \.primary)?.0 ?? first(types: ["text", "rich_text"])
        completed = first(types: ["todo_completed", "completed"]) ?? named("checkbox", "done|complete")
        due = first(types: ["todo_due_date", "due_date"]) ?? named("date", "due")
        message = first(types: ["message"])
        link = first(types: ["link"])
        let people = all.filter { $0.type == "user" }
        assignee = first(types: ["todo_assignee", "assignee"]) ?? named("user", "assign|owner")
            ?? (people.count == 1 ? people.first : nil)
    }

    var capabilities: Capabilities {
        Capabilities(
            complete: completed != nil ? .yes : .no("This Slack List has no Completed column, so Rover can't complete its items."),
            editTitle: title != nil ? .yes : .no("Rover couldn't find this List's title column."),
            editDue: due != nil ? .yes : .no("This Slack List has no Due date column."),
            dueTime: false,
            editAssignee: assignee != nil ? .yes : .no("This Slack List has no Assignee column.")
        )
    }

    // MARK: Reading cells

    static func field(_ item: [String: Any], _ column: Column?) -> [String: Any]? {
        guard let column else { return nil }
        return item.array("fields").first { $0.string("column_id") == column.id }
    }

    static func text(_ field: [String: Any]?) -> String? {
        guard let field else { return nil }
        if let text = field.string("text"), !text.isEmpty { return text }
        if let blocks = field["rich_text"] as? [Any] { return plainText(blocks) }
        if let value = field.string("value"), !value.hasPrefix("[{") { return value }
        return nil
    }

    /// Joins the text runs of rich_text blocks.
    static func plainText(_ value: Any) -> String {
        if let dict = value as? [String: Any] {
            if dict.string("type") == "text" || dict.string("type") == "link" { return dict.string("text") ?? dict.string("url") ?? "" }
            if let elements = dict["elements"] { return plainText(elements) }
            return ""
        }
        if let array = value as? [Any] { return array.map(plainText).joined() }
        return ""
    }

    /// Checkbox cells come back as a bool or a one-element array (the docs show both).
    static func bool(_ field: [String: Any]?) -> Bool {
        guard let field else { return false }
        for key in ["checkbox", "value"] {
            switch field[key] {
            case let value as Bool: return value
            case let values as [Bool]: return values.first ?? false
            case let value as String: return value == "true" || value == "1"
            case let value as NSNumber: return value.boolValue
            default: continue
            }
        }
        return false
    }

    static func day(_ field: [String: Any]?) -> CalendarDay? {
        guard let field else { return nil }
        if let dates = field["date"] as? [String], let first = dates.first { return CalendarDay(iso: first) }
        return field.string("value").flatMap(CalendarDay.init(iso:))
    }

    /// Member IDs in a people cell.
    static func userIDs(_ field: [String: Any]?) -> [String] {
        guard let field else { return [] }
        if let ids = field["user"] as? [String] { return ids }
        if let value = field.string("value"), value.hasPrefix("U") || value.hasPrefix("W") {
            return value.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        return []
    }

    static func messageURL(_ field: [String: Any]?) -> URL? {
        guard let field else { return nil }
        if let messages = field["message"] as? [[String: Any]], let value = messages.first?.string("value") { return URL(string: value) }
        if let value = field.string("value"), value.hasPrefix("https://") { return URL(string: value) }
        return nil
    }

    static func linkURL(_ field: [String: Any]?) -> URL? {
        guard let field else { return nil }
        if let links = field["link"] as? [[String: Any]], let first = links.first {
            return (first.string("originalUrl") ?? first.string("original_url")).flatMap(URL.init(string:))
        }
        return nil
    }

    // MARK: Writing cells

    static func richText(_ text: String) -> [[String: Any]] {
        [["type": "rich_text", "elements": [["type": "rich_text_section", "elements": [["type": "text", "text": text]]]]]]
    }

    /// Cell values for `initial_fields` / `cells` (add `row_id` for updates).
    func cells(title: String? = nil, completed: Bool? = nil, due: TaskChange.DueChange? = nil,
               messageURL: URL? = nil, assignees: [String]? = nil) -> [[String: Any]] {
        var cells: [[String: Any]] = []
        if let title, let column = self.title { cells.append(["column_id": column.id, "rich_text": Self.richText(title)]) }
        if let completed, let column = self.completed { cells.append(["column_id": column.id, "checkbox": completed]) }
        if let due, let column = self.due { cells.append(["column_id": column.id, "date": due.value.map { [$0.day.iso] } ?? []]) }
        if let messageURL {
            if let column = message {
                cells.append(["column_id": column.id, "message": [messageURL.absoluteString]])
            } else if let column = link {
                cells.append(["column_id": column.id, "link": [["original_url": messageURL.absoluteString,
                                                                "display_as_url": false, "display_name": "Slack message"]]])
            }
        }
        // Slack documents `user` for people columns; to-do Lists' own Assignee column isn't documented.
        // An empty list clears the column, like an empty date.
        if let assignees, let column = assignee { cells.append(["column_id": column.id, "user": assignees]) }
        return cells
    }
}
