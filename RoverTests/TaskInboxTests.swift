import Foundation
import Testing
@testable import Rover

@Suite("Tinycast endpoint")
struct TaskInboxTests {
    private static let port: UInt16 = 51735

    private static func raw(_ lines: [String], body: String = "") -> Data {
        Data((lines.joined(separator: "\r\n") + "\r\n\r\n" + body).utf8)
    }

    private static func tinycast(_ method: String, _ path: String, body: String = "", extra: [String] = []) -> Data {
        raw(["\(method) \(path) HTTP/1.1", "Host: 127.0.0.1:\(port)", "X-Rover-Client: tinycast",
             "Content-Length: \(body.utf8.count)"] + extra, body: body)
    }

    private static func request(_ data: Data) throws -> LocalHTTP.Request {
        guard case .request(let request) = LocalHTTP.parse(data) else { throw CancellationError() }
        return request
    }

    @Test func readsARequestWithItsBody() throws {
        let request = try Self.request(Self.tinycast("POST", "/v1/tasks", body: #"{"title":"Fix printer"}"#))
        #expect(request.method == "POST")
        #expect(request.path == "/v1/tasks")
        #expect(request.headers["x-rover-client"] == "tinycast")
        #expect(String(data: request.body, encoding: .utf8) == #"{"title":"Fix printer"}"#)
    }

    @Test func waitsForTheRestOfARequest() {
        let whole = Self.tinycast("POST", "/v1/tasks", body: #"{"title":"Fix printer"}"#)
        #expect(LocalHTTP.parse(whole.prefix(20)) == .incomplete)
        #expect(LocalHTTP.parse(whole.dropLast(3)) == .incomplete)
    }

    @Test func refusesWhatIsntHTTP() {
        #expect(LocalHTTP.parse(Data("hello\r\n\r\n".utf8)) == .invalid)
        #expect(LocalHTTP.parse(Data(repeating: 65, count: LocalHTTP.maxRequestBytes + 1)) == .invalid)
    }

    @Test func letsInOnlyTinycastOnThisMac() throws {
        let tinycast = try Self.request(Self.tinycast("GET", "/v1/targets"))
        #expect(LocalHTTP.isAllowed(tinycast, port: Self.port))

        let fromBrowser = try Self.request(Self.tinycast("GET", "/v1/targets", extra: ["Origin: https://evil.example"]))
        #expect(!LocalHTTP.isAllowed(fromBrowser, port: Self.port))

        let noHeader = try Self.request(Self.raw(["GET /v1/targets HTTP/1.1", "Host: 127.0.0.1:\(Self.port)"]))
        #expect(!LocalHTTP.isAllowed(noHeader, port: Self.port))

        let rebound = try Self.request(Self.raw(["GET /v1/targets HTTP/1.1", "Host: evil.example:\(Self.port)",
                                                 "X-Rover-Client: tinycast"]))
        #expect(!LocalHTTP.isAllowed(rebound, port: Self.port))
    }

    @Test @MainActor func createsInTheSourceAndListsTargets() async throws {
        let store = TaskStore(connectors: SampleData.connectors(), persistence: nil)
        await store.refresh()
        let inbox = TaskInbox(store: store, port: Self.port)

        let (status, json) = await inbox.respond(to: try Self.request(Self.tinycast("GET", "/v1/targets")))
        #expect(status == 200)
        let sources = try #require((json as? [String: Any])?["sources"] as? [[String: Any]])
        let jira = try #require(sources.first { $0["id"] as? String == "jira" })
        let target = try #require((jira["targets"] as? [[String: String]])?.first?["id"])

        let body = #"{"source":"jira","target":"\#(target)","title":"Fix the printer"}"#
        let (created, answer) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: body)))
        #expect(created == 201)
        #expect((answer as? [String: Any])?["title"] as? String == "Fix the printer")
        #expect(store.tasks.contains { $0.item.title == "Fix the printer" })
    }

    @Test @MainActor func offersAndChecksDropdowns() async throws {
        let store = TaskStore(connectors: SampleData.connectors(), persistence: nil)
        await store.refresh()
        let inbox = TaskInbox(store: store, port: Self.port)
        let target = try #require(try await store.connector(for: .jira)?.createTargets().first?.id)

        let (status, json) = await inbox.respond(to: try Self.request(Self.tinycast("GET", "/v1/form?source=jira&target=\(target)")))
        #expect(status == 200)
        let choices = try #require((json as? [String: Any])?["choices"] as? [[String: Any]])
        #expect(choices.first?["name"] as? String == "Effort")

        let stale = #"{"source":"jira","target":"\#(target)","title":"Fix it","choices":{"customfield_effort":"xl"}}"#
        let (refused, _) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: stale)))
        #expect(refused == 422)

        let picked = #"{"source":"jira","target":"\#(target)","title":"Fix it","choices":{"customfield_effort":"m"}}"#
        let (created, _) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: picked)))
        #expect(created == 201)
    }

    @Test @MainActor func takesADueDateWhereTheSourceHasOne() async throws {
        let store = TaskStore(connectors: SampleData.connectors(), persistence: nil)
        await store.refresh()
        let inbox = TaskInbox(store: store, port: Self.port)
        let jira = try #require(try await store.connector(for: .jira)?.createTargets().first?.id)
        let reminders = try #require(try await store.connector(for: .reminders)?.createTargets().first?.id)

        let (_, form) = await inbox.respond(to: try Self.request(Self.tinycast("GET", "/v1/form?source=jira&target=\(jira)")))
        #expect((form as? [String: Any])?["due"] as? Bool == true)
        #expect((form as? [String: Any])?["dueTime"] as? Bool == false)

        let time = "2026-11-13T18:30:00.000Z"
        let dated = #"{"source":"reminders","target":"\#(reminders)","title":"Call the bank","due":{"day":"2026-11-13","time":"\#(time)"}}"#
        let (created, _) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: dated)))
        #expect(created == 201)
        let due = try #require(store.tasks.first { $0.item.title == "Call the bank" }?.item.due)
        #expect(due.day == CalendarDay(year: 2026, month: 11, day: 13))
        #expect(due.time == (try Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(time)))

        let dayOnly = #"{"source":"jira","target":"\#(jira)","title":"Renew the cert","due":{"day":"2026-11-20","time":"\#(time)"}}"#
        let (createdJira, _) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: dayOnly)))
        #expect(createdJira == 201)
        let jiraDue = try #require(store.tasks.first { $0.item.title == "Renew the cert" }?.item.due)
        #expect(jiraDue == Due(day: CalendarDay(year: 2026, month: 11, day: 20)))

        let garbled = #"{"source":"jira","target":"\#(jira)","title":"Fix it","due":{"day":"soon"}}"#
        let (refused, _) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: garbled)))
        #expect(refused == 400)
    }

    @Test @MainActor func refusesAnEmptyTitleAndStrangers() async throws {
        let inbox = TaskInbox(store: TaskStore(connectors: SampleData.connectors(), persistence: nil), port: Self.port)
        let empty = #"{"source":"jira","target":"x","title":"  "}"#
        let (status, _) = await inbox.respond(to: try Self.request(Self.tinycast("POST", "/v1/tasks", body: empty)))
        #expect(status == 400)
        let stranger = try Self.request(Self.raw(["POST /v1/tasks HTTP/1.1", "Host: 127.0.0.1:\(Self.port)"]))
        let (forbidden, _) = await inbox.respond(to: stranger)
        #expect(forbidden == 403)
    }
}
