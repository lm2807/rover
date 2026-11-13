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
///   POST /v1/tasks    {"source": "jira", "target": "<id>", "title": "…", "choices": {"<field>": "<option>"},
///                      "due": {"day": "2026-11-13", "time": "<ISO 8601, where the source keeps one>"}}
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

    private var creator: TaskCreator {
        let store = store
        return TaskCreator(connectors: SourceKind.allCases.compactMap { store.connector(for: $0) }) { try await store.create($0) }
    }

    private static func answer(_ failure: TaskCreator.Failure) -> (Int, Any) {
        let status = switch failure.kind {
        case .badRequest: 400
        case .refused: 422
        case .transient: 503
        }
        return (status, ["error": failure.message])
    }

    private static func failure(_ error: Error) -> TaskCreator.Failure {
        error as? TaskCreator.Failure ?? TaskCreator.Failure(kind: .refused, message: error.localizedDescription)
    }

    private func form(source: String, target: String) async -> (Int, Any) {
        guard let kind = SourceKind(rawValue: source) else { return (400, ["error": "Rover needs a source and a target."]) }
        do {
            let prepared = try await creator.prepare(source: kind, targetID: target)
            let choices: [[String: Any]] = prepared.form.choices.map { choice in
                var entry: [String: Any] = ["id": choice.id, "name": choice.name, "required": choice.required,
                                            "options": choice.options.map { ["id": $0.id, "name": $0.name] }]
                entry["default"] = choice.defaultID
                return entry
            }
            return (200, ["choices": choices, "due": prepared.form.supportsDue, "dueTime": prepared.form.supportsDueTime])
        } catch {
            return Self.answer(Self.failure(error))
        }
    }

    private struct NewTaskBody: Decodable {
        var source: String
        var target: String
        var title: String
        var choices: [String: String]?
        var due: DueBody?
    }

    private struct DueBody: Decodable {
        var day: String
        var time: String?
    }

    private func create(_ body: Data) async -> (Int, Any) {
        guard let request = try? JSONDecoder().decode(NewTaskBody.self, from: body),
              let kind = SourceKind(rawValue: request.source) else {
            return (400, ["error": "Rover needs a source, a target and a title."])
        }
        var due: Due?
        if let body = request.due {
            guard let day = CalendarDay(iso: body.day) else { return (400, ["error": "Rover couldn't read that due date."]) }
            // JavaScript's toISOString() always has milliseconds.
            due = Due(day: day, time: body.time.flatMap { try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0) })
        }
        do {
            let (item, prepared) = try await creator.create(title: request.title, source: kind, targetID: request.target,
                                                            choices: request.choices ?? [:], due: due)
            var created: [String: Any] = ["title": item.title, "service": kind.name, "place": prepared.target.name]
            created["reference"] = item.reference
            created["url"] = item.openURL?.absoluteString
            return (201, created)
        } catch {
            return Self.answer(Self.failure(error))
        }
    }
}
