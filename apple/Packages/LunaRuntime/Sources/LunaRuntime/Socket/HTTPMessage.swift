import Foundation

// MARK: - HTTPRequest
// Just enough HTTP/1.1 for the `luna` Claude Code mod, which reaches
// `luna.sock` through `$.http.fetch(url, { socketPath })`. One request per
// connection: every response says `Connection: close` and the socket is shut.

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    public var path: String
    /// Lower-cased names.
    public var headers: [String: String]
    public var body: Data

    public init(method: String, path: String, headers: [String: String], body: Data) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
    }

    public enum ParseResult: Equatable, Sendable {
        /// More bytes are needed: the blank line or part of the body is missing.
        case incomplete
        case invalid
        case complete(HTTPRequest)
    }

    private static let headerEnd = Data("\r\n\r\n".utf8)

    /// Parses what has been read so far.
    public static func parse(_ data: Data) -> ParseResult {
        guard let end = data.range(of: headerEnd) else { return .incomplete }
        let head = String(decoding: data[data.startIndex..<end.lowerBound], as: UTF8.self)
        var lines = head.components(separatedBy: "\r\n")
        let requestLine = lines.removeFirst().split(separator: " ")
        guard requestLine.count == 3, requestLine[2].hasPrefix("HTTP/") else { return .invalid }

        var headers: [String: String] = [:]
        for line in lines {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }

        guard let length = Int(headers["content-length"] ?? "0"), length >= 0 else { return .invalid }
        let body = data[end.upperBound...]
        guard body.count >= length else { return .incomplete }

        return .complete(HTTPRequest(method: String(requestLine[0]),
                                     path: String(requestLine[1]),
                                     headers: headers,
                                     body: Data(body.prefix(length))))
    }

    /// A complete response with a JSON body.
    public static func response(status: Int, body: String) -> Data {
        let reason = [200: "OK", 400: "Bad Request", 404: "Not Found"][status] ?? "Error"
        let bytes = Data(body.utf8)
        let head = "HTTP/1.1 \(status) \(reason)\r\n"
            + "Content-Type: application/json\r\n"
            + "Content-Length: \(bytes.count)\r\n"
            + "Connection: close\r\n\r\n"
        return Data(head.utf8) + bytes
    }
}
