import Foundation
import Observation

/// Made-up tasks for trying layouts and states without touching real
/// accounts (`-sampleData`), and the fake source used by the tests.
@MainActor
@Observable
final class SampleConnector: SourceConnector {
    let kind: SourceKind
    var items: [TaskID: TaskItem]
    var connection: ConnectionState
    /// Titles whose writes fail, with the message to fail with.
    var failures: [String: SourceError] = [:]
    /// Titles that need the user to pick how to complete them (like a Jira workflow with two Done transitions).
    var choices: [String: [CompletionChoice]] = [:]
    var delay: Duration = .zero
    private(set) var writes: [TaskChange] = []
    private var nextID = 1000

    init(kind: SourceKind, items: [TaskItem], connected: Bool = true) {
        self.kind = kind
        self.items = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        connection = connected ? .connected(account: "Sample \(kind.name)") : .notConnected
    }

    func fetchAll() async throws -> [TaskItem] {
        try await Task.sleep(for: delay)
        return Array(items.values)
    }

    func fetch(_ id: TaskID) async throws -> TaskItem? {
        items[id]
    }

    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem {
        try await Task.sleep(for: delay)
        if let error = failures[item.title] { throw error }
        if change.completed != nil, let options = choices[item.title], !options.contains(where: { $0 == change.completionChoice }) {
            throw SourceError.needsChoice(options)
        }
        guard var current = items[item.id] else { throw SourceError.notFound("Gone.") }
        writes.append(change)
        current = change.applied(to: current)
        current.sourceUpdatedAt = .now
        items[item.id] = current
        return current
    }

    /// An edit made "in the source", outside Rover.
    func externalEdit(_ id: TaskID, _ edit: (inout TaskItem) -> Void) {
        guard var item = items[id] else { return }
        edit(&item)
        item.sourceUpdatedAt = (item.sourceUpdatedAt ?? .now).addingTimeInterval(60)
        items[id] = item
    }

    func createTargets() async throws -> [CreateTarget] {
        if kind == .slack { return [CreateTarget(source: .slack, id: "Slack", name: "Slack")] }
        let names = Set(items.values.compactMap(\.container)).sorted()
        return names.map { CreateTarget(source: kind, id: $0, name: $0) }
    }

    static let me = Person(id: "U0ME", name: "Alex Rivera", detail: "@alex")
    static let people = [me,
        Person(id: "U0001", name: "Priya Shah", detail: "@priya"),
        Person(id: "U0002", name: "Sam Okafor", detail: "@sam.okafor"),
        Person(id: "U0003", name: "Samantha Lee", detail: "@slee"),
        Person(id: "U0004", name: "Jordan Kim", detail: "@jordan")]

    func people(matching query: String, for item: TaskItem) async throws -> [Person] {
        guard kind != .reminders else { return [] }
        try await Task.sleep(for: delay)
        let needle = query.lowercased()
        return Self.people.filter { $0.name.lowercased().split(separator: " ").contains { $0.hasPrefix(needle) } }
    }

    func currentPerson() async -> Person? { kind == .reminders ? nil : Self.me }

    /// Comments by item; projects named in `serviceDesks` get internal notes and customer replies.
    var commentsByItem: [TaskID: [TaskComment]] = [:]
    var serviceDesks: Set<String> = ["IT"]

    func comments(for item: TaskItem) async throws -> CommentThread? {
        guard kind == .jira else { return nil }
        try await Task.sleep(for: delay)
        return CommentThread(comments: commentsByItem[item.id] ?? [], hasCustomers: serviceDesks.contains(item.container ?? ""))
    }

    func addComment(_ text: String, internal isInternal: Bool, to item: TaskItem) async throws {
        try await Task.sleep(for: delay)
        let isDesk = serviceDesks.contains(item.container ?? "")
        commentsByItem[item.id, default: []].append(TaskComment(id: UUID().uuidString, author: Self.me.name, created: .now,
                                                                markdown: Markdown.escape(text), isInternal: isDesk && isInternal))
    }

    /// Ways to finish Rover can't use, by item title (tests and screenshots).
    var unavailable: [String: [String]] = [:]

    func completionChoices(for item: TaskItem) async throws -> CompletionOptions? {
        try await Task.sleep(for: delay)
        return CompletionOptions(choices: choices[item.title] ?? [], unavailable: unavailable[item.title] ?? [])
    }

    func statusChoices(for item: TaskItem) async throws -> (choices: [StatusChoice], blocked: [String]) {
        guard kind == .jira else { return ([], []) }
        try await Task.sleep(for: delay)
        let all = [
            StatusChoice(transitionID: "11", label: "To Do", toStatus: "To Do", toDone: false),
            StatusChoice(transitionID: "21", label: "Start Progress → In Progress", toStatus: "In Progress", toDone: false),
            StatusChoice(transitionID: "31", label: "In Review", toStatus: "In Review", toDone: false),
            StatusChoice(transitionID: "41", label: "Done · Done", toStatus: "Done", toDone: true, resolutionID: "10000"),
            StatusChoice(transitionID: "41", label: "Done · Won't Do", toStatus: "Done", toDone: true, resolutionID: "10001"),
        ]
        return (all.filter { $0.toStatus != item.status }, ["Waiting for Customer (needs Reason)"])
    }

    /// Returned once by the next `automaticChanges` (tests).
    var automatic: [TaskID: TaskChange] = [:]

    func automaticChanges() async -> [TaskID: TaskChange] {
        defer { automatic = [:] }
        return automatic
    }

    static let effort = CreateChoice(id: "customfield_effort", name: "Effort", required: false, options: [
        .init(id: "s", name: "Small"), .init(id: "m", name: "Medium"), .init(id: "l", name: "Large"),
    ])

    func createKinds(for target: CreateTarget) async throws -> [CreateTarget.Kind] {
        kind == .jira ? [.init(id: "task", name: "Task"), .init(id: "bug", name: "Bug")] : []
    }

    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm {
        CreateForm(supportsDue: true, supportsDueTime: kind != .jira, supportsMessageLink: kind == .slack,
                   note: kind == .jira ? "Assigned to you." : nil,
                   choices: kind == .jira ? [Self.effort] : [])
    }

    func create(_ task: NewTask) async throws -> TaskItem {
        try await Task.sleep(for: delay)
        nextID += 1
        let item = TaskItem(id: TaskID(source: kind, itemID: "new-\(nextID)"), title: task.title, due: task.due,
                            container: task.target.name, reference: kind == .jira ? "NEW-\(nextID)" : nil,
                            messageURL: task.messageURL, sourceUpdatedAt: .now,
                            capabilities: Capabilities(dueTime: kind != .jira))
        items[item.id] = item
        return item
    }

    func disconnect() {
        connection = .notConnected
        items = [:]
    }
}

/// The sample data set.
@MainActor
enum SampleData {
    static func connectors() -> [SampleConnector] {
        let today = CalendarDay.today()
        func due(_ days: Int, hour: Int? = nil) -> Due {
            let day = today.adding(days: days)
            guard let hour else { return Due(day: day) }
            var components = day.components
            components.hour = hour
            return Due(day: day, time: Calendar.current.date(from: components))
        }
        let ago = { (hours: Double) in Date.now.addingTimeInterval(-hours * 3600) }
        func jira(_ id: Int, _ key: String, _ title: String, _ project: String, _ status: String, type: String = "Task", due: Due? = nil, done: Bool = false, notes: String? = nil, updated: Double) -> TaskItem {
            TaskItem(id: TaskID(source: .jira, itemID: "\(id)"), title: title, isCompleted: done, completedAt: done ? ago(30) : nil,
                     due: due, container: project, reference: key, status: status, itemType: type, assignees: [SampleConnector.me], notes: notes,
                     openURL: URL(string: "https://example.atlassian.net/browse/\(key)"), sourceUpdatedAt: ago(updated),
                     capabilities: Capabilities(dueTime: false))
        }
        func slack(_ id: Int, _ title: String, _ channel: String?, due: Due? = nil, notes: String? = nil, done: Bool = false, updated: Double) -> TaskItem {
            TaskItem(id: TaskID(source: .slack, itemID: "S\(id)"), title: title, isCompleted: done, completedAt: done ? ago(5) : nil,
                     due: due, container: channel.map { "#\($0)" }, notes: notes,
                     messageURL: URL(string: "https://example.slack.com/archives/C0SAMPLE\(id)/p176230000000010\(id)"),
                     sourceUpdatedAt: ago(updated),
                     capabilities: Capabilities(dueTime: true, editAssignee: .no("Slack tasks aren't assigned to anyone.")))
        }
        func reminder(_ id: Int, _ title: String, _ list: String, due: Due? = nil, done: Bool = false, notes: String? = nil, updated: Double) -> TaskItem {
            TaskItem(id: TaskID(source: .reminders, itemID: "R\(id)"), title: title, isCompleted: done, completedAt: done ? ago(20) : nil,
                     due: due, container: list, notes: notes, sourceUpdatedAt: ago(updated), capabilities: Capabilities(dueTime: true))
        }

        let jiraSource = SampleConnector(kind: .jira, items: [
            jira(1, "PLAT-412", "Rotate staging TLS certificates before they expire", "Platform", "In Progress", due: due(-1),
                 notes: """
                 The staging certificates for **api** and **auth** expire on Friday. Renew them with the internal CA, not Let's Encrypt.

                 • Generate CSRs for both hosts
                 • Upload to the load balancer
                 • Confirm the chain with `openssl s_client`

                 Steps are in the [certificate runbook](https://example.atlassian.net/wiki/runbook).
                 """, updated: 3),
            jira(2, "IT-1088", "Offboard contractor laptops", "IT", "To Do", due: due(0), updated: 20),
            jira(3, "PLAT-398", "Write the runbook for an identity provider outage", "Platform", "In Review", type: "Epic", updated: 50),
            jira(4, "SEC-77", "Review device policy exceptions", "Security", "To Do", type: "Bug", due: due(3), updated: 8),
            jira(5, "IT-1102", "Order replacement security keys", "IT", "Done", done: true, updated: 30),
        ])
        if let offboard = jiraSource.items.values.first(where: { $0.title == "Offboard contractor laptops" }) {
            jiraSource.commentsByItem[offboard.id] = [
                TaskComment(id: "c1", author: "Priya Shah", created: ago(26), markdown: "Three contractor laptops are due back by **Friday**.", isInternal: false),
                TaskComment(id: "c2", author: "Sam Okafor", created: ago(5), markdown: "Two are in the IT closet. Still waiting on the one shipped from Denver.", isInternal: true),
            ]
        }
        jiraSource.unavailable["Write the runbook for an identity provider outage"] = ["Resolved (needs Root cause)"]
        jiraSource.choices["Write the runbook for an identity provider outage"] = [
            CompletionChoice(id: "31", label: "Done · Done", detail: "10000"),
            CompletionChoice(id: "31", label: "Done · Won't Do", detail: "10001"),
        ]
        let slackSource = SampleConnector(kind: .slack, items: [
            slack(1, "Send the onsite agenda to facilities", "facilities", due: due(0),
                  notes: "Can you send the onsite agenda to facilities by end of day? They need the room counts.", updated: 2),
            slack(2, "Follow up on the conference room booking issue", "it-help", updated: 26),
            slack(3, "Collect feedback on the new laptop setup", nil, due: due(5), updated: 4),
            slack(4, "Share notes from Tuesday's planning", "platform", done: true, updated: 5),
        ])
        let remindersSource = SampleConnector(kind: .reminders, items: [
            reminder(1, "Call the dentist", "Personal", due: due(-2), updated: 70),
            reminder(2, "Pick up dry cleaning", "Personal", due: due(0, hour: 17), updated: 6),
            reminder(3, "Renew passport", "Personal", due: due(20), notes: "Need two photos and the old passport. Form DS-82.", updated: 100),
            reminder(4, "Book flights for December", "Travel", updated: 40),
            reminder(5, "Pay the electricity bill", "Personal", done: true, updated: 20),
        ])
        for source in [jiraSource, slackSource, remindersSource] { source.delay = .milliseconds(400) }
        return [jiraSource, slackSource, remindersSource]
    }
}
