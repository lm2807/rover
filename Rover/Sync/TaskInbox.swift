import Foundation
import Network

/// Lets Tinycast's "Add Rover Task" create tasks through Rover, so they're saved the same
/// way the New Task sheet saves them and Rover's credentials never leave Rover.
///
/// It listens on the loopback interface only, so nothing off this Mac can reach it, and
/// answers only requests that `LocalHTTP.isAllowed` accepts. It's up only while Rover is open.
///
///   GET  /v1/targets  the connected services and where each can create (projects, lists)
///   GET  /v1/form?source=jira&target=<id>  the dropdowns that target takes (a Jira "Effort")
///   POST /v1/tasks    {"source": "jira", "target": "<id>", "title": "…", "choices": {"<field>": "<option>"}}
@MainActor
final class TaskInbox {
    private let store: TaskStore
    private let port: UInt16
    private var listener: NWListener?

    init(store: TaskStore, port: UInt16) {
        self.store = store
        self.port = port
    }

    func start() {
        let parameters = NWParameters.tcp
        parameters.requiredInterfaceType = .loopback
        parameters.acceptLocalOnly = true
        parameters.allowLocalEndpointReuse = true
        guard let endpointPort = NWEndpoint.Port(rawValue: port),
              let listener = try? NWListener(using: parameters, on: endpointPort) else { return }
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        listener.start(queue: .main)
        self.listener = listener
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: .main)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [weak self] content, _, isComplete, error in
            MainActor.assumeIsolated {
                guard let self else { return connection.cancel() }
                let buffer = buffer + (content ?? Data())
                switch LocalHTTP.parse(buffer) {
                case .incomplete where !isComplete && error == nil:
                    self.receive(on: connection, buffer: buffer)
                case .request(let request):
                    Task {
                        let (status, json) = await self.respond(to: request)
                        self.send(LocalHTTP.response(status: status, json: json), on: connection)
                    }
                default:
                    self.send(LocalHTTP.response(status: 400, json: ["error": "Rover couldn't read that request."]), on: connection)
                }
            }
        }
    }

    private func send(_ data: Data, on connection: NWConnection) {
        connection.send(content: data, completion: .contentProcessed { _ in connection.cancel() })
    }

    func respond(to request: LocalHTTP.Request) async -> (Int, Any) {
        guard LocalHTTP.isAllowed(request, port: port) else {
            return (403, ["error": "Only Tinycast on this Mac can add tasks to Rover."])
        }
        let url = URLComponents(string: request.path)
        let query = Dictionary((url?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        switch (request.method, url?.path ?? request.path) {
        case ("GET", "/v1/targets"): return (200, ["sources": await targets()])
        case ("GET", "/v1/form"): return await form(source: query["source"] ?? "", target: query["target"] ?? "")
        case ("POST", "/v1/tasks"): return await create(request.body)
        default: return (404, ["error": "Rover doesn't know \(request.method) \(request.path)."])
        }
    }

    private func targets() async -> [[String: Any]] {
        var sources: [[String: Any]] = []
        for kind in SourceKind.allCases {
            var entry: [String: Any] = ["id": kind.rawValue, "name": kind.fullName, "noun": kind.containerNoun, "targets": []]
            if let connector = store.connector(for: kind), connector.connection.isUsable {
                do {
                    entry["targets"] = try await connector.createTargets().map { ["id": $0.id, "name": $0.name] }
                } catch {
                    entry["error"] = SourceError.from(error, source: kind).localizedDescription
                }
            } else {
                entry["error"] = "\(kind.fullName) isn't connected in Rover."
            }
            sources.append(entry)
        }
        return sources
    }

    private struct Prepared {
        var kind: SourceKind
        var target: CreateTarget
        var kindID: String?
        var form: CreateForm
    }

    /// The same steps as the New Task sheet: the remembered or "Task" issue type, and no
    /// create when the source needs fields Rover can't fill. Fails with the answer to send.
    private func prepare(source: String, target targetID: String) async -> Result<Prepared, Failure> {
        guard let kind = SourceKind(rawValue: source) else {
            return .failure(Failure(400, "Rover needs a source, a target and a title."))
        }
        guard let connector = store.connector(for: kind), connector.connection.isUsable else {
            return .failure(Failure(422, "\(kind.fullName) isn't connected in Rover."))
        }
        do {
            guard let target = try await connector.createTargets().first(where: { $0.id == targetID }) else {
                return .failure(Failure(422, "Rover can't create in that \(kind.containerNoun) anymore."))
            }
            let kinds = try await connector.createKinds(for: target)
            let kindID = CreateDefaults.kindID(in: kinds, for: target)
            let form = try await connector.createForm(for: target, kindID: kindID)
            guard form.blockers.isEmpty else { return .failure(Failure(422, form.blockers.joined(separator: " "))) }
            return .success(Prepared(kind: kind, target: target, kindID: kindID, form: form))
        } catch {
            return .failure(Failure(error, kind: kind))
        }
    }

    private struct Failure: Error {
        var status: Int
        var message: String
        init(_ status: Int, _ message: String) { self.status = status; self.message = message }
        init(_ error: Error, kind: SourceKind, creating: Bool = false) {
            let problem = SourceError.from(error, source: kind)
            let lead = creating ? "\(kind.name) didn't create it. " : ""
            self.init(problem.isTransient ? 503 : 422, lead + problem.localizedDescription)
        }
        var answer: (Int, Any) { (status, ["error": message]) }
    }

    private func form(source: String, target: String) async -> (Int, Any) {
        switch await prepare(source: source, target: target) {
        case .failure(let failure): return failure.answer
        case .success(let prepared):
            let choices: [[String: Any]] = prepared.form.choices.map { choice in
                var entry: [String: Any] = ["id": choice.id, "name": choice.name, "required": choice.required,
                                            "options": choice.options.map { ["id": $0.id, "name": $0.name] }]
                entry["default"] = choice.defaultID
                return entry
            }
            return (200, ["choices": choices])
        }
    }

    private struct NewTaskBody: Decodable {
        var source: String
        var target: String
        var title: String
        var choices: [String: String]?
    }

    private func create(_ body: Data) async -> (Int, Any) {
        guard let request = try? JSONDecoder().decode(NewTaskBody.self, from: body) else {
            return (400, ["error": "Rover needs a source, a target and a title."])
        }
        let title = request.title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return (400, ["error": "Type a title first."]) }
        let prepared: Prepared
        switch await prepare(source: request.source, target: request.target) {
        case .failure(let failure): return failure.answer
        case .success(let value): prepared = value
        }
        var picked: [String: String] = [:]
        for (fieldID, optionID) in request.choices ?? [:] where !optionID.isEmpty {
            guard let choice = prepared.form.choices.first(where: { $0.id == fieldID }) else { continue }
            guard choice.options.contains(where: { $0.id == optionID }) else {
                return (422, ["error": "That isn't one of the \(choice.name) options anymore. Reload and pick again."])
            }
            picked[fieldID] = optionID
        }
        let missing = prepared.form.missingChoices(in: picked)
        guard missing.isEmpty else {
            return (422, ["error": "Choose \(ListFormatter.localizedString(byJoining: missing)) first."])
        }
        do {
            let item = try await store.create(NewTask(target: prepared.target, kindID: prepared.kindID, title: title,
                                                      choices: picked))
            var created: [String: Any] = ["title": item.title, "service": prepared.kind.name, "place": prepared.target.name]
            created["reference"] = item.reference
            created["url"] = item.openURL?.absoluteString
            return (201, created)
        } catch {
            return Failure(error, kind: prepared.kind, creating: true).answer
        }
    }
}
