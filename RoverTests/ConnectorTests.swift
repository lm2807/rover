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

@Suite("Slack tasks")
struct SlackTests {
    @Test func manifestDeclaresTheShortcut() {
        let manifest = SlackSettings.manifest
        #expect(manifest.contains("callback_id: rover_add_to_list"))
        #expect(manifest.contains("socket_mode_enabled: false"))
        #expect(manifest.contains("request_url: https://rover-slack.danberman.workers.dev/slack/interactivity"))
        #expect(manifest.contains("- commands"))
        #expect(manifest.contains("request_url: https://rover-slack.danberman.workers.dev/slack/events"))
        #expect(manifest.contains("- reaction_added") && manifest.contains("- reactions:write") && manifest.contains("- chat:write"))
        #expect(manifest.contains("org_deploy_enabled: true"))
        #expect(!manifest.contains("lists:"))
    }

    @Test func parsesMessageLinks() throws {
        let link = try #require(SlackMessageLink("https://acme.slack.com/archives/C0123ABC/p1700000000123456?thread_ts=1699999999.000100&cid=C0123ABC"))
        #expect(link.channel == "C0123ABC")
        #expect(link.ts == "1700000000.123456")
        #expect(link.threadTS == "1699999999.000100")
        #expect(SlackMessageLink("https://example.com/archives/C1/p1700000000123456") == nil)
        #expect(SlackMessageLink("https://acme.slack.com/lists/T1/F0123456") == nil)
    }

    @Test func messageLinksOpenInTheSlackApp() throws {
        let reply = try #require(SlackMessageLink("https://acme.slack.com/archives/C0123ABC/p1700000000123456?thread_ts=1699999999.000100"))
        #expect(reply.appURL(team: "E0ORG")?.absoluteString
                == "slack://channel?team=E0ORG&id=C0123ABC&message=1700000000.123456&thread_ts=1699999999.000100")
        let message = try #require(SlackMessageLink("https://acme.slack.com/archives/D0DM/p1700000000123456"))
        #expect(message.appURL(team: "T0TEAM")?.absoluteString == "slack://channel?team=T0TEAM&id=D0DM&message=1700000000.123456")
    }

    @Test func oldReminderNotesGiveTheMessageAuthorChannelAndLink() throws {
        let link = try #require(URL(string: "https://acme.slack.com/archives/C0123/p1700000000123456"))
        let notes = try #require(SlackNote.compose(text: "Can you check the certs?\nBy Friday.", author: "Jane Doe", channel: "platform", link: link))
        #expect(notes == "Can you check the certs?\nBy Friday.\n\nFrom Jane Doe in #platform\nhttps://acme.slack.com/archives/C0123/p1700000000123456")
        #expect(SlackNote(parsing: notes) == SlackNote(body: "Can you check the certs?\nBy Friday.", author: "Jane Doe", channel: "platform", link: link))
        // A direct message, or a task added by link: no channel.
        let dm = try #require(SlackNote.compose(text: nil, author: "Jane Doe", channel: nil, link: link))
        #expect(SlackNote(parsing: dm) == SlackNote(author: "Jane Doe", link: link))
        #expect(SlackNote(parsing: SlackNote.compose(text: "hi", author: nil, channel: "ops", link: nil)) == SlackNote(body: "hi", channel: "ops"))
        // Notes edited in Reminders are kept as they are.
        #expect(SlackNote(parsing: "Just a note") == SlackNote(body: "Just a note"))
        #expect(SlackNote.compose(text: "  ", author: nil, channel: nil, link: nil) == nil)
    }

    @Test func readsTheWorkersTasks() throws {
        let json = #"{"task":{"id":"t1","title":"Check the certs","completed":true,"createdAt":1794580000,"updatedAt":1794589300.5,"text":"Check the certs\nby Friday","link":"https://acme.slack.com/archives/C1/p1700000000123456","author":"Jane Doe","channel":"platform","completedAt":1794589300.5,"due":{"day":"2026-11-13","time":1794589200}}}"#
        struct One: Decodable { var task: SlackTaskRecord }
        let item = SlackConnector.item(from: try JSONDecoder().decode(One.self, from: Data(json.utf8)).task)
        #expect(item.id == TaskID(source: .slack, itemID: "t1"))
        #expect(item.isCompleted && item.completedAt == Date(timeIntervalSince1970: 1794589300.5))
        #expect(item.due == Due(day: CalendarDay(year: 2026, month: 11, day: 13), time: Date(timeIntervalSince1970: 1794589200)))
        #expect(item.container == "#platform")
        #expect(item.messageURL?.absoluteString == "https://acme.slack.com/archives/C1/p1700000000123456")
        #expect(item.sourceUpdatedAt == Date(timeIntervalSince1970: 1794589300.5))

        let bare = #"{"task":{"id":"t2","title":"Hi","completed":false,"createdAt":1,"updatedAt":2,"due":{"day":"2026-11-13"}}}"#
        let plain = SlackConnector.item(from: try JSONDecoder().decode(One.self, from: Data(bare.utf8)).task)
        #expect(plain.due == Due(day: CalendarDay(year: 2026, month: 11, day: 13)) && plain.container == nil && plain.messageURL == nil)
    }

    @Test func sendsTasksTheWayTheWorkerReadsThem() throws {
        let due = Due(day: CalendarDay(year: 2026, month: 11, day: 20), time: Date(timeIntervalSince1970: 1795190400))
        let draft = SlackTaskDraft(title: "Old", link: URL(string: "https://acme.slack.com/archives/C1/p1"), channel: "ops", due: due,
                                   completedAt: Date(timeIntervalSince1970: 100), createdAt: Date(timeIntervalSince1970: 50), importKey: "reminder:X")
        let json = draft.json
        #expect(json["title"] as? String == "Old")
        #expect(json["link"] as? String == "https://acme.slack.com/archives/C1/p1")
        #expect(json["due"] as? [String: AnyHashable] == ["day": "2026-11-20", "time": 1795190400.0])
        #expect(json["completed"] as? Bool == true && json["completedAt"] as? Double == 100 && json["createdAt"] as? Double == 50)
        #expect(json["importKey"] as? String == "reminder:X")
        #expect(SlackTaskRecord.WireDue(due: Due(day: CalendarDay(year: 2026, month: 1, day: 2))).json as? [String: String] == ["day": "2026-01-02"])
    }

    @Test func keyMatchesTheWorker() {
        // The same vector as worker/test/slack.test.js.
        #expect(SlackTaskServer.key(token: "xoxp-test") == "6c4c7eb6e5aeda33784070df6e84a26fddadb007580616873bc89ca73ba39363")
    }

    @Test func messageTextIsReadable() {
        #expect(SlackText.title(fromMessage: "Can you check <https://x.com/a|the doc> with <@U123> &amp; <#C1|ops>?\nthanks")
                == "Can you check the doc with @someone & #ops?")
    }

    @Test func mentionsReadAsTheNamesSlackShows() {
        let text = "Hi <@U0ABCDEF12>. Ask <@W0GRID|kim> and <@U9UNKNOWN>, then <@U0ABCDEF12> again"
        #expect(SlackText.mentioned(text) == ["U0ABCDEF12", "W0GRID", "U9UNKNOWN"])
        #expect(SlackText.plain(text, names: ["U0ABCDEF12": "janed"]) == "Hi @janed. Ask @kim and @someone, then @janed again")
        #expect(SlackText.shownName(["name": "jane.doe", "profile": ["display_name": "janed", "real_name": "Jane Doe"]]) == "janed")
        #expect(SlackText.shownName(["name": "jane.doe", "profile": ["display_name": "", "real_name": "Jane Doe"]]) == "Jane Doe")
    }

    @Test func revokedTokenAsksToReconnect() {
        #expect(SlackConnector.error(code: "token_revoked", needed: nil).isAuthProblem)
        #expect(SlackConnector.error(code: "missing_scope", needed: "channels:history").localizedDescription.contains("channels:history"))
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
        #expect(RemindersConnector.components(for: timed!).timeZone != nil)
    }

    @Test func alarmsMoveWithTheDueDate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        func at(_ d: Int, _ h: Int) -> Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h))! }
        func due(_ d: Int, _ h: Int? = nil) -> Due { Due(day: CalendarDay(year: 2026, month: 11, day: d), time: h.map { at(d, $0) }) }
        // Today 9 PM to tomorrow 9 AM, with the alarm at the due time and one an hour before.
        #expect(RemindersConnector.moved(alarm: at(27, 21), from: due(27, 21), to: due(28, 9), calendar: calendar) == at(28, 9))
        #expect(RemindersConnector.moved(alarm: at(27, 20), from: due(27, 21), to: due(28, 9), calendar: calendar) == at(28, 8))
        // A day without a time gets one: the alarm goes to it.
        #expect(RemindersConnector.moved(alarm: at(27, 9), from: due(27), to: due(30, 14), calendar: calendar) == at(30, 14))
        // To a day without a time: same time of day, as many days later.
        #expect(RemindersConnector.moved(alarm: at(27, 9), from: due(27, 21), to: due(30), calendar: calendar) == at(30, 9))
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
