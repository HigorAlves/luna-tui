import Foundation

// What the machine adds to a task for the task screens (contract: task-view-contract): the card's facts on every
// `Task`, and the typed parts of `GET /tasks/{id}`. Every part is read by itself: one this build can't read is missing,
// never the ticket.

/// The project a task belongs to, as the card draws it.
public struct TaskProjectRef: Decodable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let prefix: String
    public let hue: Int
}

/// A label with its colour.
public struct TaskLabelRef: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let hue: Int
}

/// The slice Build is on, of the plan's steps ("3 of 5").
public struct BuildPhase: Decodable, Equatable, Sendable {
    public let n: Int
    public let of: Int
    public let name: String
}

/// What a running stage does now, in one line ("Rebasing onto main"), and since when.
public struct TaskActivity: Decodable, Equatable, Sendable {
    public let label: String
    public let at: String
}

/// What a Ship watch waits for: `ready` when the PR is ready and a person merges it, else the blockers in the machine's words.
public struct ShipWait: Decodable, Equatable, Sendable {
    public let ready: Bool
    public let why: String
    public let at: String
}

/// The latest Evidence Pack's media, and whether a person rated that very pack (the card's tick).
public struct EvidenceSummary: Decodable, Equatable, Sendable {
    public let count: Int
    public let seen: Bool
}

/// One of the latest pack's first media, as the card draws it; its bytes are the machine's (`href`), read with Luna's token.
public struct EvidenceThumb: Decodable, Equatable, Sendable, Hashable {
    public enum Kind: String, LenientEnum { case cover, screenshot, video, unknown }
    /// "/tasks/{id}/evidence/{sha}/{index}".
    public let href: String
    public let kind: Kind
    public let label: String

    public init(href: String, kind: Kind, label: String) { (self.href, self.kind, self.label) = (href, kind, label) }
    enum CodingKeys: String, CodingKey { case href, kind, label }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        href = try c.decode(String.self, forKey: .href)
        kind = c.lenient(.kind) ?? .unknown
        label = c.lenient(.label) ?? ""
    }

    /// The route its href names, only when it is a pack's media of a task: no other path is read through it.
    public var path: MachinePath? {
        let parts = href.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard parts.count == 5, parts[0] == "tasks", parts[2] == "evidence", Int(parts[4]) != nil else { return nil }
        let path = MachinePath(parts)
        return path.isUsable ? path : nil
    }
}

extension MachineClient {
    /// A card's thumbnail: the bytes of a pack's media, by the href the list gave.
    public func thumbnail(_ thumb: EvidenceThumb) async throws -> Data {
        guard let path = thumb.path else { throw MachineError.unsendable }
        return try await bytes(path).0
    }
}

/// A pull request: what the detail holds locally (`state` when the machine last knew it), or, from
/// `GET /tasks/{id}/pr`, its live facts too. A fact the machine didn't read is nil.
public struct TaskPr: Decodable, Equatable, Sendable {
    public enum State: String, LenientEnum { case open, merged, closed, unknown }
    public enum ReviewDecision: String, LenientEnum { case approved, changesRequested = "changes_requested", reviewRequired = "review_required", none, unknown }
    public enum Mergeable: String, LenientEnum { case mergeable, conflicting, unknown }
    public struct Checks: Decodable, Equatable, Sendable {
        public enum State: String, LenientEnum { case pending, passing, failing, none, unknown }
        public let state: State
        public let passed: Int
        public let total: Int
        public let failed: [String]

        public init(state: State, passed: Int, total: Int, failed: [String]) { (self.state, self.passed, self.total, self.failed) = (state, passed, total, failed) }
        enum CodingKeys: String, CodingKey { case state, passed, total, failed }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            state = c.lenient(.state) ?? .unknown
            passed = c.lenient(.passed) ?? 0
            total = c.lenient(.total) ?? 0
            failed = c.list(.failed)
        }
    }

    /// "owner/name".
    public let repo: String
    public let number: Int
    public let url: String
    public let state: State?
    public let draft: Bool?
    public let headRef: String?
    public let baseRef: String?
    public let checks: Checks?
    public let reviewDecision: ReviewDecision?
    public let mergeable: Mergeable?
    public let unresolvedThreads: Int?
    public let autoMerge: Bool?
    public let fixRounds: Int?

    enum CodingKeys: String, CodingKey { case repo, number, url, state, draft, headRef, baseRef, checks, reviewDecision, mergeable, unresolvedThreads, autoMerge, fixRounds }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        repo = try c.decode(String.self, forKey: .repo)
        number = try c.decode(Int.self, forKey: .number)
        url = try c.decode(String.self, forKey: .url)
        state = c.lenient(.state)
        draft = c.lenient(.draft)
        headRef = c.lenient(.headRef)
        baseRef = c.lenient(.baseRef)
        checks = c.lenient(.checks)
        reviewDecision = c.lenient(.reviewDecision)
        mergeable = c.lenient(.mergeable)
        unresolvedThreads = c.lenient(.unresolvedThreads)
        autoMerge = c.lenient(.autoMerge)
        fixRounds = c.lenient(.fixRounds)
    }
}

/// Something a read could not do, in the machine's words (`pr_unreadable`, `pr_stale`).
public struct TaskProblem: Decodable, Equatable, Sendable {
    public let code: String
    public let message: String
    public init(code: String, message: String) { (self.code, self.message) = (code, message) }
}

/// `GET /tasks/{id}/pr`: the live facts of the task's pull request, when they were read, and what went wrong.
public struct TaskPrRead: Decodable, Equatable, Sendable {
    public let pr: TaskPr?
    public let at: String?
    public let problems: [TaskProblem]

    enum CodingKeys: String, CodingKey { case pr, at, problems }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pr = c.lenient(.pr)
        at = c.lenient(.at)
        problems = c.list(.problems)
    }
}

/// The latest plan gate, typed (`TaskDetail.plan`).
public struct TaskPlan: Decodable, Equatable, Sendable {
    public enum State: String, LenientEnum { case waiting, approved, sentBack = "sent_back", unknown }
    public struct Step: Decodable, Equatable, Sendable {
        public let description: String
        public let files: [String]
        public let doneWhen: [String]
        public let estLoc: Int?

        enum CodingKeys: String, CodingKey { case description, files, doneWhen = "done_when", estLoc = "est_loc" }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            description = try c.decode(String.self, forKey: .description)
            files = c.list(.files)
            doneWhen = c.list(.doneWhen)
            estLoc = c.lenient(.estLoc)
        }
    }
    public struct Risk: Decodable, Equatable, Sendable {
        public let level: String
        public let scores: [String: Double]
        enum CodingKeys: String, CodingKey { case level, scores }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            level = try c.decode(String.self, forKey: .level)
            scores = c.lenient(.scores) ?? [:]
        }
    }

    public let brief: String?
    public let assumptions: [String]
    public let steps: [Step]
    public let rollback: String?
    public let risk: Risk?
    public let lane: String?
    /// "v2" is a plan revised once.
    public let version: Int
    public let flags: [String]
    public let approvers: WireValue?
    public let council: WireValue?
    public let state: State
    /// The people's comments the plan could read when it was written, and the ones added since: information only.
    public let commentsSeen: Int
    public let commentsSince: Int

    enum CodingKeys: String, CodingKey { case brief, assumptions, steps, rollback, risk, lane, version, flags, approvers, council, state, commentsSeen, commentsSince }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        steps = try c.decode(Lossy<Step>.self, forKey: .steps).elements
        state = try c.decode(State.self, forKey: .state)
        brief = c.lenient(.brief)
        assumptions = c.list(.assumptions)
        rollback = c.lenient(.rollback)
        risk = c.lenient(.risk)
        lane = c.lenient(.lane)
        version = c.lenient(.version) ?? 1
        flags = c.list(.flags)
        approvers = c.lenient(.approvers)
        council = c.lenient(.council)
        commentsSeen = c.lenient(.commentsSeen) ?? 0
        commentsSince = c.lenient(.commentsSince) ?? 0
    }
}

/// The plan's cases with their verdicts, the coverage and the mutation score (`TaskDetail.tests`).
public struct TaskTests: Decodable, Equatable, Sendable {
    public enum Verdict: String, LenientEnum { case pass, fail, pending, unknown }
    public struct Case: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let criterion: String?
        public let type: String?
        public let layer: String?
        public let verdict: Verdict
        /// The stage whose run gave the verdict.
        public let ranIn: String?
        public let artifacts: [String]

        enum CodingKeys: String, CodingKey { case id, title, criterion, type, layer, verdict, ranIn, artifacts }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            title = try c.decode(String.self, forKey: .title)
            id = c.lenient(.id) ?? title
            criterion = c.lenient(.criterion)
            type = c.lenient(.type)
            layer = c.lenient(.layer)
            verdict = c.lenient(.verdict) ?? .pending
            ranIn = c.lenient(.ranIn)
            artifacts = c.list(.artifacts)
        }
    }
    public struct Totals: Decodable, Equatable, Sendable {
        public let passed: Int
        public let failed: Int
        public let pending: Int
        public init(passed: Int, failed: Int, pending: Int) { (self.passed, self.failed, self.pending) = (passed, failed, pending) }
    }
    public struct Coverage: Decodable, Equatable, Sendable {
        public struct File: Decodable, Equatable, Sendable { public let path: String; public let added: Int; public let covered: Int }
        public let added: Int
        public let covered: Int
        public let files: [File]
        enum CodingKeys: String, CodingKey { case added, covered, files }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            added = try c.decode(Int.self, forKey: .added)
            covered = try c.decode(Int.self, forKey: .covered)
            files = c.list(.files)
        }
    }
    public struct Mutation: Decodable, Equatable, Sendable { public let score: Double; public let min: Double? }

    public let cases: [Case]
    public let totals: Totals
    public let coverage: Coverage?
    public let mutation: Mutation?

    enum CodingKeys: String, CodingKey { case cases, totals, coverage, mutation }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        cases = c.list(.cases)
        totals = c.lenient(.totals) ?? Totals(passed: cases.count { $0.verdict == .pass }, failed: cases.count { $0.verdict == .fail }, pending: cases.count { $0.verdict == .pending })
        coverage = c.lenient(.coverage)
        mutation = c.lenient(.mutation)
    }
}

/// One acceptance criterion and where it stands ("3 of 4", "passed in Verify").
public struct CriterionStatus: Decodable, Equatable, Sendable {
    public let text: String
    public let planned: Bool
    /// How many cases stand for it.
    public let cases: Int
    public let verdict: TaskTests.Verdict
    public let passedIn: String?

    enum CodingKeys: String, CodingKey { case text, planned, cases, verdict, passedIn }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        text = try c.decode(String.self, forKey: .text)
        planned = c.lenient(.planned) ?? false
        cases = c.lenient(.cases) ?? 0
        verdict = c.lenient(.verdict) ?? .pending
        passedIn = c.lenient(.passedIn)
    }
}

/// A question a stage asked, open or answered.
public struct TaskQuestion: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let text: String
    public let options: [String]
    public let answer: String?
    public let answeredBy: String?
    public let at: String?
    public let open: Bool

    enum CodingKeys: String, CodingKey { case id, text, options, answer, answeredBy, at, open }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        text = try c.decode(String.self, forKey: .text)
        options = c.list(.options)
        answer = c.lenient(.answer)
        answeredBy = c.lenient(.answeredBy)
        at = c.lenient(.at)
        open = c.lenient(.open) ?? (answer == nil)
    }
}

/// What ran a pack of stages for the task: the engine it was given, the one it ran on, and the cost.
public struct TaskEngineUse: Decodable, Equatable, Sendable, Identifiable {
    public let pack: String
    public let stage: String
    /// The task's own override.
    public let chosen: String?
    public let defaultEngine: String?
    public let ranOn: String?
    public let modelId: String?
    public let effort: String?
    public let runs: Int
    public let costUsd: Double
    public let turns: Int
    public var id: String { pack }

    enum CodingKeys: String, CodingKey { case pack, stage, chosen, defaultEngine = "default", ranOn, modelId, effort, runs, costUsd, turns }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        pack = try c.decode(String.self, forKey: .pack)
        stage = c.lenient(.stage) ?? ""
        chosen = c.lenient(.chosen)
        defaultEngine = c.lenient(.defaultEngine)
        ranOn = c.lenient(.ranOn)
        modelId = c.lenient(.modelId)
        effort = c.lenient(.effort)
        runs = c.lenient(.runs) ?? 0
        costUsd = c.lenient(.costUsd) ?? 0
        turns = c.lenient(.turns) ?? 0
    }
}
