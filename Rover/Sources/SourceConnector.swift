import Foundation

/// The boundary around one service. Everything provider-specific (APIs, field
/// mapping, workflows) stays behind it; `TaskStore` only sees `TaskItem`s.
@MainActor
protocol SourceConnector: AnyObject {
    var kind: SourceKind { get }
    var connection: ConnectionState { get }
    /// A partial problem from the last fetch that didn't stop it (one Slack List unreadable).
    var warning: String? { get }

    /// Every item Rover should show: open ones, plus ones completed recently.
    func fetchAll() async throws -> [TaskItem]
    /// The item as the source has it now; nil when it no longer exists.
    func fetch(_ id: TaskID) async throws -> TaskItem?
    /// Writes `change` to the source and returns the item as the source confirms it.
    /// Throws `SourceError.needsChoice` when completing needs the user to pick how.
    func apply(_ change: TaskChange, to item: TaskItem) async throws -> TaskItem
    /// What can be edited on this item right now (Jira asks the server; others know already).
    func editCapabilities(for item: TaskItem) async throws -> Capabilities

    func createTargets() async throws -> [CreateTarget]
    /// Kinds to choose from within a target (Jira issue types); empty when the source has none.
    func createKinds(for target: CreateTarget) async throws -> [CreateTarget.Kind]
    func createForm(for target: CreateTarget, kindID: String?) async throws -> CreateForm
    func create(_ task: NewTask) async throws -> TaskItem

    /// People who could be assigned `item`, matching what's been typed.
    func people(matching query: String, for item: TaskItem) async throws -> [Person]
    /// You, as this source knows you (for "Assign to Me").
    func currentPerson() async -> Person?
    /// Changes Rover should make on its own after a fetch (Slack: assign new items to you).
    func automaticChanges() async -> [TaskID: TaskChange]

    /// The ways to complete the item, asked before completing so Rover can ask you first
    /// when there's more than one (Jira). Nil means just complete it.
    func completionChoices(for item: TaskItem) async throws -> [CompletionChoice]?
    /// Statuses the item can move to now (Jira); empty when the source has none.
    func statusChoices(for item: TaskItem) async throws -> (choices: [StatusChoice], blocked: [String])
    /// The item's comments, or nil when the source has none (only Jira does).
    func comments(for item: TaskItem) async throws -> CommentThread?
    /// Adds a comment. `internal` matters only for service desk requests.
    func addComment(_ text: String, internal isInternal: Bool, to item: TaskItem) async throws

    /// Forgets credentials and settings for this source.
    func disconnect()
}

extension SourceConnector {
    var warning: String? { nil }
    func editCapabilities(for item: TaskItem) async throws -> Capabilities { item.capabilities }
    func createKinds(for target: CreateTarget) async throws -> [CreateTarget.Kind] { [] }
    func people(matching query: String, for item: TaskItem) async throws -> [Person] { [] }
    func currentPerson() async -> Person? { nil }
    func automaticChanges() async -> [TaskID: TaskChange] { [:] }
    func completionChoices(for item: TaskItem) async throws -> [CompletionChoice]? { nil }
    func statusChoices(for item: TaskItem) async throws -> (choices: [StatusChoice], blocked: [String]) { ([], []) }
    func comments(for item: TaskItem) async throws -> CommentThread? { nil }
    func addComment(_ text: String, internal isInternal: Bool, to item: TaskItem) async throws {
        throw SourceError.unsupported("\(kind.name) doesn't have comments.")
    }
}

nonisolated enum ConnectionState: Equatable, Sendable {
    case notConnected
    /// Connected; `account` describes who/where ("dan@example.com on acme.atlassian.net").
    case connected(account: String)
    /// Set up, but the source refused us (expired token, permission turned off).
    case needsAttention(String)

    var isConnected: Bool { if case .notConnected = self { false } else { true } }
    var isUsable: Bool { if case .connected = self { true } else { false } }
}

/// Failures, worded for the person reading them.
nonisolated enum SourceError: LocalizedError, Equatable, Sendable {
    case notConnected(SourceKind)
    /// Credentials expired, revoked or wrong: reconnect.
    case unauthorized(SourceKind, String)
    case forbidden(String)
    case offline
    case notFound(String)
    case rateLimited(SourceKind, retryAfter: TimeInterval?)
    /// The source can't do this; the message says why.
    case unsupported(String)
    /// The source offers several ways to do this; ask the user.
    case needsChoice([CompletionChoice])
    case server(String)

    var errorDescription: String? {
        switch self {
        case .notConnected(let source): "\(source.fullName) isn't connected."
        case .unauthorized(_, let message): message
        case .forbidden(let message): message
        case .offline: "You're offline. Rover will try again when you're back online."
        case .notFound(let message): message
        case .rateLimited(let source, let after):
            if let after { "\(source.name) asked Rover to slow down. Try again in \(Int(after.rounded(.up))) seconds." }
            else { "\(source.name) asked Rover to slow down. Try again in a minute." }
        case .unsupported(let message): message
        case .needsChoice: "Choose how to finish this."
        case .server(let message): message
        }
    }

    var isAuthProblem: Bool { if case .unauthorized = self { true } else { false } }

    /// Worth retrying as is, later.
    var isTransient: Bool {
        switch self {
        case .offline, .rateLimited: true
        default: false
        }
    }

    static func from(_ error: Error, source: SourceKind) -> SourceError {
        if let error = error as? SourceError { return error }
        if let error = error as? URLError {
            switch error.code {
            case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff,
                 .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed, .timedOut:
                return .offline
            default:
                return .server("Couldn't reach \(source.name): \(error.localizedDescription)")
            }
        }
        return .server(error.localizedDescription)
    }
}
