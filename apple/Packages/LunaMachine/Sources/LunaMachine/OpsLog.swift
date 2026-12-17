import Foundation

/// One message of a run's live log.
public enum RunLogEvent: Equatable, Sendable {
    case line(RunLogLine)
    /// The run ended: nothing more comes.
    case end
    case ping
    case other

    public static func read(_ event: ServerSentEvent, decoder: JSONDecoder = JSONDecoder()) -> RunLogEvent {
        switch event.event {
        case "line": (try? decoder.decode(RunLogLine.self, from: Data(event.data.utf8))).map(RunLogEvent.line) ?? .other
        case "end": .end
        case "ping": .ping
        default: .other
        }
    }
}

extension RunLogLine {
    /// As it can be drawn: no terminal sequence, no control character. The redaction is the machine's.
    public var drawn: String {
        OpsText.block(text.replacing(/\u{1B}\[[0-9;?]*[ -\/]*[@-~]/, with: "").replacing(/\u{1B}\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\)/, with: ""))
            .replacingOccurrences(of: "\n", with: " ")
    }
}

/// A log's lines as they come, each once and in its place; past `cap` the oldest leave.
public struct RunLogBuffer: Equatable, Sendable {
    public private(set) var lines: [RunLogLine] = []
    /// How many left.
    public private(set) var dropped = 0
    public let cap: Int

    public init(cap: Int = 20_000) { self.cap = cap }

    /// Where the stream goes on from.
    public var last: Int? { lines.last?.n }
    public var text: String { lines.map(\.drawn).joined(separator: "\n") }

    public mutating func add(_ new: [RunLogLine]) {
        for line in new where line.n > (last ?? 0) { lines.append(line) }
        guard lines.count > cap else { return }
        dropped += lines.count - cap
        lines.removeFirst(lines.count - cap)
    }

    /// The lines that hold it, by their number.
    public func matches(_ query: String) -> [Int] {
        let needle = query.trimmingCharacters(in: .whitespaces)
        return needle.isEmpty ? [] : lines.filter { $0.drawn.localizedCaseInsensitiveContains(needle) }.map(\.n)
    }

    /// The match after or before one, round the ends.
    public static func step(_ matches: [Int], from n: Int?, by: Int) -> Int? {
        guard !matches.isEmpty else { return nil }
        guard let n, let at = matches.firstIndex(of: n) else {
            return by > 0 ? matches.first { $0 > (n ?? 0) } ?? matches[0] : matches.last { $0 < (n ?? .max) } ?? matches[matches.count - 1]
        }
        return matches[(at + by + matches.count) % matches.count]
    }
}

extension MachineClient {
    public func runLog(task: String, run: String, from: Int? = nil, limit: Int? = nil) async throws -> RunLogPage {
        var query: [String: String] = [:]
        if let from { query["from"] = String(from) }
        if let limit { query["limit"] = String(limit) }
        return try await send("GET", OpsPaths.log(task: task, run: run), query: query)
    }

    /// A run's log as it is written, after line `after`, until it ends or the task is cancelled.
    public func runLogStream(task: String, run: String, after: Int?) async throws -> AsyncThrowingStream<RunLogEvent, Error> {
        let events = try await serverEvents(OpsPaths.logStream(task: task, run: run), headers: after.map { ["Last-Event-ID": String($0)] } ?? [:])
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await event in events { continuation.yield(RunLogEvent.read(event)) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// A ticket's runs, newest last, as `GET /tasks/{id}` lists them.
    public func taskRuns(_ id: String) async throws -> (title: String, runs: [TaskRun]) {
        struct Answer: Decodable {
            struct Titled: Decodable { let title: String }
            let task: Titled
            let stageRuns: Lossy<TaskRun>?
        }
        let answer: Answer = try await send("GET", TicketPaths.ticket(id))
        return (OpsText.line(answer.task.title), answer.stageRuns?.elements ?? [])
    }
}

/// A stage's run of a ticket.
public struct TaskRun: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let stage: String
    public let status: String?
    public let engine: String?
    public let startedAt: String?
    public let endedAt: String?
    enum CodingKeys: String, CodingKey { case id, stage, status, engine, startedAt, endedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(WireID.self, forKey: .id).text
        stage = OpsText.line(c.lenient(.stage) ?? "", max: 60)
        status = c.lenient(String.self, .status).map { OpsText.line($0, max: 40) }
        engine = c.lenient(String.self, .engine).map { OpsText.line($0, max: 60) }
        startedAt = c.lenient(.startedAt)
        endedAt = c.lenient(.endedAt)
    }
    public var isRunning: Bool { endedAt == nil }
    public var label: String { OpsText.words(stage) + (engine.map { " · \($0)" } ?? "") }
}
