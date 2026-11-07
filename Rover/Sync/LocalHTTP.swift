import Foundation

/// The little HTTP that Rover's local endpoint speaks: one request per
/// connection, a JSON body, a JSON answer. Kept free of networking so the
/// parsing and the checks on who's asking can be tested on their own.
nonisolated enum LocalHTTP {
    /// The port Rover listens on, on this Mac only. The Tinycast extension uses the same number.
    static let defaultPort: UInt16 = 51735
    /// The header every caller must send. A web page can't add it without the browser asking
    /// first, and Rover never says yes, so a site you visit can't create tasks through Rover.
    static let clientHeader = "x-rover-client"
    static let maxRequestBytes = 64 * 1024

    struct Request: Equatable, Sendable {
        var method: String
        var path: String
        /// Header names are lowercased.
        var headers: [String: String]
        var body: Data
    }

    enum Parse: Equatable, Sendable {
        case incomplete
        case invalid
        case request(Request)
    }

    static func parse(_ data: Data) -> Parse {
        guard data.count <= maxRequestBytes else { return .invalid }
        guard let end = data.firstRange(of: Data("\r\n\r\n".utf8)) else { return .incomplete }
        guard let head = String(data: data[..<end.lowerBound], encoding: .utf8) else { return .invalid }
        var lines = head.components(separatedBy: "\r\n")
        let start = lines.removeFirst().split(separator: " ")
        guard start.count == 3, start[2].hasPrefix("HTTP/1.") else { return .invalid }
        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { return .invalid }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = headers["content-length"].flatMap(Int.init) ?? 0
        guard length >= 0 else { return .invalid }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }
        return .request(Request(method: String(start[0]), path: String(start[1]), headers: headers,
                                body: Data(body.prefix(length))))
    }

    /// Only Tinycast on this Mac: the client header, no browser `Origin`, and a `Host` naming this
    /// Mac (so a website that points its own name at 127.0.0.1 is turned away too).
    static func isAllowed(_ request: Request, port: UInt16) -> Bool {
        guard request.headers[clientHeader]?.isEmpty == false, request.headers["origin"] == nil,
              let host = request.headers["host"]?.lowercased() else { return false }
        return ["127.0.0.1:\(port)", "localhost:\(port)"].contains(host)
    }

    static func response(status: Int, json: Any) -> Data {
        let body = (try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys])) ?? Data("{}".utf8)
        let reason = switch status {
        case 200: "OK"
        case 201: "Created"
        case 400: "Bad Request"
        case 403: "Forbidden"
        case 404: "Not Found"
        case 422: "Unprocessable Content"
        case 503: "Service Unavailable"
        default: "Error"
        }
        let head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: application/json\r\n"
            + "Content-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        return Data(head.utf8) + body
    }
}
