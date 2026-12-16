import Foundation

/// A ticket's card beside its plan: what its stages found and what its gate asks, flat on the `Task`
/// (luna-tui `packages/contracts`, `Task`). Every part is read by itself: one this build can't read is
/// missing, never the ticket.
public struct TicketCard: Decodable, Equatable, Sendable {
    public struct Diff: Decodable, Equatable, Sendable { public let added: Int; public let removed: Int }
    public struct Tests: Decodable, Equatable, Sendable { public let passed: Int; public let total: Int }
    public struct Roll: Decodable, Equatable, Sendable { public let from: String; public let onto: String }
    /// The latest stage run that ended.
    public struct LastRun: Decodable, Equatable, Sendable {
        public let stage: String
        public let engine: String?
        public let outcome: String?
        public let summary: String?
        public let at: String?
    }

    public struct Retries: Decodable, Equatable, Sendable {
        public let verify: Int
        public let e2e: Int
        public let ci: Int
        public let total: Int
    }

    /// The linked Jira issue as the machine last saw it.
    public struct Jira: Decodable, Equatable, Sendable {
        public struct Blocked: Decodable, Equatable, Sendable { public let wanted: String; public let current: String?; public let why: String }
        public let key: String
        public let url: String?
        public let site: String?
        public let issueType: String?
        public let status: String?
        public let priority: String?
        public let dueAt: String?
        public let blocked: Blocked?
    }

    /// The machine's clocks; each is missing while its condition doesn't hold.
    public struct Clocks: Decodable, Equatable, Sendable {
        public struct Clock: Decodable, Equatable, Sendable {
            public let dueAt: String
            public let overdue: Bool
            public let targetSecs: Double
            public let since: String?
            public let warn: Bool?
        }
        public let gate: Clock?
        public let stage: Clock?
        public let cycle: Clock?
        public let jiraDue: Clock?

        enum CodingKeys: String, CodingKey { case gate, stage, cycle, jiraDue }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            gate = c.lenient(.gate)
            stage = c.lenient(.stage)
            cycle = c.lenient(.cycle)
            jiraDue = c.lenient(.jiraDue)
        }
    }

    /// What triage suggests of the hours and the labels, never applied by itself: the person takes each, or dismisses it all.
    public struct Suggestion: Decodable, Equatable, Sendable {
        public enum Field: String, LenientEnum { case estimateMinutes, labels, unknown }
        public let estimateMinutes: Int?
        /// Label ids; the names are the planner's.
        public let labels: [String]
        public let at: String
        public let model: String
        /// The Triage Record version it was made for.
        public let version: Int
        public let dismissedAt: String?
        /// The fields the person took; their values are on the ticket.
        public let accepted: [Field]

        /// What is suggested and not yet taken.
        public var pending: [Field] {
            var out: [Field] = []
            if estimateMinutes != nil, !accepted.contains(.estimateMinutes) { out.append(.estimateMinutes) }
            if !labels.isEmpty, !accepted.contains(.labels) { out.append(.labels) }
            return out
        }

        /// Shown while it was not dismissed and something of it is left to take.
        public var isOpen: Bool { dismissedAt == nil && !pending.isEmpty }

        enum CodingKeys: String, CodingKey { case estimateMinutes, labels, at, model, version, dismissedAt, accepted }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            estimateMinutes = c.lenient(.estimateMinutes)
            labels = c.list(.labels)
            at = c.lenient(.at) ?? ""
            model = c.lenient(.model) ?? ""
            version = c.lenient(.version) ?? 1
            dismissedAt = c.lenient(.dismissedAt)
            accepted = c.list(.accepted)
        }
    }

    /// What triage decided about the ticket.
    public struct Record: Decodable, Equatable, Sendable {
        public struct Answer: Decodable, Equatable, Sendable { public let question: String; public let answer: String?; public let by: String? }
        public let kind: String
        public let goal: String?
        public let size: String
        public let urgency: String?
        public let risk: String?
        public let decision: String?
        public let reason: String?
        public let summary: String?
        public let typeOfWork: String?
        public let riskPrelim: String?
        /// "P0" to "P3".
        public let priority: String?
        /// The fields a person corrected; the rest are the machine's.
        public let editedFields: [String]
        public let qa: [Answer]
        public let suggestion: Suggestion?
        /// How many times triage wrote it.
        public let version: Int?
        /// "person" when a person corrected it; else the machine's.
        public let decisionBy: String?
        /// The priority's sub-scores in the machine's order: who, what, impact, time, demand.
        public let priorityScores: [Score]
        public var decidedByPerson: Bool { decisionBy == "person" }
        public struct Score: Equatable, Sendable { public let label: String; public let value: Int }

        enum CodingKeys: String, CodingKey { case kind, goal, size, urgency, risk, decision, reason, summary, typeOfWork, riskPrelim, urgencyDetail, editedFields, qa, suggestion, version, decisionBy }
        private struct Urgency: Decodable { let priority: String?; let subScores: [String: Int]? }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            kind = try c.decode(String.self, forKey: .kind)
            size = try c.decode(String.self, forKey: .size)
            goal = c.lenient(.goal)
            urgency = c.lenient(.urgency)
            risk = c.lenient(.risk)
            decision = c.lenient(.decision)
            reason = c.lenient(.reason)
            summary = c.lenient(.summary)
            typeOfWork = c.lenient(.typeOfWork)
            riskPrelim = c.lenient(.riskPrelim)
            let detail = c.lenient(Urgency.self, .urgencyDetail)
            priority = detail?.priority
            priorityScores = ["who", "what", "impact", "time", "demand"].compactMap { key in detail?.subScores?[key].map { Score(label: key, value: $0) } }
            version = c.lenient(.version)
            decisionBy = c.lenient(.decisionBy)
            editedFields = c.list(.editedFields)
            qa = c.list(.qa)
            suggestion = c.lenient(.suggestion)
        }
    }

    /// What Intake's duplicate check found.
    public struct Dedup: Decodable, Equatable, Sendable {
        public struct Candidate: Decodable, Equatable, Sendable { public let id: String; public let kind: String; public let score: Double; public let slot: Int }
        public let outcome: String
        public let chosen: String?
        public let candidates: [Candidate]

        enum CodingKeys: String, CodingKey { case outcome, chosen, candidates }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            outcome = try c.decode(String.self, forKey: .outcome)
            chosen = c.lenient(.chosen)
            candidates = c.list(.candidates)
        }
    }

    public struct Part: Decodable, Equatable, Sendable { public let n: Int; public let of: Int }

    public let branch: String?
    public let resumeTo: String?
    public let archiveReason: String?
    public let workedMs: Double?
    public let completedAt: String?
    public let diff: Diff?
    public let tests: Tests?
    public let retries: Retries?
    public let lastRun: LastRun?
    public let jira: Jira?
    public let clocks: Clocks?
    /// The engine picked for a pack; one left out runs on luna.yaml's, else its default.
    public let engines: [String: String]
    public let record: Record?
    public let evidence: TicketEvidence?
    /// What the open gate asks (`gate.requested`).
    public let requested: WireValue?
    public let actualSeconds: Int
    public let rolledCount: Int
    public let lastRoll: Roll?
    /// Where it came from, as the machine keeps it.
    public let sourceDetail: WireValue?
    public let owners: [String]
    public let followers: [String]
    /// How many reports the card stands for.
    public let demand: Int?
    public let mergedInto: String?
    public let merged: [String]
    public let related: [String]
    public let dedup: Dedup?
    public let splitFrom: String?
    public let splitInto: [String]
    public let splitPart: Part?
    /// Pages a person tied to it, by name.
    public let links: [String: String]
    /// The tickets it waits for.
    public let dependsOn: [String]
    public let worktree: Bool

    enum CodingKeys: String, CodingKey {
        case branch, resumeTo, archiveReason, workedMs, completedAt, diff, tests, retries, lastRun, jira, sla, stages, record, evidence, gate
        case actualSeconds, rolledCount, lastRoll, source, owners, followers, demand, mergedInto, merged, related, dedup, splitFrom, splitInto, splitPart, links, dependsOn
        case worktreePath
    }
    private struct Gate: Decodable { let requested: WireValue? }
    private struct Named: Decodable { let id: String }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        branch = c.lenient(.branch)
        resumeTo = c.lenient(.resumeTo)
        archiveReason = c.lenient(.archiveReason)
        workedMs = c.lenient(.workedMs)
        completedAt = c.lenient(.completedAt)
        diff = c.lenient(.diff)
        tests = c.lenient(.tests)
        retries = c.lenient(.retries)
        lastRun = c.lenient(.lastRun)
        jira = c.lenient(.jira)
        clocks = c.lenient(.sla)
        engines = c.lenient(.stages) ?? [:]
        record = c.lenient(.record)
        evidence = c.lenient(.evidence)
        requested = c.lenient(Gate.self, .gate)?.requested
        actualSeconds = c.lenient(.actualSeconds) ?? 0
        rolledCount = c.lenient(.rolledCount) ?? 0
        lastRoll = c.lenient(.lastRoll)
        sourceDetail = c.lenient(.source)
        owners = c.list(.owners)
        followers = c.list(.followers)
        demand = c.lenient(.demand)
        mergedInto = c.lenient(.mergedInto)
        merged = c.list(Named.self, .merged).map(\.id)
        related = c.list(.related)
        dedup = c.lenient(.dedup)
        splitFrom = c.lenient(.splitFrom)
        splitInto = c.list(.splitInto)
        splitPart = c.lenient(.splitPart)
        links = c.lenient(.links) ?? [:]
        dependsOn = c.list(.dependsOn)
        // Only whether there is one: no path of another host is kept.
        worktree = c.lenient(String.self, .worktreePath) != nil
    }
}

/// What shows a change does what the ticket asked (`EvidencePack`).
public struct TicketEvidence: Decodable, Equatable, Sendable {
    public struct Scenario: Decodable, Equatable, Sendable { public let text: String; public let test: String?; public let result: String }
    public struct Media: Decodable, Equatable, Sendable { public let kind: String; public let label: String; public let url: String }
    public struct Finding: Decodable, Equatable, Sendable { public let id: String; public let title: String; public let severity: String; public let resolution: String? }
    public struct Fix: Decodable, Equatable, Sendable { public let sha: String; public let scope: String; public let summary: String; public let at: String }
    public let summary: String
    public let format: String?
    public let scenarios: [Scenario]
    public let findings: [String]
    public let findingsDetail: [Finding]
    public let outOfMap: [String]
    public let risk: String?
    public let rollback: String?
    public let howToVerify: String?
    public let commitSha: String?
    public let media: [Media]
    public let note: String?
    public let previewUrl: String?
    public let published: Bool
    public let revision: Int?
    public let fixes: [Fix]

    enum CodingKeys: String, CodingKey {
        case summary, format, scenarios, findings, findingsDetail, outOfMap, risk, rollback, howToVerify, commitSha, media, note, previewUrl, published, revision, fixes
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        summary = try c.decode(String.self, forKey: .summary)
        format = c.lenient(.format)
        scenarios = c.list(.scenarios)
        findings = c.list(.findings)
        findingsDetail = c.list(.findingsDetail)
        outOfMap = c.list(.outOfMap)
        risk = c.lenient(.risk)
        rollback = c.lenient(.rollback)
        howToVerify = c.lenient(.howToVerify)
        commitSha = c.lenient(.commitSha)
        media = c.list(.media)
        note = c.lenient(.note)
        previewUrl = c.lenient(.previewUrl)
        published = c.lenient(.published) ?? false
        revision = c.lenient(.revision)
        fixes = c.list(.fixes)
    }
}
