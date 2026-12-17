import Foundation

/// One Server-Sent Event: its `event:` name and its `data:`, lines joined by "\n".
public struct ServerSentEvent: Equatable, Sendable {
    public let event: String
    public let data: String
    public let id: String?

    public init(event: String, data: String, id: String? = nil) {
        self.event = event
        self.data = data
        self.id = id
    }
}

/// Reads `text/event-stream` line by line (the WHATWG rules): `event:`, `data:` (several are
/// joined), `id:`, a comment line `:` ignored, an empty line dispatches. Pure.
public struct ServerSentEventParser: Sendable {
    private var event = ""
    private var data: [String] = []
    private var id: String?

    public init() {}

    /// Feeds one line; answers the event it completes, if any.
    public mutating func feed(_ line: String) -> ServerSentEvent? {
        if line.isEmpty {
            defer { event = ""; data = []; id = nil }
            guard !data.isEmpty else { return nil }
            return ServerSentEvent(event: event.isEmpty ? "message" : event, data: data.joined(separator: "\n"), id: id)
        }
        if line.hasPrefix(":") { return nil }
        let field: Substring, value: Substring
        if let colon = line.firstIndex(of: ":") {
            field = line[..<colon]
            var rest = line[line.index(after: colon)...]
            if rest.first == " " { rest = rest.dropFirst() }
            value = rest
        } else {
            field = Substring(line)
            value = ""
        }
        switch field {
        case "event": event = String(value)
        case "data": data.append(String(value))
        case "id": id = String(value)
        default: break
        }
        return nil
    }
}
