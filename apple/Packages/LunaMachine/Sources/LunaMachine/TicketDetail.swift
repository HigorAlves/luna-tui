import Foundation

/// `GET /tasks/{id}`: the ticket and what its stages did. A part this build can't read is missing, never
/// the whole.
public struct TicketDetail: Decodable, Equatable, Sendable {
    public let task: MachineTicket
    public let runs: [TicketRun]
    public let approvals: [TicketApproval]
    public let events: [TicketEvent]
    public let artifacts: [TicketArtifact]
    public let progress: TicketProgress?
    public let reports: TicketReports?
    public let ship: TicketShip?
    /// The pull request as the machine holds it locally; its live facts are `GET /tasks/{id}/pr`'s.
    public let pr: TaskPr?
    public let plan: TaskPlan?
    public let tests: TaskTests?
    public let criteriaStatus: [CriterionStatus]
    public let questions: [TaskQuestion]
    public let engines: [TaskEngineUse]

    enum CodingKeys: String, CodingKey { case task, stageRuns, approvals, events, artifacts, buildProgress, reports, ship, pr, plan, tests, criteriaStatus, questions, engines }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        task = try c.decode(MachineTicket.self, forKey: .task)
        runs = c.list(.stageRuns)
        approvals = c.list(.approvals)
        events = c.list(.events)
        artifacts = c.list(.artifacts)
        progress = c.lenient(.buildProgress)
        reports = c.lenient(.reports)
        ship = c.lenient(.ship)
        pr = c.lenient(.pr)
        plan = c.lenient(.plan)
        tests = c.lenient(.tests)
        criteriaStatus = c.list(.criteriaStatus)
        questions = c.list(.questions)
        engines = c.list(.engines)
    }

    /// The gate that is open, with what the stage before it made.
    public var open: TicketApproval? { approvals.last { $0.decision == nil } }
    /// The newest of a kind, decided or not: a plan stays readable once it was approved.
    public func latest(_ kind: String) -> TicketApproval? { approvals.last { $0.kind == kind } }
    public var running: TicketRun? { runs.last { $0.status == "running" } }
    /// What every run cost; nil when none said.
    public var spentUsd: Double? {
        let costs = runs.compactMap(\.costUsd)
        return costs.isEmpty ? nil : costs.reduce(0, +)
    }
}

public struct TicketRun: Decodable, Equatable, Sendable, Identifiable {
    public struct Case: Decodable, Equatable, Sendable { public let title: String; public let ok: Bool }
    public let id: String
    public let stage: String
    public let attempt: Int
    public let status: String
    public let outcome: String?
    public let costUsd: Double?
    public let turns: Int?
    public let cases: [Case]
    public let engine: String?
    public let modelId: String?
    public let startedAt: String?
    public let endedAt: String?
    public let durationMs: Int?
    /// Why it failed, in the stage's words.
    public let error: String?
    public let effort: String?
    public let tokens: Tokens?

    public struct Tokens: Decodable, Equatable, Sendable { public let input: Int; public let output: Int }

    enum CodingKeys: String, CodingKey { case id, stage, attempt, status, outcome, costUsd, turns, cases, engine, modelId, startedAt, endedAt, durationMs, error, effort, tokens }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        stage = try c.decode(String.self, forKey: .stage)
        attempt = c.lenient(.attempt) ?? 1
        status = c.lenient(.status) ?? "unknown"
        outcome = c.lenient(.outcome)
        costUsd = c.lenient(.costUsd)
        turns = c.lenient(.turns)
        cases = c.list(.cases)
        engine = c.lenient(.engine)
        modelId = c.lenient(.modelId)
        startedAt = c.lenient(.startedAt)
        endedAt = c.lenient(.endedAt)
        durationMs = c.lenient(.durationMs)
        error = c.lenient(.error)
        effort = c.lenient(.effort)
        tokens = c.lenient(.tokens)
    }
}

/// A gate that was asked, and how it was answered.
public struct TicketApproval: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: String
    public let requested: WireValue
    public let decision: String?
    public let reason: String?
    public let response: WireValue?
    public let createdAt: String?
    public let decidedAt: String?

    enum CodingKeys: String, CodingKey { case id, kind, requested, decision, reason, response, createdAt, decidedAt }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        requested = c.lenient(.requested) ?? [:]
        decision = c.lenient(.decision)
        reason = c.lenient(.reason)
        response = c.lenient(.response)
        createdAt = c.lenient(.createdAt)
        decidedAt = c.lenient(.decidedAt)
    }
}

public struct TicketEvent: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let kind: String
    public let payload: WireValue?
    public let at: String
    public let names: [String]

    enum CodingKeys: String, CodingKey { case id, kind, payload, at, names }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        at = try c.decode(String.self, forKey: .at)
        payload = c.lenient(.payload)
        names = c.list(.names)
    }
}

/// A file a run made. By its name and address, never a path of the machine's.
public struct TicketArtifact: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let runId: String?
    public let kind: String
    public let label: String
    public let name: String?
    public let href: String?

    enum CodingKeys: String, CodingKey { case id, stageRunId, kind, label, name, href }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = try c.decode(String.self, forKey: .kind)
        label = c.lenient(.label) ?? ""
        runId = c.lenient(.stageRunId)
        name = c.lenient(.name)
        href = c.lenient(.href)
    }

    public var isImage: Bool { kind == "screenshot" }
}

/// What Build shows while it runs.
public struct TicketProgress: Decodable, Equatable, Sendable {
    public struct Scenario: Decodable, Equatable, Sendable { public let id: String; public let state: String }
    public struct Limits: Decodable, Equatable, Sendable { public let max_iterations: Double?; public let max_tokens: Double?; public let max_minutes: Double? }
    public struct Budget: Decodable, Equatable, Sendable { public let iterations: Double; public let tokens: Double?; public let minutes: Double; public let limits: Limits? }
    public let scenarios: [Scenario]
    public let budget: Budget?

    enum CodingKeys: String, CodingKey { case scenarios, budget }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        scenarios = c.list(.scenarios)
        budget = c.lenient(.budget)
    }

    public var green: Int { scenarios.count { $0.state == "green" } }
}

/// The reports of the stages that passed.
public struct TicketReports: Decodable, Equatable, Sendable {
    public struct Finding: Decodable, Equatable, Sendable, Identifiable {
        public struct Resolution: Decodable, Equatable, Sendable { public let status: String; public let by: String? }
        public let id: String
        public let path: String
        public let line: Int
        public let severity: String
        public let title: String
        public let body: String?
        public let criterion: String?
        public let unsure: Bool
        public let resolution: Resolution?

        enum CodingKeys: String, CodingKey { case id, path, line, severity, title, body, criterion_ref, unsure, resolution }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            path = c.lenient(.path) ?? ""
            line = c.lenient(.line) ?? 0
            // One from before ids is named by where it is; it can be read, never dismissed.
            id = c.lenient(.id) ?? ""
            severity = c.lenient(.severity) ?? "nit"
            body = c.lenient(.body)
            criterion = c.lenient(.criterion_ref)
            unsure = c.lenient(.unsure) ?? false
            resolution = c.lenient(.resolution)
        }
    }
    public struct Build: Decodable, Equatable, Sendable {
        public struct Test: Decodable, Equatable, Sendable { public let scenario: String; public let before: String?; public let after: String? }
        public let tests: [Test]
        public let summary: WireValue?
        enum CodingKeys: String, CodingKey { case tests, summary }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            tests = c.list(.tests)
            summary = c.lenient(.summary)
        }
    }
    public struct Verify: Decodable, Equatable, Sendable {
        public let findings: [Finding]
        public let e2e: WireValue?
        public let design: WireValue?
        enum CodingKeys: String, CodingKey { case findings, e2e, design }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            findings = c.list(.findings)
            e2e = c.lenient(.e2e)
            design = c.lenient(.design)
        }
    }
    public let build: Build?
    public let verify: Verify?

    enum CodingKeys: String, CodingKey { case build, verify }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        build = c.lenient(.build)
        verify = c.lenient(.verify)
    }
}

/// The watched pull request, and what it still needs.
public struct TicketShip: Decodable, Equatable, Sendable {
    public struct PR: Decodable, Equatable, Sendable { public let number: Int; public let url: String }
    public struct Item: Decodable, Equatable, Sendable { public let id: String; public let ok: Bool; public let detail: String? }
    public struct AutoMerge: Decodable, Equatable, Sendable { public let allowed: Bool; public let reason: String? }
    public let pr: PR?
    public let ready: Bool
    public let checklist: [Item]
    public let autoMerge: AutoMerge?
    public let fixRounds: Int

    enum CodingKeys: String, CodingKey { case pr, ready, checklist, autoMerge, fixRounds }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pr = c.lenient(.pr)
        ready = c.lenient(.ready) ?? false
        checklist = c.list(.checklist)
        autoMerge = c.lenient(.autoMerge)
        fixRounds = c.lenient(.fixRounds) ?? 0
    }
}

/// `GET /tasks/{id}/diff`.
public struct TicketDiff: Decodable, Equatable, Sendable {
    public struct File: Decodable, Equatable, Sendable, Identifiable {
        public let path: String
        public let status: String
        public let added: Int
        public let removed: Int
        public var id: String { path }
    }
    public let base: String
    public let head: String
    public let files: [File]
    /// The asked file's, cut at 512 KB (`truncated`).
    public let patch: String?
    public let truncated: Bool?

    public var added: Int { files.reduce(0) { $0 + $1.added } }
    public var removed: Int { files.reduce(0) { $0 + $1.removed } }
}
