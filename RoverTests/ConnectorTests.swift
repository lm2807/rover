import Foundation
import Testing
@testable import Rover

@Suite("Jira mapping")
struct JiraTests {
    @Test func mapsAnIssue() throws {
        let issue: [String: Any] = [
            "id": "10042", "key": "PLAT-412",
            "fields": [
                "summary": "Rotate certificates",
                "status": ["name": "In Progress", "statusCategory": ["key": "indeterminate"]],
                "duedate": "2026-11-10",
                "project": ["id": "100", "key": "PLAT", "name": "Platform"],
                "updated": "2026-11-05T10:20:30.123-0800",
            ],
        ]
        let item = try #require(JiraConnector.item(from: issue, site: "acme.atlassian.net"))
        #expect(item.id == TaskID(source: .jira, itemID: "10042"))
        #expect(item.reference == "PLAT-412")
        #expect(item.isCompleted == false)
        #expect(item.due?.day == CalendarDay(year: 2026, month: 11, day: 10))
        #expect(item.container == "Platform")
        #expect(item.openURL?.absoluteString == "https://acme.atlassian.net/browse/PLAT-412")
        #expect(item.sourceUpdatedAt == Date(timeIntervalSince1970: 1_793_902_830.123))
    }

    @Test func descriptionBecomesMarkdown() throws {
        let doc: [String: Any] = ["type": "doc", "version": 1, "content": [
            ["type": "paragraph", "content": [
                ["type": "text", "text": "Renew "],
                ["type": "text", "text": "both ", "marks": [["type": "strong"]]],
                ["type": "text", "text": "certs_now", "marks": [["type": "code"]]],
                ["type": "text", "text": " * see "],
                ["type": "text", "text": "runbook", "marks": [["type": "link", "attrs": ["href": "https://x.test/a b"]]]],
                ["type": "hardBreak"],
                ["type": "mention", "attrs": ["id": "1", "text": "@Dan"]],
            ]],
            ["type": "bulletList", "content": [
                ["type": "listItem", "content": [
                    ["type": "paragraph", "content": [["type": "text", "text": "One"]]],
                    ["type": "orderedList", "content": [
                        ["type": "listItem", "content": [["type": "paragraph", "content": [["type": "text", "text": "Sub"]]]]],
                    ]],
                ]],
            ]],
            ["type": "mediaSingle", "content": [["type": "media", "attrs": [:]]]],
        ]]
        let markdown = try #require(JiraADF.markdown(doc))
        #expect(markdown == "Renew **both** `certs_now` \\* see [runbook](https://x.test/a%20b)\n\\@Dan\n\n• One\n    1. Sub\n\n*(attachment)*".replacingOccurrences(of: "\\@", with: "@"))
        let text = String(NotesView.attributed(markdown).characters)
        #expect(text.contains("Renew both certs_now * see runbook"))
        #expect(JiraADF.markdown(NSNull()) == nil)
        #expect(JiraADF.markdown(["type": "doc", "content": [["type": "paragraph"]]]) == nil)
    }

    @Test func readsAndCountsIssueTypes() throws {
        let issue: [String: Any] = ["id": "1", "key": "A-1", "fields": [
            "summary": "x", "issuetype": ["name": "Sub-task", "subtask": true],
            "status": ["name": "To Do", "statusCategory": ["key": "new"]]]]
        let item = try #require(JiraConnector.item(from: issue, site: "acme.atlassian.net"))
        #expect(item.itemType == "Sub-task")
        var task = item
        task.itemType = "Task"
        #expect(JiraConnector.countTypes([item, task, task]) == ["Sub-task": 1, "Task": 2])
    }

    @Test func doneCategoryMeansCompleted() throws {
        let issue: [String: Any] = ["id": "1", "key": "A-1", "fields": [
            "summary": "x", "status": ["name": "Closed", "statusCategory": ["key": "done"]],
            "statuscategorychangedate": "2026-11-04T08:00:00.000+0000",
        ]]
        let item = try #require(JiraConnector.item(from: issue, site: "a.atlassian.net"))
        #expect(item.isCompleted)
        #expect(item.completedAt != nil)
    }

    @Test func usesOnlyTransitionsIntoDone() {
        let response: [String: Any] = ["transitions": [
            ["id": "11", "name": "Start", "to": ["name": "In Progress", "statusCategory": ["key": "indeterminate"]]],
            ["id": "31", "name": "Done", "to": ["name": "Done", "statusCategory": ["key": "done"]]],
        ]]
        let (choices, blocked) = JiraConnector.transitionChoices(response, completing: true)
        #expect(choices == [CompletionChoice(id: "31", label: "Done")])
        #expect(blocked.isEmpty)
        let reopen = JiraConnector.transitionChoices(response, completing: false).choices
        #expect(reopen.map(\.id) == ["11"])
    }

    @Test func requiredResolutionBecomesAChoicePerValue() {
        let response: [String: Any] = ["transitions": [
            ["id": "31", "name": "Resolve", "to": ["name": "Resolved", "statusCategory": ["key": "done"]],
             "fields": ["resolution": ["required": true, "hasDefaultValue": false, "name": "Resolution",
                                       "allowedValues": [["id": "1", "name": "Fixed"], ["id": "2", "name": "Won't Do"]]]]],
        ]]
        let choices = JiraConnector.transitionChoices(response, completing: true).choices
        #expect(choices.map(\.label) == ["Resolve → Resolved · Fixed", "Resolve → Resolved · Won't Do"])
        #expect(choices.map(\.detail) == ["1", "2"])
    }

    @Test func otherRequiredFieldsBlock() {
        let response: [String: Any] = ["transitions": [
            ["id": "31", "name": "Done", "to": ["name": "Done", "statusCategory": ["key": "done"]],
             "fields": ["customfield_1": ["required": true, "hasDefaultValue": false, "name": "Root cause"]]],
        ]]
        let (choices, blocked) = JiraConnector.transitionChoices(response, completing: true)
        #expect(choices.isEmpty)
        #expect(blocked == ["Done (needs Root cause)"])
    }

    @Test func singleSelectFieldsBecomeCreateChoices() throws {
        let effort: [String: Any] = [
            "fieldId": "customfield_10234", "name": "Effort (IT)", "required": false,
            "schema": ["type": "option", "custom": "com.atlassian.jira.plugin.system.customfieldtypes:select"],
            "allowedValues": [["id": "1", "value": "Small"], ["id": "2", "value": "Large"],
                              ["id": "3", "value": "Retired", "disabled": true]],
            "defaultValue": ["id": "2", "value": "Large"],
        ]
        let choice = try #require(JiraConnector.choice(effort, id: "customfield_10234"))
        #expect(choice.name == "Effort (IT)")
        #expect(choice.options.map(\.name) == ["Small", "Large"])
        #expect(choice.defaultID == "2")
        #expect(!choice.required)

        let labels: [String: Any] = ["fieldId": "labels", "schema": ["type": "array", "items": "string"]]
        #expect(JiraConnector.choice(labels, id: "labels") == nil)
    }

    @Test func queryWrapsTheFilter() {
        let query = JiraConnector.query(for: "project = PLAT ORDER BY priority DESC")
        #expect(query == "(project = PLAT) AND (statusCategory != Done OR statusCategoryChangedDate >= -14d) ORDER BY updated DESC")
    }

    @Test func siteIsNormalized() {
        #expect(JiraConnector.normalizedSite(" https://Acme.atlassian.net/jira/your-work ") == "acme.atlassian.net")
    }

    @Test func unauthorizedAsksToReconnect() {
        let error = JiraConnector.error(for: HTTP.Response(status: 401, data: Data(), headers: [:]))
        #expect(error.isAuthProblem)
        let bad = JiraConnector.error(for: HTTP.Response(status: 400, data: Data(#"{"errorMessages":[],"errors":{"duedate":"Field 'duedate' cannot be set."}}"#.utf8), headers: [:]))
        #expect(bad.localizedDescription == "Jira didn't accept the change: Field 'duedate' cannot be set.")
    }
}

@Suite("Slack Lists")
struct SlackTests {
    /// A to-do List's schema, as in Slack's slackLists.create docs.
    let list: [String: Any] = ["title": "Team to-dos", "list_metadata": ["schema": [
        ["key": "name", "name": "Name", "is_primary_column": true, "type": "text", "id": "Col0NAME"],
        ["key": "todo_completed", "name": "Completed", "is_primary_column": false, "type": "todo_completed", "id": "Col0DONE"],
        ["key": "todo_assignee", "name": "Assignee", "type": "todo_assignee", "id": "Col0WHO"],
        ["key": "todo_due_date", "name": "Due Date", "type": "todo_due_date", "id": "Col0DUE"],
        ["key": "msg", "name": "Message", "type": "message", "id": "Col0MSG"],
    ]]]

    @Test func findsToDoColumns() {
        let schema = SlackListSchema(list: list)
        #expect(schema.title?.id == "Col0NAME")
        #expect(schema.completed?.id == "Col0DONE")
        #expect(schema.due?.id == "Col0DUE")
        #expect(schema.message?.id == "Col0MSG")
        #expect(schema.capabilities.complete.isSupported)
    }

    @Test func listWithoutCompletionSaysSo() {
        let schema = SlackListSchema(list: ["list_metadata": ["schema": [
            ["id": "Col1", "name": "Title", "type": "text", "is_primary_column": true],
            ["id": "Col2", "name": "Status", "type": "select"],
        ]]])
        #expect(schema.completed == nil)
        #expect(schema.capabilities.complete.reason == "This Slack List has no Completed column, so Rover can't complete its items.")
    }

    @Test func mapsAnItem() throws {
        let schema = SlackListSchema(list: list)
        let record: [String: Any] = [
            "id": "Rec0SAMPLE01", "updated_timestamp": "1758744346",
            "fields": [
                ["column_id": "Col0NAME", "text": "Onboard new hire",
                 "rich_text": [["type": "rich_text", "elements": [["type": "rich_text_section", "elements": [["type": "text", "text": "Onboard new hire"]]]]]]],
                ["column_id": "Col0DONE", "value": true, "checkbox": [true]],
                ["column_id": "Col0DUE", "value": "2025-09-19", "date": ["2025-09-19"]],
                ["column_id": "Col0MSG", "message": [["value": "https://acme.slack.com/archives/C123/p1700000000123456", "channel_id": "C123", "ts": "1700000000.123456"]]],
            ],
        ]
        let item = try #require(SlackConnector.item(from: record, listID: "F0LIST", listTitle: "Team to-dos",
                                                     permalink: URL(string: "https://acme.slack.com/lists/T1/F0LIST"), schema: schema))
        #expect(item.id.itemID == "F0LIST/Rec0SAMPLE01")
        #expect(item.title == "Onboard new hire")
        #expect(item.isCompleted)
        #expect(item.due?.day == CalendarDay(year: 2025, month: 9, day: 19))
        #expect(item.messageURL?.absoluteString == "https://acme.slack.com/archives/C123/p1700000000123456")
        #expect(item.sourceUpdatedAt == Date(timeIntervalSince1970: 1_758_744_346))
    }

    @Test func checkboxCanBeAScalar() {
        #expect(SlackListSchema.bool(["checkbox": true]))
        #expect(SlackListSchema.bool(["checkbox": [true]]))
        #expect(!SlackListSchema.bool(["checkbox": false]))
        #expect(!SlackListSchema.bool(nil))
    }

    @Test func writesDocumentedCellShapes() throws {
        let schema = SlackListSchema(list: list)
        let message = URL(string: "https://acme.slack.com/archives/C123/p1700000000123456")!
        let cells = schema.cells(title: "Hello", completed: true, due: .set(Due(day: CalendarDay(year: 2026, month: 1, day: 2))), messageURL: message)
        let data = try JSONSerialization.data(withJSONObject: cells, options: .sortedKeys)
        let json = String(decoding: data, as: UTF8.self)
        #expect(json.contains(#"{"column_id":"Col0NAME","rich_text":[{"elements":[{"elements":[{"text":"Hello","type":"text"}],"type":"rich_text_section"}],"type":"rich_text"}]}"#))
        #expect(json.contains(#"{"checkbox":true,"column_id":"Col0DONE"}"#))
        #expect(json.contains(#"{"column_id":"Col0DUE","date":["2026-01-02"]}"#))
        #expect(json.contains(#"{"column_id":"Col0MSG","message":["https:\/\/acme.slack.com\/archives\/C123\/p1700000000123456"]}"#))
    }

    @Test func findsAndWritesTheAssignee() throws {
        let todo = SlackListSchema(list: ["list_metadata": ["schema": [
            ["id": "Col1", "name": "Title", "type": "text", "is_primary_column": true],
            ["id": "Col2", "name": "Requester", "type": "user"],
            ["id": "Col3", "name": "Assignee", "type": "todo_assignee"],
        ]]])
        #expect(todo.assignee?.id == "Col3")
        let named = SlackListSchema(list: ["list_metadata": ["schema": [
            ["id": "Col2", "name": "Requester", "type": "user"],
            ["id": "Col4", "name": "Owner", "type": "user"],
        ]]])
        #expect(named.assignee?.id == "Col4")
        // Two people columns and neither looks like an assignee: don't guess.
        let unclear = SlackListSchema(list: ["list_metadata": ["schema": [
            ["id": "Col2", "name": "Requester", "type": "user"],
            ["id": "Col5", "name": "Reviewer", "type": "user"],
        ]]])
        #expect(unclear.assignee == nil)

        let cells = todo.cells(title: "Hi", assignees: ["U123"])
        let json = String(decoding: try JSONSerialization.data(withJSONObject: cells, options: .sortedKeys), as: UTF8.self)
        #expect(json.contains(#"{"column_id":"Col3","user":["U123"]}"#))
        #expect(!unclear.cells(title: "Hi", assignees: ["U123"]).contains { $0["user"] != nil })
    }

    @Test func shortcutFallsBackToABuiltLink() {
        let plain = SlackShortcutListener.fallbackLink(domain: "acme", channel: "C1", ts: "1700000000.123456", threadTS: nil)
        #expect(plain?.absoluteString == "https://acme.slack.com/archives/C1/p1700000000123456")
        let reply = SlackShortcutListener.fallbackLink(domain: "acme", channel: "C1", ts: "1700000000.123456", threadTS: "1699999999.000100")
        #expect(SlackMessageLink(reply?.absoluteString ?? "")?.threadTS == "1699999999.000100")
        #expect(SlackShortcutListener.fallbackLink(domain: nil, channel: "C1", ts: "1.2", threadTS: nil) == nil)
    }

    @Test func manifestDeclaresTheShortcut() {
        let manifest = SlackSettings.manifest
        #expect(manifest.contains("callback_id: rover_add_to_list"))
        #expect(manifest.contains("socket_mode_enabled: true"))
        #expect(manifest.contains("- commands"))
    }

    @Test func parsesMessageLinks() throws {
        let link = try #require(SlackMessageLink("https://acme.slack.com/archives/C0123ABC/p1700000000123456?thread_ts=1699999999.000100&cid=C0123ABC"))
        #expect(link.channel == "C0123ABC")
        #expect(link.ts == "1700000000.123456")
        #expect(link.threadTS == "1699999999.000100")
        #expect(SlackMessageLink("https://example.com/archives/C1/p1700000000123456") == nil)
        #expect(SlackMessageLink("https://acme.slack.com/lists/T1/F0123456") == nil)
    }

    @Test func parsesListLinks() {
        #expect(SlackListLink.listID(from: "https://acme.slack.com/lists/T0SAMPLE1/F1234567") == "F1234567")
        #expect(SlackListLink.listID(from: "F0123ABC456") == "F0123ABC456")
        #expect(SlackListLink.listID(from: "https://acme.slack.com/archives/C1/p1") == nil)
    }

    @Test func messageTextIsReadable() {
        #expect(SlackText.title(fromMessage: "Can you check <https://x.com/a|the doc> with <@U123> &amp; <#C1|ops>?\nthanks")
                == "Can you check the doc with @someone & #ops?")
    }

    @Test func revokedTokenAsksToReconnect() {
        #expect(SlackConnector.error(code: "token_revoked", needed: nil).isAuthProblem)
        #expect(SlackConnector.error(code: "missing_scope", needed: "lists:write").localizedDescription.contains("lists:write"))
    }
}

@Suite("Reminders mapping")
struct RemindersTests {
    @Test func dateOnlyAndTimedDueDates() {
        let day = RemindersConnector.due(from: DateComponents(year: 2026, month: 11, day: 10))
        #expect(day == Due(day: CalendarDay(year: 2026, month: 11, day: 10)))
        let timed = RemindersConnector.due(from: DateComponents(timeZone: .current, year: 2026, month: 11, day: 10, hour: 17, minute: 0))
        #expect(timed?.time != nil)
        #expect(RemindersConnector.components(for: day!).hour == nil)
    }
}

@Suite("Assignees")
struct AssigneeTests {
    let me = Person(id: "acc-1", name: "Dan")
    let priya = Person(id: "acc-2", name: "Priya")

    func item(_ assignees: [Person]?) -> TaskItem {
        TaskItem(id: TaskID(source: .jira, itemID: "1"), title: "x", assignees: assignees)
    }

    @Test func changeAppliesAndDropsNoOps() {
        let change = TaskChange(assignee: .set(priya))
        #expect(change.applied(to: item([me])).assignees == [priya])
        #expect(change.removingNoOps(against: item([priya])).isEmpty)
        #expect(TaskChange(assignee: .clear).removingNoOps(against: item([])).isEmpty)
        #expect(!TaskChange(assignee: .clear).removingNoOps(against: item([me])).isEmpty)
    }

    @Test func reassignedElsewhereIsAConflict() {
        let change = TaskChange(assignee: .set(priya))
        #expect(change.conflictingFields(base: item([me]), remote: item([])) == ["assignee"])
        #expect(change.conflictingFields(base: item([me]), remote: item([me])).isEmpty)
    }

    @Test func jiraReadsTheAssignee() throws {
        let issue: [String: Any] = ["id": "1", "key": "A-1", "fields": [
            "summary": "x", "status": ["name": "To Do", "statusCategory": ["key": "new"]],
            "assignee": ["accountId": "acc-2", "displayName": "Priya Shah", "emailAddress": "priya@x.test"]]]
        let assigned = try #require(JiraConnector.item(from: issue, site: "x.atlassian.net"))
        #expect(assigned.assignees == [Person(id: "acc-2", name: "Priya Shah", detail: "priya@x.test")])
        let unassigned: [String: Any] = ["id": "2", "key": "A-2", "fields": [
            "summary": "y", "assignee": NSNull(), "status": ["name": "To Do", "statusCategory": ["key": "new"]]]]
        #expect(try #require(JiraConnector.item(from: unassigned, site: "x.atlassian.net")).assignees == [])
    }

    @Test func slackReadsAndClearsPeopleCells() throws {
        let schema = SlackListSchema(list: ["list_metadata": ["schema": [
            ["id": "Col1", "name": "Title", "type": "text", "is_primary_column": true],
            ["id": "Col3", "name": "Assignee", "type": "todo_assignee"],
        ]]])
        #expect(SlackListSchema.userIDs(["column_id": "Col3", "user": ["U1", "U2"]]) == ["U1", "U2"])
        let cleared = String(decoding: try JSONSerialization.data(withJSONObject: schema.cells(assignees: []), options: .sortedKeys), as: UTF8.self)
        #expect(cleared == #"[{"column_id":"Col3","user":[]}]"#)
        #expect(schema.cells(title: "x").allSatisfy { $0["user"] == nil })
        let none = SlackListSchema(list: ["list_metadata": ["schema": [["id": "Col1", "name": "Title", "type": "text", "is_primary_column": true]]]])
        #expect(none.capabilities.editAssignee.reason == "This Slack List has no Assignee column.")
    }

    @Test func savedCapabilitiesFromBeforeAssigneesStillLoad() throws {
        let old = #"{"complete":{"yes":{}},"editTitle":{"yes":{}},"editDue":{"yes":{}},"dueTime":false}"#
        let capabilities = try JSONDecoder().decode(Capabilities.self, from: Data(old.utf8))
        #expect(capabilities.editAssignee == .yes)
    }
}

@Suite("Jira comments and statuses")
struct JiraCommentStatusTests {
    @Test func readsEveryTransitionAsAStatusChoice() {
        let response: [String: Any] = ["transitions": [
            ["id": "21", "name": "Start Progress", "to": ["name": "In Progress", "statusCategory": ["key": "indeterminate"]]],
            ["id": "31", "name": "Done", "to": ["name": "Done", "statusCategory": ["key": "done"]],
             "fields": ["resolution": ["required": true, "name": "Resolution", "allowedValues": [["id": "1", "name": "Fixed"], ["id": "2", "name": "Won't Do"]]]]],
            ["id": "41", "name": "Wait", "to": ["name": "Waiting for Customer", "statusCategory": ["key": "indeterminate"]],
             "fields": ["customfield_1": ["required": true, "name": "Reason"]]],
        ]]
        let (choices, blocked) = JiraConnector.statusChoices(response)
        #expect(choices.map(\.label) == ["Start Progress → In Progress", "Done · Fixed", "Done · Won't Do"])
        #expect(choices[1].toDone && choices[1].resolutionID == "1")
        #expect(blocked == ["Waiting for Customer (needs Reason)"])
    }

    @Test func transitionChangesStatusAndCompletion() {
        let item = TaskItem(id: TaskID(source: .jira, itemID: "1"), title: "x", status: "To Do")
        let done = StatusChoice(transitionID: "31", label: "Done", toStatus: "Done", toDone: true)
        let applied = TaskChange(transition: done).applied(to: item)
        #expect(applied.status == "Done" && applied.isCompleted)
        #expect(TaskChange(transition: done).removingNoOps(against: applied).isEmpty)
        var moved = item
        moved.status = "In Review"
        #expect(TaskChange(transition: done).conflictingFields(base: item, remote: moved) == ["status"])
    }

    @Test func readsInternalNotesOnlyOnServiceDesks() throws {
        let raw: [String: Any] = ["id": "9", "author": ["displayName": "Sam"], "created": "2026-11-05T10:20:30.123-0800",
                                  "jsdPublic": false, "body": ["type": "doc", "content": [["type": "paragraph", "content": [["type": "text", "text": "Hi"]]]]]]
        let desk = try #require(JiraConnector.comment(raw, serviceDesk: true))
        #expect(desk.isInternal && desk.author == "Sam" && desk.markdown == "Hi")
        #expect(try #require(JiraConnector.comment(raw, serviceDesk: false)).isInternal == false)
    }

    @Test func plainTextBecomesADocument() throws {
        let doc = JiraConnector.document("First line\nsecond line\n\nNew paragraph")
        #expect(JiraADF.markdown(doc) == "First line\nsecond line\n\nNew paragraph")
        let paragraphs = doc["content"] as? [[String: Any]]
        #expect(paragraphs?.count == 2)
    }
}
