import Foundation

/// Thin URLSession wrapper shared by the Jira and Slack clients. Requests and
/// responses are never logged, since they carry tokens and task contents.
nonisolated struct HTTP: Sendable {
    var session: URLSession = .shared

    struct Response: Sendable {
        var status: Int
        var data: Data
        var headers: [String: String]

        var retryAfter: TimeInterval? { headers["retry-after"].flatMap(TimeInterval.init) }

        func json() throws -> [String: Any] {
            guard !data.isEmpty else { return [:] }
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw SourceError.server("The server sent a response Rover didn't understand.")
            }
            return object
        }
    }

    func send(_ request: URLRequest) async throws -> Response {
        var request = request
        request.timeoutInterval = 30
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SourceError.server("The server sent a response Rover didn't understand.")
        }
        var headers: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            if let key = key as? String, let value = value as? String { headers[key.lowercased()] = value }
        }
        return Response(status: http.statusCode, data: data, headers: headers)
    }
}

extension URLRequest {
    nonisolated init(url: URL, method: String, json: Any? = nil) throws {
        self.init(url: url)
        httpMethod = method
        setValue("application/json", forHTTPHeaderField: "Accept")
        if let json {
            httpBody = try JSONSerialization.data(withJSONObject: json)
            setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }
    }
}

/// Loose readers for `[String: Any]` JSON.
nonisolated extension Dictionary where Key == String, Value == Any {
    func string(_ key: String) -> String? { self[key] as? String }
    func dict(_ key: String) -> [String: Any]? { self[key] as? [String: Any] }
    func array(_ key: String) -> [[String: Any]] { self[key] as? [[String: Any]] ?? [] }
    func bool(_ key: String) -> Bool? { self[key] as? Bool }
}
