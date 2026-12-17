import Foundation

/// One server-sent event.
public struct SSEEvent: Sendable, Equatable {
    public var event: String?
    public var data: String
    public var id: String?
}

/// Lines in, events out (an empty line ends one). Lines starting with `:` are comments.
public struct SSEParser: Sendable {
    private var event: String?
    private var data: [String] = []
    private var id: String?

    public init() {}

    /// Feeds one line; returns an event when this line ended one.
    public mutating func feed(_ line: String) -> SSEEvent? {
        if line.isEmpty {
            defer { event = nil; data = []; id = nil }
            guard !data.isEmpty else { return nil }
            return SSEEvent(event: event, data: data.joined(separator: "\n"), id: id)
        }
        if line.hasPrefix(":") { return nil }
        let name: Substring, value: Substring
        if let colon = line.firstIndex(of: ":") {
            name = line[..<colon]
            var rest = line[line.index(after: colon)...]
            if rest.first == " " { rest = rest.dropFirst() }
            value = rest
        } else {
            name = line[...]
            value = ""
        }
        switch name {
        case "event": event = String(value)
        case "data": data.append(String(value))
        case "id": id = String(value)
        default: break
        }
        return nil
    }
}

public struct HTTPStatusError: Error, Equatable, Sendable { public var status: Int }

public enum ServerSentEvents {
    /// The events of a request's answer. A non-2xx status throws `HTTPStatusError`.
    public static func events(for endpoint: Endpoint, transport: any HTTPTransport = URLSessionTransport(),
                              log: HTTPLog = .silent) async throws -> AsyncThrowingStream<SSEEvent, Error> {
        var request = try endpoint.urlRequest()
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (response, lines) = try await transport.lines(for: request)
        log(request, status: response.statusCode)
        guard (200..<300).contains(response.statusCode) else { throw HTTPStatusError(status: response.statusCode) }
        return AsyncThrowingStream { continuation in
            let task = Task {
                var parser = SSEParser()
                do {
                    for try await line in lines { if let event = parser.feed(line) { continuation.yield(event) } }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
