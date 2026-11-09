import Foundation
import Observation

/// Jira Cloud through its REST API v3, signed in with your email and an API
/// token (Basic auth over HTTPS). "Complete" never assumes a workflow: Rover
/// asks Jira which transitions this issue has and uses only those.
@MainActor
@Observable
final class JiraConnector: SourceConnector {
    let kind = SourceKind.jira

    /// "acme.atlassian.net"
    private(set) var site: String?
    private(set) var email: String?
    private(set) var accountID: String?
    /// Which issues to show, as JQL. Rover adds "open, or done in the last 14 days".
    private(set) var filter: String
    /// Issue types to leave out of Rover, by name (Settings › Jira).
    private(set) var hiddenTypes: Set<String>
    /// The issue types in your filter's results at the last refresh, with how many of each.
    private(set) var typeCounts: [String: Int]

    static let defaultFilter = "assignee = currentUser()"
    private static let tokenAccount = "jira-api-token"

    private let defaults: UserDefaults
    private let http: HTTP
    private var token: String?
    private var createForms: [String: CreateFields] = [:]
    /// Project type by project ID ("service_desk", "software"…), asked once each.
    private var projectTypes: [String: String] = [:]

    init(defaults: UserDefaults = .rover, http: HTTP = HTTP(), loadToken: Bool = true) {
        self.defaults = defaults
        self.http = http
        site = defaults.string(forKey: "jira.site")
        email = defaults.string(forKey: "jira.email")
        accountID = defaults.string(forKey: "jira.accountID")
        filter = defaults.string(forKey: "jira.filter") ?? Self.defaultFilter
        hiddenTypes = Set(defaults.stringArray(forKey: "jira.hiddenTypes") ?? [])
        typeCounts = defaults.dictionary(forKey: "jira.typeCounts") as? [String: Int] ?? [:]
        token = loadToken ? Keychain.get(Self.tokenAccount) : nil
    }

    /// Takes settings and the token changed on the other device (through iCloud).
    func reloadSettings() {
        let oldSite = site
        site = defaults.string(forKey: "jira.site")
        email = defaults.string(forKey: "jira.email")
        accountID = defaults.string(forKey: "jira.accountID")
        filter = defaults.string(forKey: "jira.filter") ?? Self.defaultFilter
        hiddenTypes = Set(defaults.stringArray(forKey: "jira.hiddenTypes") ?? [])
        token = site == nil ? nil : Keychain.get(Self.tokenAccount)
        if site != oldSite { createForms = [:]; projectTypes = [:] }
    }

    var connection: ConnectionState {
        guard let site, let email, token != nil else { return .notConnected }
        return .connected(account: "\(email) on \(site)")
    }

    // MARK: - Connecting

    /// Checks the credentials with Jira before saving any of them.
    func connect(site rawSite: String, email: String, token: String) async throws {
        let site = Self.normalizedSite(rawSite)
        guard !site.isEmpty, URL(string: "https://\(site)") != nil else {
            throw SourceError.unsupported("Enter your Jira site, like yourcompany.atlassian.net.")
        }
        let email = email.trimmingCharacters(in: .whitespaces)
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let me = try await send("GET", "/rest/api/3/myself", site: site, email: email, token: token).json()
        guard let accountID = me.string("accountId") else {
            throw SourceError.server("Jira didn't say who you are. Check the site address.")
        }
        guard Keychain.set(token, for: Self.tokenAccount) else {
            throw SourceError.server("Rover couldn't save the token in your Keychain.")
        }
        self.site = site
        self.email = email
        self.token = token
        self.accountID = accountID
        defaults.set(site, forKey: "jira.site")
        defaults.set(email, forKey: "jira.email")
        defaults.set(accountID, forKey: "jira.accountID")
        defaults.set(me.string("displayName"), forKey: "jira.displayName")
    }

    /// Checks the JQL with Jira, then uses it for future refreshes.
    func setFilter(_ jql: String) async throws {
        let jql = jql.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = jql.isEmpty ? Self.defaultFilter : jql
        _ = try await search(jql: Self.query(for: candidate), limit: 1)
        filter = candidate
        defaults.set(candidate, forKey: "jira.filter")
    }

    func disconnect() {
        Keychain.delete(Self.tokenAccount)
        token = nil
        site = nil
        email = nil
        accountID = nil
        createForms = [:]
        hiddenTypes = []
        typeCounts = [:]
        for key in ["jira.site", "jira.email", "jira.accountID", "jira.displayName", "jira.hiddenTypes", "jira.typeCounts"] { defaults.removeObject(forKey: key) }
    }

    nonisolated static func normalizedSite(_ raw: String) -> String {
        var site = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for prefix in ["https://", "http://"] where site.hasPrefix(prefix) { site.removeFirst(prefix.count) }
        if let slash = site.firstIndex(of: "/") { site = String(site[..<slash]) }
        return site
    }

    // MARK: - Reading

    nonisolated static let fields = ["summary", "status", "duedate", "project", "issuetype", "updated", "statuscategorychangedate", "description", "assignee"]

    /// The user's filter, limited to open issues plus ones finished in the last two weeks.
    nonisolated static func query(for filter: String) -> String {
        let withoutOrder = filter.replacingOccurrences(of: #"(?i)\s+order\s+by\s+.*$"#, with: "", options: .regularExpression)
        return "(\(withoutOrder)) AND (statusCategory != Done OR statusCategoryChangedDate >= -14d) ORDER BY updated DESC"
    }

    func fetchAll() async throws -> [TaskItem] {
        let all = try await search(jql: Self.query(for: filter), limit: 500)
        // Hidden types are left out here rather than in the JQL, so a renamed or
        // deleted type can't make Jira reject the whole search.
        typeCounts = Self.countTypes(all)
        defaults.set(typeCounts, forKey: "jira.typeCounts")
        return all.filter { !hiddenTypes.contains($0.itemType ?? "") }
    }

    nonisolated static func countTypes(_ items: [TaskItem]) -> [String: Int] {
        items.reduce(into: [:]) { counts, item in
            if let type = item.itemType { counts[type, default: 0] += 1 }
        }
    }

    func setHidden(_ hidden: Bool, types: [String]) {
        if hidden { hiddenTypes.formUnion(types) } else { hiddenTypes.subtract(types) }
        defaults.set(Array(hiddenTypes).sorted(), forKey: "jira.hiddenTypes")
    }

    private func search(jql: String, limit: Int) async throws -> [TaskItem] {
        guard let site else { throw SourceError.notConnected(.jira) }
        var items: [TaskItem] = []
        var nextPage: String?
        repeat {
            var body: [String: Any] = ["jql": jql, "fields": Self.fields, "maxResults": min(100, limit)]
            if let nextPage { body["nextPageToken"] = nextPage }
            let page = try await request("POST", "/rest/api/3/search/jql", json: body).json()
            items += page.array("issues").compactMap { Self.item(from: $0, site: site) }
            nextPage = (page.bool("isLast") ?? true) ? nil : page.string("nextPageToken")
        } while nextPage != nil && items.count < limit
        return items
    }

    func fetch(_ id: TaskID) async throws -> TaskItem? {
        guard let site else { throw SourceError.notConnected(.jira) }
        do {
            let issue = try await request("GET", "/rest/api/3/issue/\(id.itemID)",
                                          query: [URLQueryItem(name: "fields", value: Self.fields.joined(separator: ","))]).json()
            return Self.item(from: issue, site: site)
        } catch SourceError.notFound {
            return nil
        }
    }

    nonisolated static func item(from issue: [String: Any], site: String) -> TaskItem? {
        guard let id = issue.string("id"), let key = issue.string("key"), let fields = issue.dict("fields") else { return nil }
        let status = fields.dict("status")
        let isDone = status?.dict("statusCategory")?.string("key") == "done"
        let project = fields.dict("project")
        return TaskItem(
            id: TaskID(source: .jira, itemID: id),
            title: fields.string("summary") ?? key,
            isCompleted: isDone,
            completedAt: isDone ? fields.string("statuscategorychangedate").flatMap(parseDate) : nil,
            due: fields.string("duedate").flatMap(CalendarDay.init(iso:)).map { Due(day: $0) },
            container: project?.string("name"),
            containerID: project?.string("id"),
            reference: key,
            status: status?.string("name"),
            itemType: fields.dict("issuetype")?.string("name"),
            assignees: fields.dict("assignee").flatMap(person).map { [$0] } ?? [],
            notes: JiraADF.markdown(fields["description"]),
            openURL: URL(string: "https://\(site)/browse/\(key)"),
            sourceUpdatedAt: fields.string("updated").flatMap(parseDate),
            capabilities: Capabilities(dueTime: false)
        )
    }

    nonisolated static func person(_ user: [String: Any]) -> Person? {
        guard let id = user.string("accountId") else { return nil }
        return Person(id: id, name: user.string("displayName") ?? "Someone in Jira", detail: user.string("emailAddress"))
    }

    nonisolated static func parseDate(_ string: String) -> Date? {
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: string) { return date }
        }
        return nil
    }

    // MARK: - Status

    func completionChoices(for item: TaskItem) async throws -> CompletionOptions? {
        let response = try await request("GET", "/rest/api/3/issue/\(item.id.itemID)/transitions",
                                         query: [URLQueryItem(name: "expand", value: "transitions.fields")]).json()
        let (choices, blocked) = Self.transitionChoices(response, completing: true)
        return CompletionOptions(choices: choices, unavailable: blocked)
    }

    func statusChoices(for item: TaskItem) async throws -> (choices: [StatusChoice], blocked: [String]) {
        let response = try await request("GET", "/rest/api/3/issue/\(item.id.itemID)/transitions",
                                         query: [URLQueryItem(name: "expand", value: "transitions.fields")]).json()
        return Self.statusChoices(response)
    }

    /// Every transition Jira offers now. One that needs a resolution becomes a
    /// choice per resolution; one that needs other fields is listed as blocked.
    nonisolated static func statusChoices(_ response: [String: Any]) -> (choices: [StatusChoice], blocked: [String]) {
        var choices: [StatusChoice] = []
        var blocked: [String] = []
        for transition in response.array("transitions") {
            guard let id = transition.string("id"), let name = transition.string("name"),
                  transition.bool("isAvailable") ?? true else { continue }
            let to = transition.dict("to")
            let toName = to?.string("name") ?? name
            let toDone = to?.dict("statusCategory")?.string("key") == "done"
            let label = toName.caseInsensitiveCompare(name) == .orderedSame ? name : "\(name) → \(toName)"
            var resolutions: [[String: Any]]?
            var missing: [String] = []
            for (fieldID, value) in transition.dict("fields") ?? [:] {
                guard let field = value as? [String: Any], field.bool("required") == true,
                      field.bool("hasDefaultValue") != true else { continue }
                if fieldID == "resolution" { resolutions = field.array("allowedValues") } else { missing.append(field.string("name") ?? fieldID) }
            }
            if !missing.isEmpty {
                blocked.append("\(toName) (needs \(ListFormatter.localizedString(byJoining: missing.sorted())))")
            } else if let resolutions {
                for resolution in resolutions {
                    guard let resolutionID = resolution.string("id") else { continue }
                    choices.append(StatusChoice(transitionID: id, label: "\(label) · \(resolution.string("name") ?? resolutionID)",
                                                toStatus: toName, toDone: toDone, resolutionID: resolutionID))
                }
            } else {
                choices.append(StatusChoice(transitionID: id, label: label, toStatus: toName, toDone: toDone))
            }
        }
        return (choices, blocked)
    }

    // MARK: - Comments

    func comments(for item: TaskItem) async throws -> CommentThread? {
        let serviceDesk = try await isServiceDesk(item)
        let response = try await request("GET", "/rest/api/3/issue/\(item.id.itemID)/comment", query: [
            URLQueryItem(name: "orderBy", value: "-created"),
            URLQueryItem(name: "maxResults", value: "50"),
        ]).json()
        return CommentThread(comments: response.array("comments").compactMap { Self.comment($0, serviceDesk: serviceDesk) }.reversed(),
                             hasCustomers: serviceDesk)
    }

    nonisolated static func comment(_ comment: [String: Any], serviceDesk: Bool) -> TaskComment? {
        guard let id = comment.string("id") else { return nil }
        return TaskComment(id: id, author: comment.dict("author")?.string("displayName") ?? "Someone",
                           created: comment.string("created").flatMap(parseDate),
                           markdown: JiraADF.markdown(comment["body"]) ?? "",
                           // jsdPublic is false only for service desk notes customers don't see.
                           isInternal: serviceDesk && comment.bool("jsdPublic") == false)
    }

    /// Service desk requests take Jira Service Management's comment endpoint, which
    /// is the documented way to choose internal or public; others take a plain comment.
    func addComment(_ text: String, internal isInternal: Bool, to item: TaskItem) async throws {
        if try await isServiceDesk(item) {
            _ = try await request("POST", "/rest/servicedeskapi/request/\(item.reference ?? item.id.itemID)/comment",
                                  json: ["body": text, "public": !isInternal])
        } else {
            _ = try await request("POST", "/rest/api/3/issue/\(item.id.itemID)/comment", json: ["body": Self.document(text)])
        }
    }

    private func isServiceDesk(_ item: TaskItem) async throws -> Bool {
        guard let projectID = item.containerID else { return false }
        if let type = projectTypes[projectID] { return type == "service_desk" }
        let project = try await request("GET", "/rest/api/3/project/\(projectID)").json()
        let type = project.string("projectTypeKey") ?? "unknown"
        projectTypes[projectID] = type
        return type == "service_desk"
    }

    /// Plain text as an Atlassian document: blank lines split paragraphs, single newlines become line breaks.
    nonisolated static func document(_ text: String) -> [String: Any] {
        let paragraphs = text.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
        return ["type": "doc", "version": 1, "content": paragraphs.map { paragraph -> [String: Any] in
            let lines = paragraph.components(separatedBy: "\n")
            var content: [[String: Any]] = []
            for (index, line) in lines.enumerated() {
                if index > 0 { content.append(["type": "hardBreak"]) }
                if !line.isEmpty { content.append(["type": "text", "text": line]) }
            }
            return ["type": "paragraph", "content": content]
        }]
    }

    // MARK: - People

    /// Jira's own list of who can be assigned this issue.
    func people(matching query: String, for item: TaskItem) async throws -> [Person] {
        let response = try await request("GET", "/rest/api/3/user/assignable/search", query: [
            URLQueryItem(name: "issueKey", value: item.reference ?? item.id.itemID),
            URLQueryItem(name: "query", value: query),
            URLQueryItem(name: "maxResults", value: "10"),
        ])
        let users = (try? JSONSerialization.jsonObject(with: response.data)) as? [[String: Any]] ?? []
        return users.filter { $0.bool("active") != false }.compactMap(Self.person)
    }

    func currentPerson() async -> Person? {
        guard let accountID else { return nil }
        if let name = defaults.string(forKey: "jira.displayName") { return Person(id: accountID, name: name, detail: email) }
        guard let me = try? await request("GET", "/rest/api/3/myself").json(), let name = me.string("displayName") else { return nil }
        defaults.set(name, forKey: "jira.displayName")
        return Person(id: accountID, name: name, detail: email)
    }

    // MARK: - Writing

    func editCapabilities(for item: TaskItem) async throws -> Capabilities {
        let meta = try await request("GET", "/rest/api/3/issue/\(item.id.itemID)/editmeta").json()
        let fields = meta.dict("fields") ?? [:]
        var capabilities = item.capabilities
        capabilities.editTitle = fields["summary"] != nil ? .yes : .no("Jira doesn't let you edit this issue's summary.")
        capabilities.editDue = fields["duedate"] != nil ? .yes
            : .no("This issue's edit screen in Jira has no Due date field.")
        return capabilities
    }

    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem {
        let key = item.reference ?? item.id.itemID
        var fields: [String: Any] = [:]
        if let title = change.title { fields["summary"] = title }
        if let due = change.due { fields["duedate"] = due.value.map { $0.day.iso as Any } ?? NSNull() }

        // Edit while the issue is open: some workflows lock fields once it's done.
        let reopening = change.completed == false || (item.isCompleted && change.transition?.toDone == false)
        if !fields.isEmpty && !reopening { try await editFields(fields, item.id.itemID) }
        // Its own endpoint, so it works even when the edit screen has no Assignee field.
        if let assignee = change.assignee {
            _ = try await request("PUT", "/rest/api/3/issue/\(item.id.itemID)/assignee",
                                  json: ["accountId": assignee.value.map { $0.id as Any } ?? NSNull()])
        }
        if let completed = change.completed {
            let choice = try await transitionChoice(for: item, key: key, completing: completed, chosen: change.completionChoice)
            var body: [String: Any] = ["transition": ["id": choice.id]]
            if let resolution = choice.detail { body["fields"] = ["resolution": ["id": resolution]] }
            _ = try await request("POST", "/rest/api/3/issue/\(item.id.itemID)/transitions", json: body)
        }
        if let transition = change.transition {
            var body: [String: Any] = ["transition": ["id": transition.transitionID]]
            if let resolution = transition.resolutionID { body["fields"] = ["resolution": ["id": resolution]] }
            _ = try await request("POST", "/rest/api/3/issue/\(item.id.itemID)/transitions", json: body)
        }
        if !fields.isEmpty && reopening { try await editFields(fields, item.id.itemID) }

        guard let confirmed = try await fetch(item.id) else {
            throw SourceError.notFound("Jira saved the change but \(key) is no longer visible to you.")
        }
        return confirmed
    }

    private func editFields(_ fields: [String: Any], _ id: String) async throws {
        _ = try await request("PUT", "/rest/api/3/issue/\(id)", json: ["fields": fields])
    }

    /// The transition to use, from the ones Jira offers for this issue right now.
    private func transitionChoice(for item: TaskItem, key: String, completing: Bool, chosen: CompletionChoice?) async throws -> CompletionChoice {
        let response = try await request("GET", "/rest/api/3/issue/\(item.id.itemID)/transitions",
                                         query: [URLQueryItem(name: "expand", value: "transitions.fields")]).json()
        let (choices, blocked) = Self.transitionChoices(response, completing: completing)
        if let chosen, choices.contains(chosen) { return chosen }
        if choices.count == 1 { return choices[0] }
        if choices.count > 1 { throw SourceError.needsChoice(choices) }
        let verb = completing ? "complete" : "reopen"
        if !blocked.isEmpty {
            throw SourceError.unsupported("To \(verb) \(key), Jira needs fields Rover can't fill: \(ListFormatter.localizedString(byJoining: blocked)). Open it in Jira to finish.")
        }
        let target = completing ? "a Done status" : "an open status"
        throw SourceError.unsupported("\(key)'s workflow has no transition to \(target) that you can use. Open it in Jira to change it.")
    }

    /// Transitions that move the issue into (or out of) Jira's Done category.
    /// A transition that needs a resolution becomes one choice per resolution;
    /// one that needs other fields is reported as blocked.
    nonisolated static func transitionChoices(_ response: [String: Any], completing: Bool) -> (choices: [CompletionChoice], blocked: [String]) {
        var choices: [CompletionChoice] = []
        var blocked: [String] = []
        for transition in response.array("transitions") {
            guard let id = transition.string("id"), let name = transition.string("name"),
                  transition.bool("isAvailable") ?? true else { continue }
            let to = transition.dict("to")
            guard (to?.dict("statusCategory")?.string("key") == "done") == completing else { continue }
            let toName = to?.string("name")
            let label = toName.map { $0.caseInsensitiveCompare(name) == .orderedSame ? name : "\(name) → \($0)" } ?? name

            let fields = transition.dict("fields") ?? [:]
            var resolutions: [[String: Any]]?
            var missing: [String] = []
            for (fieldID, value) in fields {
                guard let field = value as? [String: Any], field.bool("required") == true,
                      field.bool("hasDefaultValue") != true else { continue }
                if fieldID == "resolution" {
                    resolutions = field.array("allowedValues")
                } else {
                    missing.append(field.string("name") ?? fieldID)
                }
            }
            if !missing.isEmpty {
                blocked.append("\(toName ?? name) (needs \(ListFormatter.localizedString(byJoining: missing.sorted())))")
            } else if let resolutions {
                for resolution in resolutions {
                    guard let resolutionID = resolution.string("id") else { continue }
                    choices.append(CompletionChoice(id: id, label: "\(label) · \(resolution.string("name") ?? resolutionID)",
                                                    detail: resolutionID))
                }
            } else {
                choices.append(CompletionChoice(id: id, label: label))
            }
        }
        return (choices, Array(Set(blocked)).sorted())
    }

    // MARK: - Creating

    func createTargets() async throws -> [CreateTarget] {
        var targets: [CreateTarget] = []
        var start = 0
        while true {
            let page = try await request("GET", "/rest/api/3/project/search", query: [
                URLQueryItem(name: "action", value: "create"),
                URLQueryItem(name: "orderBy", value: "name"),
                URLQueryItem(name: "startAt", value: String(start)),
                URLQueryItem(name: "maxResults", value: "100"),
            ]).json()
            let values = page.array("values")
            targets += values.compactMap { project in
                guard let id = project.string("id"), let name = project.string("name") else { return nil }
                let key = project.string("key").map { " (\($0))" } ?? ""
                return CreateTarget(source: .jira, id: id, name: name + key)
            }
            start += values.count
            if values.isEmpty || page.bool("isLast") ?? true || targets.count >= 500 { break }
        }
        return targets
    }

    func createKinds(for target: CreateTarget) async throws -> [CreateTarget.Kind] {
        let response = try await request("GET", "/rest/api/3/issue/createmeta/\(target.id)/issuetypes",
                                         query: [URLQueryItem(name: "maxResults", value: "100")]).json()
        let types = response["issueTypes"] != nil ? response.array("issueTypes") : response.array("values")
        return types.compactMap { type in
            guard let id = type.string("id"), let name = type.string("name"), type.bool("subtask") != true else { return nil }
            return CreateTarget.Kind(id: id, name: name)
        }
    }

    private struct CreateFields {
        var ids: Set<String>
        var blockers: [String]
        var choices: [CreateChoice]
    }

    /// Fields Rover fills itself; anything else required (without a default) blocks creating from Rover.
    private static let handledFields: Set<String> = ["summary", "project", "issuetype", "reporter", "assignee", "duedate"]

    private func createFields(project: String, type: String) async throws -> CreateFields {
        let cacheKey = "\(project)/\(type)"
        if let cached = createForms[cacheKey] { return cached }
        var ids: Set<String> = []
        var blockers: [String] = []
        var choices: [CreateChoice] = []
        var start = 0
        while true {
            let response = try await request("GET", "/rest/api/3/issue/createmeta/\(project)/issuetypes/\(type)", query: [
                URLQueryItem(name: "startAt", value: String(start)),
                URLQueryItem(name: "maxResults", value: "200"),
            ]).json()
            let fields = response["fields"] != nil ? response.array("fields") : response.array("values")
            for field in fields {
                guard let id = field.string("fieldId") ?? field.string("key") else { continue }
                ids.insert(id)
                if let choice = Self.choice(field, id: id), !Self.handledFields.contains(id) {
                    choices.append(choice)
                } else if field.bool("required") == true, field.bool("hasDefaultValue") != true, !Self.handledFields.contains(id) {
                    blockers.append(field.string("name") ?? id)
                }
            }
            start += fields.count
            if fields.isEmpty || response.bool("isLast") ?? true { break }
        }
        let result = CreateFields(ids: ids, blockers: blockers, choices: choices)
        createForms[cacheKey] = result
        return result
    }

    /// A single-select field ("option" in Jira's schema, like a custom "Effort" dropdown), which Rover can fill.
    nonisolated static func choice(_ field: [String: Any], id: String) -> CreateChoice? {
        guard (field["schema"] as? [String: Any])?["type"] as? String == "option" else { return nil }
        let options = field.array("allowedValues").compactMap { value -> CreateChoice.Option? in
            guard let id = value.string("id"), let name = value.string("value"), value.bool("disabled") != true else { return nil }
            return CreateChoice.Option(id: id, name: name)
        }
        guard !options.isEmpty else { return nil }
        let defaultID = (field["defaultValue"] as? [String: Any])?.string("id")
        return CreateChoice(id: id, name: field.string("name") ?? id, required: field.bool("required") == true,
                            options: options, defaultID: options.contains { $0.id == defaultID } ? defaultID : nil)
    }

    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm {
        guard let kindID else { return CreateForm(supportsDue: false, blockers: ["Choose an issue type."]) }
        let fields = try await createFields(project: target.id, type: kindID)
        var blockers: [String] = []
        if !fields.blockers.isEmpty {
            blockers.append("This issue type needs fields Rover can't fill (\(ListFormatter.localizedString(byJoining: fields.blockers))). Create it in Jira instead.")
        }
        let assigns = fields.ids.contains("assignee") && accountID != nil
        return CreateForm(
            supportsDue: fields.ids.contains("duedate"),
            blockers: blockers,
            note: assigns ? "Assigned to you." : "Jira won't let Rover assign it to you, so it may not show in Rover after the next refresh.",
            choices: fields.choices
        )
    }

    func create(_ task: NewTask) async throws -> TaskItem {
        guard let type = task.kindID else { throw SourceError.unsupported("Choose an issue type.") }
        let form = try await createFields(project: task.target.id, type: type)
        var fields: [String: Any] = [
            "project": ["id": task.target.id],
            "issuetype": ["id": type],
            "summary": task.title,
        ]
        if let due = task.due, form.ids.contains("duedate") { fields["duedate"] = due.day.iso }
        if let text = task.description, form.ids.contains("description") { fields["description"] = Self.document(text) }
        if let accountID, form.ids.contains("assignee") { fields["assignee"] = ["accountId": accountID] }
        for choice in form.choices {
            if let optionID = task.choices[choice.id], choice.options.contains(where: { $0.id == optionID }) {
                fields[choice.id] = ["id": optionID]
            }
        }
        let created = try await request("POST", "/rest/api/3/issue", json: ["fields": fields]).json()
        guard let id = created.string("id"), let item = try await fetch(TaskID(source: .jira, itemID: id)) else {
            throw SourceError.server("Jira created the issue but Rover couldn't load it. Refresh to see it.")
        }
        return item
    }

    // MARK: - HTTP

    private func request(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Any? = nil) async throws -> HTTP.Response {
        guard let site, let email, let token else { throw SourceError.notConnected(.jira) }
        return try await send(method, path, query: query, json: json, site: site, email: email, token: token)
    }

    private func send(_ method: String, _ path: String, query: [URLQueryItem] = [], json: Any? = nil,
                      site: String, email: String, token: String) async throws -> HTTP.Response {
        var components = URLComponents()
        components.scheme = "https"
        components.host = site
        components.path = path
        if !query.isEmpty { components.queryItems = query }
        guard let url = components.url else { throw SourceError.unsupported("That Jira site address isn't valid.") }
        var request = try URLRequest(url: url, method: method, json: json)
        let credentials = Data("\(email):\(token)".utf8).base64EncodedString()
        request.setValue("Basic \(credentials)", forHTTPHeaderField: "Authorization")
        let response: HTTP.Response
        do {
            response = try await http.send(request)
        } catch {
            throw SourceError.from(error, source: .jira)
        }
        if (200..<300).contains(response.status) { return response }
        throw Self.error(for: response)
    }

    nonisolated static func error(for response: HTTP.Response) -> SourceError {
        let detail = errorDetail(response)
        switch response.status {
        case 401:
            return .unauthorized(.jira, "Jira didn't accept your API token. It may have expired or been revoked. Reconnect Jira in Settings.")
        case 403:
            return .forbidden(detail.map { "Jira says you can't do that: \($0)" } ?? "Jira says you don't have permission to do that.")
        case 404:
            return .notFound(detail ?? "Jira couldn't find that issue, or you no longer have access to it.")
        case 429:
            return .rateLimited(.jira, retryAfter: response.retryAfter)
        case 400..<500:
            return .server(detail.map { "Jira didn't accept the change: \($0)" } ?? "Jira didn't accept the change (HTTP \(response.status)).")
        default:
            return .server("Jira had a problem (HTTP \(response.status)). Try again shortly.")
        }
    }

    nonisolated private static func errorDetail(_ response: HTTP.Response) -> String? {
        guard let body = try? response.json() else { return nil }
        var messages = (body["errorMessages"] as? [String]) ?? []
        if let errors = body["errors"] as? [String: Any] {
            messages += errors.sorted { $0.key < $1.key }.compactMap { $0.value as? String }
        }
        return messages.isEmpty ? nil : messages.joined(separator: " ")
    }
}
