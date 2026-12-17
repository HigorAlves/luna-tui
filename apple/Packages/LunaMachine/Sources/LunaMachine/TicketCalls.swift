import Foundation

// The tickets' calls. Each answers the ticket as it is after it, so a screen keeps it at once; none is
// sent again by itself.

extension MachineClient {
    // MARK: Made and edited

    /// Makes a ticket. The same key and draft again answers the one already made.
    public func create(_ draft: TicketDraft, key: String) async throws -> MachineTicket {
        try await send("POST", TicketPaths.all, body: draft, .key(key), accept: [200, 201], wait: Self.writeTimeout)
    }

    /// 50 rows at most, all made or none.
    public func create(_ batch: TicketBatch) async throws -> TicketBatchAnswer {
        try await send("POST", TicketPaths.batch, body: batch, accept: [201], wait: Self.writeTimeout)
    }

    /// An edit's fields of one route, on the `seq` it was made on.
    /// `session`: a session's tool makes it, so the machine marks the fields as that session's.
    public func edit(_ id: String, _ changes: TicketEdit.Changes, of route: TicketEdit.Route, seq: Int, session: String? = nil) async throws -> MachineTicket {
        switch route {
        case .text:
            let mark: TicketEdit.Changes = session.map { ["editedBy": ["kind": "session", "sessionId": .string($0)]] } ?? [:]
            return try await send("PATCH", TicketPaths.ticket(id), body: changes.merging(mark) { a, _ in a }, .ifMatch(seq), wait: Self.writeTimeout)
        case .plan:
            return try await send("PATCH", TicketPaths.planFields(id), body: changes, .ifMatch(seq, bySession: session != nil), wait: Self.writeTimeout)
        }
    }

    public func move(_ id: String, _ drop: TicketDrop) async throws -> MachineTicket {
        try await send("POST", TicketPaths.move(id), body: drop.request, .ifMatch(drop.seq), wait: Self.writeTimeout)
    }

    public func deleteTicket(_ id: String) async throws { try await perform("DELETE", TicketPaths.ticket(id), wait: Self.writeTimeout) }

    // MARK: Its gates and stages

    public func detail(ticket id: String) async throws -> TicketDetail { try await send("GET", TicketPaths.ticket(id)) }

    public func start(ticket id: String) async throws -> MachineTicket { try await act(id, "start") }
    public func answer(ticket id: String, _ answers: [String: String]) async throws -> MachineTicket { try await act(id, "answers", ["answers": answers]) }
    public func decide(ticket id: String, _ decision: TicketGateDecision) async throws -> MachineTicket { try await act(id, "decision", decision) }
    public func hold(ticket id: String, _ hold: Bool) async throws -> MachineTicket {
        try await send("POST", TicketPaths.holdGate(id), body: ["hold": hold], wait: Self.writeTimeout)
    }
    public func abort(ticket id: String) async throws -> MachineTicket { try await act(id, "abort") }
    public func resume(ticket id: String) async throws -> MachineTicket { try await act(id, "resume") }
    public func rewatch(ticket id: String) async throws -> MachineTicket { try await act(id, "rewatch") }
    public func archive(ticket id: String, reason: String) async throws -> MachineTicket { try await act(id, "archive", ["reason": reason]) }
    /// `discard` drops commits that were never pushed: only once a person was told.
    public func removeWorktree(ticket id: String, discard: Bool = false) async throws -> MachineTicket {
        try await send("POST", TicketPaths.ticket(id).appending("worktree", "remove"), query: discard ? ["discard": "true"] : [:], body: [String: String](), wait: Self.writeTimeout)
    }
    public func postQuestions(ticket id: String) async throws -> MachineTicket { try await send("POST", TicketPaths.ticket(id).appending("questions", "post"), body: [String: String](), wait: Self.writeTimeout) }
    public func correctEscalation(ticket id: String, reason: String) async throws -> MachineTicket { try await act(id, "escalation-reason", ["reason": reason]) }

    /// Triage's plan, while its gate is open.
    public func editPlan(ticket id: String, _ changes: [String: WireValue]) async throws -> MachineTicket { try await patch(id, "plan", changes) }
    /// Triage's record: enum values only.
    public func editRecord(ticket id: String, _ changes: [TicketRecordField: String]) async throws -> MachineTicket {
        try await patch(id, "record", Dictionary(uniqueKeysWithValues: changes.map { ($0.key.rawValue, $0.value) }))
    }
    public func editCases(ticket id: String, _ cases: [WireValue]) async throws -> MachineTicket { try await patch(id, "cases", ["cases": cases]) }
    /// A pack's engine on this ticket; nil goes back to the repository's, else the pack's.
    public func setEngine(ticket id: String, pack: String, _ engine: String?) async throws -> MachineTicket {
        try await patch(id, "stages", ["stages": [pack: engine.map(WireValue.string) ?? .null] as [String: WireValue]])
    }

    /// Takes what triage suggested, the fields named, on the `seq` it was read at; the ticket after it. `already_set`, `suggestion_dismissed`
    /// and `no_suggestion` are the machine's refusals, in its words; a value a person set is never overwritten.
    public func acceptSuggestion(ticket id: String, estimateMinutes: Bool, labels: Bool, seq: Int) async throws -> MachineTicket {
        struct Body: Encodable { let estimateMinutes: Bool?; let labels: Bool? }
        return try await send("POST", TicketPaths.suggestion(id, "accept"), body: Body(estimateMinutes: estimateMinutes ? true : nil, labels: labels ? true : nil), .ifMatch(seq), wait: Self.writeTimeout)
    }

    /// Lets the suggestion go; it stays in the record, dismissed.
    public func dismissSuggestion(ticket id: String) async throws -> MachineTicket {
        try await send("POST", TicketPaths.suggestion(id, "dismiss"), body: [String: String](), wait: Self.writeTimeout)
    }

    // MARK: Duplicates, findings, evidence

    public func giveContext(ticket id: String, _ context: [String: String]) async throws -> MachineTicket { try await act(id, "context", context) }
    public func answerDedup(ticket id: String, _ choice: TicketDedupChoice) async throws -> MachineTicket { try await act(id, "dedup", choice) }
    public func merge(ticket id: String, into other: String) async throws -> MachineTicket { try await act(id, "merge", ["into": other]) }
    public func unmerge(ticket id: String) async throws -> MachineTicket { try await act(id, "unmerge") }
    public func rateEvidence(ticket id: String, useful: Bool, note: String? = nil) async throws -> MachineTicket {
        struct Body: Encodable { let useful: Bool; let note: String? }
        return try await send("POST", TicketPaths.ticket(id).appending("evidence", "feedback"), body: Body(useful: useful, note: note), wait: Self.writeTimeout)
    }
    public func dismissFinding(ticket id: String, _ finding: String, reason: String?) async throws -> MachineTicket {
        struct Body: Encodable { let reason: String? }
        return try await send("POST", TicketPaths.ticket(id).appending("findings", finding, "dismiss"), body: Body(reason: reason), wait: Self.writeTimeout)
    }
    public func waiveDesignFinding(ticket id: String, _ finding: String, _ waiver: TicketWaiver) async throws -> MachineTicket {
        try await send("POST", TicketPaths.ticket(id).appending("design", "findings", finding, "waive"), body: waiver, wait: Self.writeTimeout)
    }
    public func addFinding(ticket id: String, _ finding: TicketNewFinding, key: String) async throws -> MachineTicket {
        try await send("POST", TicketPaths.ticket(id).appending("findings"), body: finding, .key(key), wait: Self.writeTimeout)
    }
    public func diff(ticket id: String, file: String? = nil) async throws -> TicketDiff {
        try await send("GET", TicketPaths.ticket(id).appending("diff"), query: file.map { ["file": $0] } ?? [:])
    }

    /// A run's file, whole.
    public func artifact(ticket id: String, _ artifact: String) async throws -> Data {
        try await bytes(TicketPaths.ticket(id).appending("artifacts", artifact), wait: Self.writeTimeout).0
    }

    // MARK: Comments and subtasks

    public func comments(ticket id: String) async throws -> [TicketComment] {
        let list: MachineList<TicketComment> = try await send("GET", TicketPaths.comments(id))
        return list.items
    }
    public func subtasks(ticket id: String) async throws -> [TicketSubtask] {
        let list: MachineList<TicketSubtask> = try await send("GET", TicketPaths.subtasks(id))
        return list.items
    }
    /// The client's id is the key's too, so a retry is the same comment.
    public func comment(ticket id: String, commentId: String, body: String, kind: TicketComment.Kind = .note, author: TicketComment.Author = .person, name: String? = nil) async throws -> TicketComment {
        struct Body: Encodable { let id: String; let body: String; let kind: TicketComment.Kind; let author: TicketComment.Author; let name: String? }
        return try await send("POST", TicketPaths.comments(id), body: Body(id: commentId, body: body, kind: kind, author: author, name: name), .key("comment:\(commentId)"), accept: [200, 201], wait: Self.writeTimeout)
    }
    public func editComment(ticket id: String, _ comment: String, body: String, seq: Int) async throws -> TicketComment {
        try await send("PATCH", TicketPaths.comment(id, comment), body: ["body": body], .ifMatch(seq), wait: Self.writeTimeout)
    }
    public func deleteComment(ticket id: String, _ comment: String) async throws { try await perform("DELETE", TicketPaths.comment(id, comment), wait: Self.writeTimeout) }
    public func addSubtask(ticket id: String, subtaskId: String, text: String, order: Double?) async throws -> TicketSubtask {
        struct Body: Encodable { let id: String; let text: String; let order: Double? }
        return try await send("POST", TicketPaths.subtasks(id), body: Body(id: subtaskId, text: text, order: order), .key("subtask:\(subtaskId)"), accept: [200, 201], wait: Self.writeTimeout)
    }
    public func editSubtask(ticket id: String, _ subtask: String, _ changes: [String: WireValue], seq: Int, session: String? = nil) async throws -> TicketSubtask {
        try await send("PATCH", TicketPaths.subtask(id, subtask), body: changes, .ifMatch(seq, bySession: session != nil), wait: Self.writeTimeout)
    }
    public func deleteSubtask(ticket id: String, _ subtask: String) async throws { try await perform("DELETE", TicketPaths.subtask(id, subtask), wait: Self.writeTimeout) }

    // MARK: Sessions

    public func take(ticket id: String, _ take: TicketTake) async throws -> MachineTicket {
        try await send("POST", TicketPaths.session(id), body: take, accept: [200, 201], wait: Self.writeTimeout)
    }
    public func report(ticket id: String, _ report: TicketReport) async throws -> MachineTicket {
        try await send("PATCH", TicketPaths.session(id), body: report, wait: Self.writeTimeout)
    }
    /// An outbox's, as it was written.
    public func report(ticket id: String, body: WireValue) async throws -> MachineTicket {
        try await send("PATCH", TicketPaths.session(id), body: body, wait: Self.writeTimeout)
    }
    public func release(ticket id: String, _ holder: TicketHolder) async throws {
        try await perform("DELETE", TicketPaths.session(id), body: holder, wait: Self.writeTimeout)
    }
    public func handOff(ticket id: String, _ handoff: TicketHandoff) async throws -> MachineTicket {
        try await send("POST", TicketPaths.handoff(id), body: handoff, wait: Self.writeTimeout)
    }

    // MARK: Budgets

    public func budgets() async throws -> [MachineBudget] {
        let list: MachineList<MachineBudget> = try await send("GET", TicketPaths.budgets)
        return list.items
    }
    public func setBudget(_ scope: MachineBudget.Scope, _ id: String, limitUsd: Double?, rev: Int) async throws -> MachineBudget {
        try await send("PUT", TicketPaths.budget(scope, id), body: MachineBudgetLimit(limitUsd: limitUsd), .ifMatch(rev), wait: Self.writeTimeout)
    }
    public func raiseBudget(_ scope: MachineBudget.Scope, _ id: String, _ raise: MachineBudgetRaise) async throws -> MachineBudgetRaised {
        try await send("POST", TicketPaths.raise(scope, id), body: raise, wait: Self.writeTimeout)
    }

    // MARK: The planner

    /// A kind's list as it came, and the seq it was read at.
    public func planner(_ kind: StreamEntity.Kind, ticket: String? = nil) async throws -> PlannerList {
        try await send("GET", PlannerPaths.list(kind), query: ticket.map { ["taskId": $0] } ?? [:])
    }
    /// The same, read as its entity; one that can't be read is left out.
    public func planner<E: PlannerEntity>(_ type: E.Type) async throws -> [E] { try await planner(E.kind).items.compactMap { try? $0.decoded() } }
    public func create<E: PlannerEntity>(_ type: E.Type = E.self, id: String, _ fields: [String: WireValue]) async throws -> E {
        try await send("POST", PlannerPaths.list(E.kind), body: fields.merging(["id": .string(id)]) { $1 }, .key("\(E.kind.rawValue):\(id)"), accept: [200, 201], wait: Self.writeTimeout)
    }
    public func edit<E: PlannerEntity>(_ type: E.Type = E.self, id: String, _ changes: [String: WireValue], seq: Int) async throws -> E {
        try await send("PATCH", PlannerPaths.item(E.kind, id), body: changes, .ifMatch(seq), wait: Self.writeTimeout)
    }
    public func delete<E: PlannerEntity>(_ type: E.Type, id: String) async throws { try await perform("DELETE", PlannerPaths.item(E.kind, id), wait: Self.writeTimeout) }
    /// The same, as it comes: for a kind named at run time.
    public func create(_ kind: StreamEntity.Kind, id: String, _ fields: [String: WireValue]) async throws -> WireValue {
        try await send("POST", PlannerPaths.list(kind), body: fields.merging(["id": .string(id)]) { $1 }, .key("\(kind.rawValue):\(id)"), accept: [200, 201], wait: Self.writeTimeout)
    }
    public func edit(_ kind: StreamEntity.Kind, id: String, _ changes: [String: WireValue], seq: Int) async throws -> WireValue {
        try await send("PATCH", PlannerPaths.item(kind, id), body: changes, .ifMatch(seq), wait: Self.writeTimeout)
    }
    public func delete(_ kind: StreamEntity.Kind, id: String) async throws { try await perform("DELETE", PlannerPaths.item(kind, id), wait: Self.writeTimeout) }
    /// What was focused, once it was: the entry's key keeps it once.
    public func log(focus body: WireValue, key: String) async throws {
        try await perform("POST", PlannerPaths.list(.focus), body: body, .key(key), wait: Self.writeTimeout)
    }

    private func act(_ id: String, _ route: String) async throws -> MachineTicket { try await act(id, route, [String: String]()) }
    private func act<B: Encodable>(_ id: String, _ route: String, _ body: B, accept: Set<Int> = [200]) async throws -> MachineTicket {
        try await send("POST", TicketPaths.ticket(id).appending(route), body: body, accept: accept, wait: Self.writeTimeout)
    }
    private func patch<B: Encodable>(_ id: String, _ route: String, _ body: B) async throws -> MachineTicket {
        try await send("PATCH", TicketPaths.ticket(id).appending(route), body: body, wait: Self.writeTimeout)
    }
}

/// A list of the planner's, each item as it came.
public struct PlannerList: Decodable, Equatable, Sendable {
    public let items: [WireValue]
    public let seq: Int?
}

/// `POST /tasks/{id}/decision`: always with the gate that was shown.
public struct TicketGateDecision: Encodable, Equatable, Sendable {
    public let decision: TaskDecision
    public let gate: String
    public var reason: String?
    public var approver: String?
    /// The plan gate: criteria with no scenario, excused as untestable.
    public var untestable: [String]?
    /// The memory gate: false approves without writing the proposed rules.
    public var applyRules: Bool?
    /// A split's gate: the ticket stays whole.
    public var keepWhole: Bool?
    /// A review gate's approval: what the person changed in the review before it is posted.
    public var edits: ReviewEdits?

    public init(_ decision: TaskDecision, gate: String, reason: String? = nil, approver: String? = nil, untestable: [String]? = nil, applyRules: Bool? = nil, keepWhole: Bool? = nil, edits: ReviewEdits? = nil) {
        (self.decision, self.gate, self.reason, self.approver) = (decision, gate, reason, approver)
        (self.untestable, self.applyRules, self.keepWhole, self.edits) = (untestable, applyRules, keepWhole, edits)
    }

    private enum CodingKeys: String, CodingKey { case decision, gate, reason, approver, untestable, applyRules, keepWhole, edits }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(decision.rawValue, forKey: .decision)
        try c.encode(gate, forKey: .gate)
        try c.encodeIfPresent(reason, forKey: .reason)
        try c.encodeIfPresent(approver, forKey: .approver)
        try c.encodeIfPresent(untestable, forKey: .untestable)
        try c.encodeIfPresent(applyRules, forKey: .applyRules)
        try c.encodeIfPresent(keepWhole, forKey: .keepWhole)
        try c.encodeIfPresent(edits, forKey: .edits)
    }
}

/// The record's fields a person corrects, and the only values each takes.
public enum TicketRecordField: String, CaseIterable, Sendable {
    case kind, typeOfWork, size, riskPrelim, priority

    public var values: [String] {
        switch self {
        case .kind: ["bug", "feature", "task", "chore", "question", "incident"]
        case .typeOfWork: ["frontend", "backend", "infra", "data", "docs", "mixed"]
        case .size: ["XS", "S", "M", "L", "XL"]
        case .riskPrelim: ["low", "medium", "high"]
        case .priority: ["P0", "P1", "P2", "P3"]
        }
    }
}

/// The dedup gate's answer; `of` names listed candidates only.
public enum TicketDedupChoice: Encodable, Equatable, Sendable {
    case duplicate(of: String), related(to: [String]), neither

    private enum CodingKeys: String, CodingKey { case choice, of }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .duplicate(let id): try c.encode("duplicate", forKey: .choice); try c.encode([id], forKey: .of)
        case .related(let ids): try c.encode("related", forKey: .choice); try c.encode(ids, forKey: .of)
        case .neither: try c.encode("neither", forKey: .choice)
        }
    }
}

/// A design finding let through at the sign-off.
public struct TicketWaiver: Encodable, Equatable, Sendable {
    public enum Kind: String, Encodable, CaseIterable, Sendable {
        /// The reviewer was wrong.
        case notADifference = "not_a_difference"
        /// The difference is real, and allowed.
        case accepted
    }
    public let kind: Kind
    public let reason: String
    public init(_ kind: Kind, reason: String) { (self.kind, self.reason) = (kind, reason) }
    /// The machine takes 3 to 500 characters.
    public var isWhole: Bool { (3...500).contains(reason.trimmingCharacters(in: .whitespacesAndNewlines).count) }
}

/// A finding Verify missed.
public struct TicketNewFinding: Encodable, Equatable, Sendable {
    public enum Severity: String, Encodable, CaseIterable, Sendable { case blocker, shouldFix = "should_fix", nit }
    public let title: String
    public let severity: Severity
    public let path: String?
    public let line: Int?
    public init(title: String, severity: Severity, path: String? = nil, line: Int? = nil) { (self.title, self.severity, self.path, self.line) = (title, severity, path, line) }
}
