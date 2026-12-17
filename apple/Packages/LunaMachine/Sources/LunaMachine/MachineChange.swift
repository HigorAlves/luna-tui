import Foundation

/// One planner entity as the stream says it: which, its place in the one sequence of changes, and
/// its value as it came, for whoever draws that kind to read.
public struct StreamEntity: Equatable, Sendable {
    public enum Kind: String, LenientEnum, CaseIterable {
        case project, label, template, recurrence, view, day, focus, recipe, comment, subtask
        /// Luna's own, stored and streamed, read by nothing on the machine (projects contract, Addendum 1).
        case focusBlock = "focus_block"
        /// Luna's manual order of a board column's cards: stored and streamed, read by nothing on the machine.
        case boardOrder = "board_order"
        case unknown
    }

    public let kind: Kind
    public let id: String
    public let seq: Int
    public let value: WireValue

    public init(kind: Kind, id: String, seq: Int, value: WireValue) {
        self.kind = kind
        self.id = id
        self.seq = seq
        self.value = value
    }

    public func decoded<T: Decodable>(as type: T.Type = T.self) throws -> T { try value.decoded(as: type) }
}

/// A stage's run began (`run.started`).
public struct RunStarted: Equatable, Sendable {
    public let taskId: String
    public let runId: String
    public let stage: String?
    public let attempt: Int?
    public let engine: String?
    public let startedAt: String?

    public init(taskId: String, runId: String, stage: String? = nil, attempt: Int? = nil, engine: String? = nil, startedAt: String? = nil) {
        self.taskId = taskId
        self.runId = runId
        self.stage = stage
        self.attempt = attempt
        self.engine = engine
        self.startedAt = startedAt
    }
}

/// A stage's run is over (`run.ended`).
public struct RunEnded: Equatable, Sendable {
    public let taskId: String
    public let runId: String
    public let stage: String?
    public let status: String?
    public let outcome: String?
    public let endedAt: String?

    public init(taskId: String, runId: String, stage: String? = nil, status: String? = nil, outcome: String? = nil, endedAt: String? = nil) {
        self.taskId = taskId
        self.runId = runId
        self.stage = stage
        self.status = status
        self.outcome = outcome
        self.endedAt = endedAt
    }
}

/// A `*.changed` message: something in an area is another, so its list is read again. It is never
/// replayed, and it says no more than what it names.
public struct MachineChange: Equatable, Sendable {
    public enum Area: String, LenientEnum, CaseIterable {
        case inbox, notices, floor, jira, slack, backlog, tickets, compliance, economy, repos, settings, credentials, budgets, job, project, unknown
    }

    public let area: Area
    /// The area as the machine named it, one this build doesn't know included.
    public let name: String
    /// `jira`: whose site. `slack`: whose workspace.
    public var site: String?
    public var workspace: String?
    /// `settings`: which area, and its `rev`.
    public var settingsArea: String?
    public var rev: Int?
    /// `credentials`, `budgets`, `job`, `project`: which one; a budget's scope, a job's state.
    public var id: String?
    public var scope: String?
    public var state: String?

    public init(area: Area, name: String, site: String? = nil, workspace: String? = nil, settingsArea: String? = nil,
                rev: Int? = nil, id: String? = nil, scope: String? = nil, state: String? = nil) {
        self.area = area
        self.name = name
        self.site = site
        self.workspace = workspace
        self.settingsArea = settingsArea
        self.rev = rev
        self.id = id
        self.scope = scope
        self.state = state
    }

    /// The change an event's name says; nil when it isn't one. Its details are read as far as they can be.
    static func read(_ event: String, _ data: Data, decoder: JSONDecoder) -> MachineChange? {
        guard event.hasSuffix(".changed") else { return nil }
        let name = String(event.dropLast(".changed".count))
        var change = MachineChange(area: Area(rawValue: name) ?? .unknown, name: name)
        guard let details = try? decoder.decode(Details.self, from: data) else { return change }
        change.site = details.site
        change.workspace = details.workspace
        change.settingsArea = details.area
        change.rev = details.rev
        change.id = details.id
        change.scope = details.scope
        change.state = details.state
        return change
    }

    private struct Details: Decodable {
        let site, workspace, area, id, scope, state: String?
        let rev: Int?
        enum CodingKeys: String, CodingKey { case site, workspace, area, id, scope, state, rev }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            site = c.lenient(.site)
            workspace = c.lenient(.workspace)
            area = c.lenient(.area)
            id = c.lenient(.id)
            scope = c.lenient(.scope)
            state = c.lenient(.state)
            rev = c.lenient(.rev)
        }
    }
}

/// The wire shapes of the messages above that carry more than a name.
enum ChangeWire {
    struct Entity: Decodable {
        let entity: StreamEntity
        enum CodingKeys: String, CodingKey { case entity, id, seq, value }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            // A value there and null is a value; one that isn't there is a message cut short.
            guard c.contains(.value) else { throw DecodingError.keyNotFound(CodingKeys.value, .init(codingPath: c.codingPath, debugDescription: "no value")) }
            entity = StreamEntity(kind: try c.decode(StreamEntity.Kind.self, forKey: .entity), id: try c.decode(String.self, forKey: .id),
                                  seq: try c.decode(Int.self, forKey: .seq), value: try c.decode(WireValue.self, forKey: .value))
        }
    }

    struct Deleted: Decodable {
        let entity: StreamEntity.Kind
        let id: String
        let seq: Int
    }

    struct Reset: Decodable {
        let seq: Int
        let reason: StreamMessage.ResetReason
        enum CodingKeys: String, CodingKey { case seq, reason }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            seq = try c.decode(Int.self, forKey: .seq)
            reason = c.lenient(.reason) ?? .unknown
        }
    }

    struct Run: Decodable {
        let taskId, runId: String
        let stage, engine, startedAt, status, outcome, endedAt: String?
        let attempt: Int?
        enum CodingKeys: String, CodingKey { case taskId, runId, stage, engine, startedAt, status, outcome, endedAt, attempt }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            taskId = try c.decode(String.self, forKey: .taskId)
            runId = try c.decode(String.self, forKey: .runId)
            stage = c.lenient(.stage)
            engine = c.lenient(.engine)
            startedAt = c.lenient(.startedAt)
            status = c.lenient(.status)
            outcome = c.lenient(.outcome)
            endedAt = c.lenient(.endedAt)
            attempt = c.lenient(.attempt)
        }

        var started: RunStarted { RunStarted(taskId: taskId, runId: runId, stage: stage, attempt: attempt, engine: engine, startedAt: startedAt) }
        var ended: RunEnded { RunEnded(taskId: taskId, runId: runId, stage: stage, status: status, outcome: outcome, endedAt: endedAt) }
    }
}
