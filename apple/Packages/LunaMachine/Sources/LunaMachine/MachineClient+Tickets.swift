import Foundation

// Tickets: the ticket, its plan fields, moves, comments, subtasks, batch, sessions, budgets (contract:
// "The ticket", "Idempotency and client ids", "Sessions", "Budgets"). Paths and wire types; the calls
// are the tickets domain's to add here.

extension MachineClient {
    public enum TicketPaths {
        public static let all = MachinePath("tasks")
        public static let batch = MachinePath("tasks", "batch")
        public static func ticket(_ id: String) -> MachinePath { MachinePath("tasks", id) }
        public static func planFields(_ id: String) -> MachinePath { ticket(id).appending("plan-fields") }
        public static func move(_ id: String) -> MachinePath { ticket(id).appending("move") }
        public static func decision(_ id: String) -> MachinePath { ticket(id).appending("decision") }
        public static func start(_ id: String) -> MachinePath { ticket(id).appending("start") }
        public static func holdGate(_ id: String) -> MachinePath { ticket(id).appending("gate", "hold") }
        public static func session(_ id: String) -> MachinePath { ticket(id).appending("session") }
        public static func suggestion(_ id: String, _ verb: String) -> MachinePath { ticket(id).appending("suggestion", verb) }
        public static func handoff(_ id: String) -> MachinePath { ticket(id).appending("handoff") }
        public static func comments(_ id: String) -> MachinePath { ticket(id).appending("comments") }
        public static func comment(_ id: String, _ comment: String) -> MachinePath { ticket(id).appending("comments", comment) }
        public static func subtasks(_ id: String) -> MachinePath { ticket(id).appending("subtasks") }
        public static func subtask(_ id: String, _ subtask: String) -> MachinePath { ticket(id).appending("subtasks", subtask) }
        public static let budgets = MachinePath("budgets")
        public static func budget(_ scope: MachineBudget.Scope, _ id: String) -> MachinePath { MachinePath("budgets", scope.rawValue, id) }
        public static func raise(_ scope: MachineBudget.Scope, _ id: String) -> MachinePath { budget(scope, id).appending("raise") }
    }
}

/// The board's columns, in order (`COLUMNS`).
public enum MachineColumn: String, LenientEnum, CaseIterable {
    case intake = "Intake", triage = "Triage", plan = "Plan", build = "Build", verify = "Verify", evidence = "Evidence", ship = "Ship", done = "Done", unknown
}

/// Something that can be done now, or why not. `allowed` is so only with no reason against it.
public struct MachineAction: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let allowed: Bool
    public let reason: String?
    /// A sentence to show before it is done.
    public let confirm: String?
    /// Ask for a note first (a send-back's `reason`); only when allowed.
    public let needsReason: Bool

    enum CodingKeys: String, CodingKey { case id, allowed, reason, confirm, needsReason }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        reason = c.lenient(.reason)
        confirm = c.lenient(.confirm)
        needsReason = c.lenient(.needsReason) ?? false
        allowed = (c.lenient(.allowed) ?? false) && reason == nil
    }
}

/// A column the ticket may be moved to, or why not.
public struct MachineMove: Decodable, Equatable, Sendable {
    public let to: MachineColumn
    public let allowed: Bool
    public let reason: String?
    public let confirm: String?

    enum CodingKeys: String, CodingKey { case to, allowed, reason, confirm }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        to = try c.decode(MachineColumn.self, forKey: .to)
        reason = c.lenient(.reason)
        confirm = c.lenient(.confirm)
        allowed = (c.lenient(.allowed) ?? false) && reason == nil
    }
}

/// A ticket's `task_plan` fields, flat on the ticket; the only ones `PATCH …/plan-fields` takes.
public struct TicketPlan: Decodable, Equatable, Sendable {
    public enum Field: String, CaseIterable, Sendable {
        case projectId, labels, dueAt, manualPriority, estimateMinutes, day, dayOrder, startMinute, order, recurrenceId, eventRef, recipeId
    }
    public enum Priority: String, LenientEnum, CaseIterable { case none, low, medium, high, urgent, unknown }

    public internal(set) var projectId: String?
    public internal(set) var labels: [String]
    public internal(set) var dueAt: String?
    public internal(set) var manualPriority: Priority?
    public internal(set) var estimateMinutes: Int?
    /// "yyyy-MM-dd".
    public internal(set) var day: String?
    public internal(set) var dayOrder: Double?
    public internal(set) var startMinute: Int?
    public internal(set) var order: Double?
    public internal(set) var recurrenceId: String?
    public internal(set) var eventRef: WireValue?
    public internal(set) var recipeId: String?

    enum CodingKeys: String, CodingKey {
        case projectId, labels, dueAt, manualPriority, estimateMinutes, day, dayOrder, startMinute, order, recurrenceId, eventRef, recipeId
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        projectId = c.lenient(.projectId)
        labels = c.list(.labels)
        dueAt = c.lenient(.dueAt)
        manualPriority = c.lenient(.manualPriority)
        estimateMinutes = c.lenient(.estimateMinutes)
        day = c.lenient(.day)
        dayOrder = c.lenient(.dayOrder)
        startMinute = c.lenient(.startMinute)
        order = c.lenient(.order)
        recurrenceId = c.lenient(.recurrenceId)
        eventRef = c.lenient(.eventRef)
        recipeId = c.lenient(.recipeId)
    }
}

/// What holds a ticket back: a budget's limit.
public struct TicketHold: Decodable, Equatable, Sendable {
    public let kind: String
    public let scope: MachineBudget.Scope
    public let spentUsd: Double?
    public let limitUsd: Double?

    enum CodingKeys: String, CodingKey { case kind, scope, spentUsd, limitUsd }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = try c.decode(String.self, forKey: .kind)
        scope = c.lenient(.scope) ?? .unknown
        spentUsd = c.lenient(.spentUsd)
        limitUsd = c.lenient(.limitUsd)
    }
}

/// The session that holds a ticket.
public struct TicketSession: Decodable, Equatable, Sendable {
    public enum Agent: String, LenientEnum, CaseIterable { case claudeCode = "claude-code", codex, apple, unknown }
    public enum Stage: String, LenientEnum, CaseIterable { case plan = "Plan", build = "Build", verify = "Verify", evidence = "Evidence", ship = "Ship", unknown }
    public enum Status: String, LenientEnum, CaseIterable { case working, waiting, done, failed, unknown }
    public struct PR: Codable, Equatable, Sendable {
        /// "github.com/acme/app".
        public let repo: String
        public let number: Int
        public let state: String?
        public init(repo: String, number: Int, state: String? = nil) { (self.repo, self.number, self.state) = (repo, number, state) }
    }
    public struct Checks: Codable, Equatable, Sendable {
        public let state: String
        public let passed: Int?
        public let total: Int?
        public init(state: String, passed: Int? = nil, total: Int? = nil) { (self.state, self.passed, self.total) = (state, passed, total) }
    }

    public let sessionId: String
    public let agent: Agent
    public let client: String?
    public let stage: Stage?
    public let status: Status?
    public let summary: String?
    /// The branch it works on, as it said.
    public let branch: String?
    public let pr: PR?
    public let checks: Checks?
    /// The total so far.
    public let costUsd: Double?
    public let takenAt: String?
    public let reportedAt: String?

    enum CodingKeys: String, CodingKey { case sessionId, agent, client, stage, status, summary, branch, pr, checks, costUsd, takenAt, reportedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        sessionId = try c.decode(String.self, forKey: .sessionId)
        agent = c.lenient(.agent) ?? .unknown
        client = c.lenient(.client)
        stage = c.lenient(.stage)
        status = c.lenient(.status)
        summary = c.lenient(.summary)
        branch = c.lenient(.branch)
        pr = c.lenient(.pr)
        checks = c.lenient(.checks)
        costUsd = c.lenient(.costUsd)
        takenAt = c.lenient(.takenAt)
        reportedAt = c.lenient(.reportedAt)
    }
}

/// A ticket: a row of `tasks` with what the contract adds to it. What a PR task's gate would post stays
/// `MachineTask`'s.
public struct MachineTicket: Decodable, Equatable, Sendable, Identifiable {
    public enum Execution: String, LenientEnum { case pipeline, session, unknown }
    public struct Source: Decodable, Equatable, Sendable {
        public let kind: String
        /// `luna`: "person" or "session".
        public let by: String?
        /// `notch`: what the ticket stands for, "teams:<id>"; the same ticket on every Mac.
        public let ref: String?
    }

    public let id: String
    public internal(set) var title: String
    public let state: String
    public let column: MachineColumn
    /// "LUNA-14": the project's prefix and the number; nil without either.
    public let identifier: String?
    public let projectRef: TaskProjectRef?
    public let labelRefs: [TaskLabelRef]
    public let commentCount: Int
    public let subtaskCount: Int
    public let subtasksDone: Int
    /// The criteria whose verdict is `pass`, of all of them.
    public let criteriaDone: Int
    public let criteriaTotal: Int
    public let buildPhase: BuildPhase?
    public let evidenceSummary: EvidenceSummary?
    /// What a running stage does now; nil when nothing runs, and from a machine that doesn't say.
    public let activity: TaskActivity?
    /// What a Ship watch waits for; nil outside Ship, and from a machine that doesn't say.
    public let shipWait: ShipWait?
    /// When the running stage started (ISO); nil when nothing runs, and from a machine that doesn't say.
    public let runningSince: String?
    /// What the ticket may spend, as the machine settled it; nil with no ceiling.
    public let ceilingUsd: Double?
    /// The pack's first thumbnails (at most two), and the first failing check by name.
    public let evidenceThumbs: [EvidenceThumb]
    public let failedCheck: String?
    /// Per project; nil with none. The name is `<prefix>-<number>`.
    public let number: Int?
    public internal(set) var description: String?
    public internal(set) var criteria: [String]
    /// "github.com/acme/app".
    public internal(set) var repo: String?
    public let route: String?
    public let source: Source?
    public internal(set) var plan: TicketPlan
    public let dependsOn: [String]
    public let hold: TicketHold?
    public let execution: Execution
    public let session: TicketSession?
    /// The fields a session wrote that no person has edited or approved since.
    public let editedBySession: [String]
    public let actions: [MachineAction]
    public let moves: [MachineMove]
    public let gate: MachineTask.Gate?
    public let waitingOnYou: Bool
    public let running: Bool
    public let queued: Bool
    public let spentUsd: Double?
    public let reason: String?
    public let createdAt: String?
    public let updatedAt: String?
    public internal(set) var seq: Int?
    /// The rest of the card: its record, its evidence, what its gate asks.
    public let card: TicketCard

    enum CodingKeys: String, CodingKey {
        case id, title, state, column, number, description, criteria, repo, route, source, dependsOn, hold, execution, session, editedBySession, actions, moves, gate
        case waitingOnYou, running, queued, spentUsd, reason, createdAt, updatedAt, seq
        case evidenceThumbs, failedCheck, budget, identifier, projectRef, labelRefs, commentCount, subtaskCount, subtasksDone, criteriaDone, criteriaTotal, buildPhase, evidenceSummary, activity, shipWait, runningSince
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = try c.decode(String.self, forKey: .title)
        state = try c.decode(String.self, forKey: .state)
        column = c.lenient(.column) ?? .unknown
        identifier = c.lenient(.identifier)
        projectRef = c.lenient(.projectRef)
        labelRefs = c.list(.labelRefs)
        commentCount = c.lenient(.commentCount) ?? 0
        subtaskCount = c.lenient(.subtaskCount) ?? 0
        subtasksDone = c.lenient(.subtasksDone) ?? 0
        criteriaDone = c.lenient(.criteriaDone) ?? 0
        criteriaTotal = c.lenient(.criteriaTotal) ?? 0
        buildPhase = c.lenient(.buildPhase)
        evidenceSummary = c.lenient(.evidenceSummary)
        activity = c.lenient(.activity)
        shipWait = c.lenient(.shipWait)
        runningSince = c.lenient(.runningSince)
        ceilingUsd = c.lenient(Budget.self, .budget)?.ceilingUsd
        evidenceThumbs = c.list(.evidenceThumbs)
        failedCheck = c.lenient(.failedCheck)
        number = c.lenient(.number)
        description = c.lenient(.description)
        criteria = c.list(.criteria)
        repo = c.lenient(.repo)
        route = c.lenient(.route)
        source = c.lenient(.source)
        plan = try TicketPlan(from: decoder)
        dependsOn = c.list(.dependsOn)
        hold = c.lenient(.hold)
        execution = c.lenient(.execution) ?? .pipeline
        session = c.lenient(.session)
        editedBySession = c.list(.editedBySession)
        actions = c.list(.actions)
        moves = c.list(.moves)
        // A gate that can't be read is said, never taken for none.
        do { gate = try c.decodeIfPresent(MachineTask.Gate.self, forKey: .gate) } catch { gate = MachineTask.Gate(state: state, review: .unread) }
        waitingOnYou = c.lenient(.waitingOnYou) ?? false
        running = c.lenient(.running) ?? false
        queued = c.lenient(.queued) ?? false
        spentUsd = c.lenient(.spentUsd)
        reason = c.lenient(.reason)
        createdAt = c.lenient(.createdAt)
        updatedAt = c.lenient(.updatedAt)
        seq = c.lenient(.seq)
        card = try TicketCard(from: decoder)
    }

    /// The same ticket with its message's seq, when it names one.
    func numbered(_ seq: Int?) -> MachineTicket {
        var ticket = self
        ticket.seq = seq ?? self.seq
        return ticket
    }

    private struct Budget: Decodable { let ceilingUsd: Double? }

    public func action(_ id: String) -> MachineAction? { actions.first { $0.id == id } }
    public func move(to column: MachineColumn) -> MachineMove? { moves.first { $0.to == column } }
}

public struct TicketComment: Decodable, Equatable, Sendable, Identifiable {
    public enum Author: String, LenientEnum { case person, session, machine, unknown }
    public enum Kind: String, LenientEnum { case note, summary, question, answer, status, unknown }
    public let id: String
    public let taskId: String
    public let author: Author
    public let name: String?
    public let body: String
    public let kind: Kind
    public let at: String?
    public let seq: Int?

    enum CodingKeys: String, CodingKey { case id, taskId, author, name, body, kind, at, seq }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        taskId = try c.decode(String.self, forKey: .taskId)
        body = try c.decode(String.self, forKey: .body)
        author = c.lenient(.author) ?? .unknown
        name = c.lenient(.name)
        kind = c.lenient(.kind) ?? .unknown
        at = c.lenient(.at)
        seq = c.lenient(.seq)
    }
}

public struct TicketSubtask: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let taskId: String
    public let text: String
    public let done: Bool
    public let order: Double?
    public let seq: Int?

    enum CodingKeys: String, CodingKey { case id, taskId, text, done, order, seq }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        taskId = try c.decode(String.self, forKey: .taskId)
        text = try c.decode(String.self, forKey: .text)
        done = c.lenient(.done) ?? false
        order = c.lenient(.order)
        seq = c.lenient(.seq)
    }
}

/// A list under a name ("comments", "subtasks", "items"), less what can't be read.
public struct MachineList<Item: Decodable & Sendable>: Decodable, Sendable {
    public let items: [Item]
    public let unreadable: Int
    /// The last seq in the snapshot the list was read in, when it says it.
    public let seq: Int?

    private struct Key: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    /// The one list among the answer's fields, whatever its name.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        guard let list = c.allKeys.lazy.compactMap({ try? c.decode(Lossy<Item>.self, forKey: $0) }).first else {
            throw DecodingError.dataCorrupted(.init(codingPath: c.codingPath, debugDescription: "no list"))
        }
        items = list.elements
        unreadable = list.unreadable
        seq = c.lenient(Key(stringValue: "seq"))
    }
}

// MARK: Requests

/// A new ticket (`POST /tasks`, a row of a batch). What is nil isn't sent.
public struct TicketDraft: Encodable, Equatable, Sendable {
    public enum Source: Encodable, Equatable, Sendable {
        public enum By: String, Encodable, Sendable { case person, session }
        /// Made by a person or a session of Luna's.
        case luna(By)
        /// Made from a chat message (`standsFor`: "teams:<id>"), so the same message is found from any Mac; `id` is the ticket's.
        case notch(ref: String, id: String)

        private enum CodingKeys: String, CodingKey { case kind, by, ref, id }
        public func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            switch self {
            case .luna(let by):
                try c.encode("luna", forKey: .kind)
                try c.encode(by, forKey: .by)
            case .notch(let ref, let id):
                try c.encode("notch", forKey: .kind)
                try c.encode(ref, forKey: .ref)
                try c.encode(id, forKey: .id)
            }
        }
    }

    /// From the client, so a retry names the same ticket.
    public var id: String
    public var title: String
    public var description: String?
    public var criteria: [String]?
    public var repo: String?
    public var source: Source
    public var projectId: String?
    public var labels: [String]?
    public var dueAt: String?
    public var manualPriority: String?
    public var estimateMinutes: Int?
    public var day: String?
    public var dayOrder: Double?
    public var startMinute: Int?
    public var order: Double?
    public var recurrenceId: String?
    public var eventRef: String?
    public var recipeId: String?
    public var start: Bool?

    public init(id: String = UUID().uuidString.lowercased(), title: String, description: String? = nil, criteria: [String]? = nil, repo: String? = nil,
                by: Source.By = .person, standsFor: String? = nil, projectId: String? = nil, start: Bool? = nil) {
        self.id = id
        self.title = title
        self.description = description
        self.criteria = criteria
        self.repo = repo
        source = standsFor.map { .notch(ref: $0, id: id) } ?? .luna(by)
        self.projectId = projectId
        self.start = start
    }
}

/// `POST /tasks/batch`: 50 rows at most, all made or none; each row's key is in its own scope.
public struct TicketBatch: Encodable, Equatable, Sendable {
    public struct Row: Encodable, Equatable, Sendable {
        public let ref: String
        public let idempotencyKey: String
        public let draft: TicketDraft
        public let dependsOnRefs: [String]?

        /// The key is the row's `ref` too, so a row already made can be dropped from a retry.
        public init(key: String, draft: TicketDraft, dependsOn: [String] = []) {
            ref = key
            idempotencyKey = key
            self.draft = draft
            dependsOnRefs = dependsOn.isEmpty ? nil : dependsOn
        }

        private enum CodingKeys: String, CodingKey { case ref, idempotencyKey, dependsOnRefs }
        public func encode(to encoder: Encoder) throws {
            try draft.encode(to: encoder)
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ref, forKey: .ref)
            try c.encode(idempotencyKey, forKey: .idempotencyKey)
            try c.encodeIfPresent(dependsOnRefs, forKey: .dependsOnRefs)
        }
    }

    public static let limit = 50
    public let tickets: [Row]
    public init(_ tickets: [Row]) { self.tickets = tickets }
}

/// What each row of a batch came to.
public struct TicketBatchAnswer: Decodable, Equatable, Sendable {
    public struct Start: Decodable, Equatable, Sendable {
        public let ok: Bool
        public let state: String?
        public let error: String?
        public let message: String?
    }
    public struct Row: Decodable, Equatable, Sendable {
        public let ref: String
        public let id: String
        public let number: Int?
        /// False: an earlier request with this key made it.
        public let created: Bool
        /// Nil for a row that didn't ask to start.
        public let start: Start?
    }
    public let tickets: [Row]
}

/// `POST /tasks/{id}/move`, with `If-Match`. To a column, never a state.
public struct TicketMoveRequest: Encodable, Equatable, Sendable {
    public var to: MachineColumn
    public var confirm: Bool?
    public init(to: MachineColumn, confirm: Bool? = nil) { (self.to, self.confirm) = (to, confirm) }
}

/// `POST /tasks/{id}/session`: the local session's own UUID.
public struct TicketTake: Encodable, Equatable, Sendable {
    public let sessionId: String
    public let agent: TicketSession.Agent
    public let client: String
    public init(sessionId: String, agent: TicketSession.Agent, client: String = "luna-notch") { (self.sessionId, self.agent, self.client) = (sessionId, agent, client) }
}

/// `PATCH /tasks/{id}/session`. Its key is in the body; the outbox's `sessionReport` entries are these.
public struct TicketReport: Encodable, Equatable, Sendable {
    public let sessionId: String
    public let reportKey: String
    public var stage: TicketSession.Stage?
    public var status: TicketSession.Status?
    public var summary: String?
    /// The branch it works on; the machine takes a pull request only with it.
    public var branch: String?
    public var pr: TicketSession.PR?
    public var checks: TicketSession.Checks?
    public var costUsd: Double?
    public init(sessionId: String, reportKey: String) { (self.sessionId, self.reportKey) = (sessionId, reportKey) }
}

/// Who ends a session, or hands its ticket over: the session itself, or a person's click.
public enum TicketHolder: Encodable, Equatable, Sendable {
    case session(String)
    /// Only from a click.
    case force

    private enum CodingKeys: String, CodingKey { case sessionId, force }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .session(let id): try c.encode(id, forKey: .sessionId)
        case .force: try c.encode(true, forKey: .force)
        }
    }
}

/// `POST /tasks/{id}/handoff`.
public struct TicketHandoff: Encodable, Equatable, Sendable {
    public let by: TicketHolder
    public let branch: String?
    public let note: String?
    public init(by: TicketHolder, branch: String? = nil, note: String? = nil) { (self.by, self.branch, self.note) = (by, branch, note) }

    private enum CodingKeys: String, CodingKey { case branch, note }
    public func encode(to encoder: Encoder) throws {
        try by.encode(to: encoder)
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(branch, forKey: .branch)
        try c.encodeIfPresent(note, forKey: .note)
    }
}

// MARK: Budgets

public struct MachineBudget: Decodable, Equatable, Sendable {
    public enum Scope: String, LenientEnum, CaseIterable { case ticket, project, day, repo, unknown }
    public let scope: Scope
    public let id: String
    public let limitUsd: Double?
    public let spentUsd: Double
    public let window: String?
    public let rev: Int?

    /// A project with no row yet: nothing set, nothing spent, never written (rev 0).
    public static func none(project id: String) -> MachineBudget { MachineBudget(scope: .project, id: id, limitUsd: nil, spentUsd: 0, window: "month", rev: 0) }
    init(scope: Scope, id: String, limitUsd: Double?, spentUsd: Double, window: String?, rev: Int?) {
        (self.scope, self.id, self.limitUsd, self.spentUsd, self.window, self.rev) = (scope, id, limitUsd, spentUsd, window, rev)
    }

    enum CodingKeys: String, CodingKey { case scope, id, limitUsd, spentUsd, window, rev }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scope = c.lenient(.scope) ?? .unknown
        id = try c.decode(String.self, forKey: .id)
        limitUsd = c.lenient(.limitUsd)
        spentUsd = c.lenient(.spentUsd) ?? 0
        window = c.lenient(.window)
        rev = c.lenient(.rev)
    }
}

/// `PUT /budgets/{scope}/{id}`, with `If-Match: <rev>`; nil lifts the limit, so it is sent as null.
public struct MachineBudgetLimit: Encodable, Equatable, Sendable {
    public let limitUsd: Double?
    public init(limitUsd: Double?) { self.limitUsd = limitUsd }
    private enum CodingKeys: String, CodingKey { case limitUsd }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(limitUsd, forKey: .limitUsd)
    }
}

/// `POST /budgets/{scope}/{id}/raise`; a ticket's names its gate.
public struct MachineBudgetRaise: Encodable, Equatable, Sendable {
    public let limitUsd: Double
    public let gate: String?
    public init(limitUsd: Double, gate: String? = nil) { (self.limitUsd, self.gate) = (limitUsd, gate) }
}

public struct MachineBudgetRaised: Decodable, Equatable, Sendable {
    public let budget: MachineBudget
    public let task: MachineTicket?
    enum CodingKeys: String, CodingKey { case budget, task }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        budget = try c.decode(MachineBudget.self, forKey: .budget)
        task = c.lenient(.task)
    }
}
