import Foundation

/// `GET /tasks/{id}/timeline`: the journey a task made, stage by stage, with the machine's own words for each
/// entry and where the time went. Read when its tab opens; never polled.
public struct TaskTimeline: Decodable, Equatable, Sendable {
    public enum ActorKind: String, LenientEnum { case person, agent, system, unknown }
    public enum Tone: String, LenientEnum { case normal, waiting, back, unknown }
    public enum Kind: String, LenientEnum {
        case captured, linkedJira = "linked_jira", jiraMoved = "jira_moved", runStarted = "run_started", runFinished = "run_finished", phase
        case wrotePlan = "wrote_plan", questionAsked = "question_asked", answered, planReady = "plan_ready", planRevised = "plan_revised"
        case sentBack = "sent_back", approved, waitingForStart = "waiting_for_start", queued, comment, prOpened = "pr_opened"
        case checksFailed = "checks_failed", checksPassed = "checks_passed", merged, escalated, stopped, resumed, archived, cancelled
        case sessionTaken = "session_taken", sessionReported = "session_reported", waitingOnYou = "waiting_on_you", suggestion, other, unknown
    }

    public struct Actor: Decodable, Equatable, Sendable {
        public let kind: ActorKind
        public let name: String
        public let engine: String?
        /// What it did, when the machine says: "created", "moved", "your Approve, plan v2".
        public let how: String?

        public init(kind: ActorKind, name: String, engine: String? = nil, how: String? = nil) { (self.kind, self.name, self.engine, self.how) = (kind, name, engine, how) }
        enum CodingKeys: String, CodingKey { case kind, name, engine, how }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            let kind: ActorKind? = c.lenient(.kind)
            self.kind = kind.map { $0 == .unknown ? .system : $0 } ?? .system
            name = c.lenient(.name) ?? ""
            engine = c.lenient(.engine)
            how = c.lenient(.how)
        }
    }

    /// One line the machine writes of a stage, with who did it.
    public struct Summary: Decodable, Equatable, Sendable {
        public let actor: Actor
        public let text: String
    }

    public struct Entry: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let at: String
        public let actor: Actor
        /// An unknown kind is `other`, never dropped.
        public let kind: Kind
        public let text: String
        public let quote: String?
        public let tone: Tone
        /// For `waitingOnYou`.
        public let waitMs: Int?
        /// For `waitingForStart`: its place in the queue.
        public let queuePosition: Int?

        enum CodingKeys: String, CodingKey { case id, at, actor, kind, text, quote, tone, waitMs, queuePosition }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            at = try c.decode(String.self, forKey: .at)
            text = try c.decode(String.self, forKey: .text)
            actor = c.lenient(.actor) ?? Actor(kind: .system, name: "")
            let kind: Kind? = c.lenient(.kind)
            self.kind = kind.map { $0 == .unknown ? .other : $0 } ?? .other
            quote = c.lenient(.quote)
            let tone: Tone? = c.lenient(.tone)
            self.tone = tone.map { $0 == .unknown ? .normal : $0 } ?? .normal
            waitMs = c.lenient(.waitMs)
            queuePosition = c.lenient(.queuePosition)
        }
    }

    public struct Stage: Decodable, Equatable, Sendable, Identifiable {
        /// The machine's name: Intake, Triage, Plan, Build, Verify, Evidence, Ship, Done.
        public let stage: String
        public let start: String
        public let end: String?
        public let durationMs: Int
        public let current: Bool
        /// "18m of 4h".
        public let limitMs: Int?
        public let by: Actor
        public let waitingOnYouMs: Int
        /// Present for `view=everything`, and for the current stage in `view=stages`.
        public let entries: [Entry]
        public let summary: Summary?
        public var id: String { "\(stage)|\(start)" }

        enum CodingKeys: String, CodingKey { case stage, start, end, durationMs, current, limitMs, by, waitingOnYouMs, entries, summary }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            stage = try c.decode(String.self, forKey: .stage)
            start = try c.decode(String.self, forKey: .start)
            end = c.lenient(.end)
            durationMs = c.lenient(.durationMs) ?? 0
            current = c.lenient(.current) ?? false
            limitMs = c.lenient(.limitMs)
            by = c.lenient(.by) ?? Actor(kind: .system, name: "")
            waitingOnYouMs = c.lenient(.waitingOnYouMs) ?? 0
            entries = c.list(.entries)
            summary = c.lenient(.summary)
        }
    }

    /// Where the time went; the four add up to `wallMs`, wall-clock.
    public struct Totals: Decodable, Equatable, Sendable {
        public let agentsMs: Int
        public let onYouMs: Int
        public let waitingForStartMs: Int
        public let notTriagedMs: Int
        public let wallMs: Int
    }
    public struct Next: Decodable, Equatable, Sendable {
        public let stage: String
        /// "when the pull request is found".
        public let when: String
        public init(stage: String, when: String) { (self.stage, self.when) = (stage, when) }
    }

    public let since: String
    public let totals: Totals
    public let stages: [Stage]
    public let next: Next?
    /// How often it went back a stage.
    public let movesBack: Int
    public let nextCursor: String?

    enum CodingKeys: String, CodingKey { case since, totals, stages, next, movesBack, nextCursor }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = try c.decode(String.self, forKey: .since)
        totals = try c.decode(Totals.self, forKey: .totals)
        stages = c.list(.stages)
        next = c.lenient(.next)
        movesBack = c.lenient(.movesBack) ?? 0
        nextCursor = c.lenient(.nextCursor)
    }
}

extension MachineClient {
    public enum TimelineView: String, Sendable { case stages, everything }

    /// `before` is a page's `nextCursor`.
    public func timeline(ticket id: String, view: TimelineView = .stages, before: String? = nil, limit: Int? = nil) async throws -> TaskTimeline {
        var query = ["view": view.rawValue]
        if let before { query["before"] = before }
        if let limit { query["limit"] = String(limit) }
        return try await send("GET", TicketPaths.ticket(id).appending("timeline"), query: query)
    }

    /// The live facts of the task's pull request; read when its tab opens.
    public func pr(ticket id: String) async throws -> TaskPrRead { try await send("GET", TicketPaths.ticket(id).appending("pr")) }
}
