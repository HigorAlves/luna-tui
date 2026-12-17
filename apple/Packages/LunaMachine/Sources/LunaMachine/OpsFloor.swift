import Foundation

/// The factory's numbers over a window (`GET /metrics`). What a machine doesn't send reads as none.
public struct OpsMetrics: Decodable, Equatable, Sendable {
    public struct Stats: Decodable, Equatable, Sendable {
        public let median, p90: Double?
        enum CodingKeys: String, CodingKey { case median, p90 }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            median = c.lenient(.median)
            p90 = c.lenient(.p90)
        }
        init() { (median, p90) = (nil, nil) }
    }
    public struct Counts: Decodable, Equatable, Sendable {
        public let created, closed, open, waitingOnYou, running, queued: Int
        enum CodingKeys: String, CodingKey { case created, closed, open, waitingOnYou, running, queued }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            func n(_ key: CodingKeys) -> Int { c.lenient(Int.self, key) ?? 0 }
            (created, closed, open) = (n(.created), n(.closed), n(.open))
            (waitingOnYou, running, queued) = (n(.waitingOnYou), n(.running), n(.queued))
        }
    }
    public struct ByRepo: Decodable, Equatable, Sendable {
        /// Nil: the tickets with none.
        public let repo: OpsRepo?
        public let tasks: Counts
        public let escalationRate, firstPassVerifying: Double?
        public let costUsd: Double
        enum CodingKeys: String, CodingKey { case repo, tasks, escalationRate, firstPassVerifying, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            repo = c.lenient(.repo)
            tasks = try c.decode(Counts.self, forKey: .tasks)
            escalationRate = c.lenient(.escalationRate)
            firstPassVerifying = c.lenient(.firstPassVerifying)
            costUsd = c.lenient(.costUsd) ?? 0
        }
    }
    public struct ByEngine: Decodable, Equatable, Sendable {
        public let engine: String?
        public let stageRuns, escalations, rateLimited: Int
        public let firstPassRate, meanTurns: Double?
        public let costUsd: Double
        enum CodingKeys: String, CodingKey { case engine, stageRuns, firstPassRate, escalations, rateLimited, meanTurns, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            engine = c.lenient(.engine)
            stageRuns = c.lenient(.stageRuns) ?? 0
            escalations = c.lenient(.escalations) ?? 0
            rateLimited = c.lenient(.rateLimited) ?? 0
            firstPassRate = c.lenient(.firstPassRate)
            meanTurns = c.lenient(.meanTurns)
            costUsd = c.lenient(.costUsd) ?? 0
        }
    }
    public struct Stage: Equatable, Sendable, Identifiable {
        public let name: String
        public let runs: Int?
        public let median, p90, costUsd: Double?
        public var id: String { name }
    }

    public let since: String
    public let tasks: Counts?
    public let byRepo: [ByRepo]?
    /// Nil from a machine that doesn't report engines.
    public let byEngine: [ByEngine]?
    public let cycle: Stats
    public let stages: [Stage]
    public let gatesAnswered: Int
    public let gatesWithinSla: Double?
    public let gateWaits: [String: Stats]
    public let firstPass: [String: Double]
    public let escalationRate: Double?
    /// "2× over budget".
    public let reasons: [String]
    public let retries: Stats
    public let costUsd: Double
    public let costPerTask: Stats
    public let queueDepth: Int
    public let utilisation: Double?
    /// Nil from a machine that doesn't send one.
    public let scoreboard: OpsScoreboard?

    public var closed: Int { tasks?.closed ?? 0 }
    public var open: Int { tasks?.open ?? 0 }
    public var waitingOnYou: Int { tasks?.waitingOnYou ?? 0 }

    private struct Cycle: Decodable {
        struct Per: Decodable { let median, p90: Double?; let runs: Int? }
        let task: Stats?
        let perStage: [String: Per]?
        enum CodingKeys: String, CodingKey { case task, perStage }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            task = c.lenient(.task)
            perStage = c.lenient(.perStage)
        }
    }
    private struct Gates: Decodable { let withinSla: Double?; let answered: Int?; let waitMs: [String: Stats]? }
    private struct Escalations: Decodable {
        struct Reason: Decodable { let reason: String; let count: Int }
        let rate: Double?
        let topReasons: [Reason]?
    }
    private struct Retries: Decodable { let perTask: Stats? }
    private struct Cost: Decodable { let totalUsd: Double?; let perTaskUsd: Stats?; let byStage: [String: Double]? }
    private struct Queue: Decodable { let depth: Int?; let utilisation: Double? }

    enum CodingKeys: String, CodingKey { case since, tasks, byRepo, byEngine, cycleTimeMs, gates, firstPassRate, escalations, retries, cost, queue, scoreboard }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        since = try c.decode(String.self, forKey: .since)
        tasks = c.lenient(.tasks)
        byRepo = c.lenient(Lossy<ByRepo>.self, .byRepo)?.elements
        byEngine = c.lenient(Lossy<ByEngine>.self, .byEngine)?.elements
        let times: Cycle? = c.lenient(.cycleTimeMs), gates: Gates? = c.lenient(.gates), cost: Cost? = c.lenient(.cost)
        cycle = times?.task ?? Stats()
        let per = times?.perStage ?? [:], spent = cost?.byStage ?? [:]
        stages = Set(per.keys).union(spent.keys).sorted().map { Stage(name: OpsText.line($0, max: 60), runs: per[$0]?.runs, median: per[$0]?.median, p90: per[$0]?.p90, costUsd: spent[$0]) }
        gatesAnswered = gates?.answered ?? 0
        gatesWithinSla = gates?.withinSla
        gateWaits = gates?.waitMs ?? [:]
        let first: [String: Double?] = c.lenient(.firstPassRate) ?? [:]
        firstPass = first.compactMapValues { $0 }
        let escalated: Escalations? = c.lenient(.escalations)
        escalationRate = escalated?.rate
        reasons = (escalated?.topReasons ?? []).prefix(3).map { "\($0.count)× \(OpsText.line($0.reason, max: 120))" }
        retries = c.lenient(Retries.self, .retries)?.perTask ?? Stats()
        costUsd = cost?.totalUsd ?? 0
        costPerTask = cost?.perTaskUsd ?? Stats()
        let queue: Queue? = c.lenient(.queue)
        queueDepth = queue?.depth ?? 0
        utilisation = queue?.utilisation
        scoreboard = c.lenient(.scoreboard)
    }

    // MARK: The table

    public struct TableRow: Equatable, Sendable, Identifiable {
        public let label, week, month: String
        public var id: String { label }
        public init(label: String, week: String, month: String) { (self.label, self.week, self.month) = (label, week, month) }
    }

    /// 7 days and 30 side by side; a window that isn't read is "–".
    public static func table(week: OpsMetrics?, month: OpsMetrics?) -> [TableRow] {
        func row(_ label: String, _ pick: (OpsMetrics) -> String) -> TableRow {
            TableRow(label: label, week: week.map(pick) ?? OpsNumbers.none, month: month.map(pick) ?? OpsNumbers.none)
        }
        let d = OpsNumbers.duration, p = OpsNumbers.percent
        let waits = Set((week?.gateWaits.keys).map(Array.init) ?? []).union((month?.gateWaits.keys).map(Array.init) ?? []).sorted()
        let why = [week, month].contains { $0?.reasons.isEmpty == false }
            ? [row("Why they escalated") { $0.reasons.isEmpty ? OpsNumbers.none : $0.reasons.joined(separator: "\n") }] : []
        let top = [
            row("Tickets closed") { "\($0.closed)" },
            row("Created") { "\($0.tasks?.created ?? 0)" },
            row("Needs you · running · queued") { "\($0.waitingOnYou) · \($0.tasks?.running ?? 0) · \($0.tasks?.queued ?? 0)" },
            row("Cycle time, median / p90") { "\(d($0.cycle.median)) / \(d($0.cycle.p90))" },
            row("Gates answered · in time") { "\($0.gatesAnswered) · \(p($0.gatesWithinSla))" },
        ]
        let gates = waits.map { state in
            row("\(OpsText.words(state.replacingOccurrences(of: "awaiting_", with: ""))) gate, median wait") { d($0.gateWaits[state]?.median) }
        }
        let rest = [
            row("First pass in Verify") { p($0.firstPass["verifying"]) },
            row("First pass in CI") { p($0.firstPass["ci_watch"]) },
            row("First pass in Build") { p($0.firstPass["implementing"]) },
            row("Escalated") { p($0.escalationRate) },
        ]
        let last = [
            row("Retries per ticket, median / p90") { "\(OpsNumbers.count($0.retries.median)) / \(OpsNumbers.count($0.retries.p90))" },
            row("Cost per ticket, median") { OpsNumbers.dollars($0.costPerTask.median) },
            row("Queue depth · use") { "\($0.queueDepth) · \(p($0.utilisation))" },
        ]
        return top + gates + rest + why + last
    }
}

/// The stage pool: how many slots, how many in use, whether it takes new work.
public struct OpsPool: Decodable, Equatable, Sendable {
    /// A credential whose usage window a stage hit: its queued work waits.
    public struct Latch: Decodable, Equatable, Sendable {
        public let owner: String
        public let until: String
    }
    public let max, active: Int
    public let draining: Bool
    public let latched: [Latch]

    enum CodingKeys: String, CodingKey { case max, active, draining, latched }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        max = try c.decode(Int.self, forKey: .max)
        active = try c.decode(Int.self, forKey: .active)
        draining = c.lenient(.draining) ?? false
        latched = c.list(.latched)
    }

    public var line: String { "\(active) of \(OpsText.count(max, "slot")) in use" + (draining ? " · taking no new work" : "") }
}

/// What `/health` says beside what the connection keeps: the pool and its policy keys.
public struct OpsHealth: Decodable, Equatable, Sendable {
    public let ok: Bool
    public let problems: [String]
    public let pool: OpsPool?
    /// Policy keys that are set and do nothing.
    public let notInForce: [String]

    enum CodingKeys: String, CodingKey { case ok, problems, slots, notInForce }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = try c.decode(Bool.self, forKey: .ok)
        problems = c.list(String.self, .problems).map { OpsText.line($0) }
        pool = c.lenient(.slots)
        notInForce = c.list(String.self, .notInForce).map { OpsText.line($0, max: 60) }
    }
}

public struct OpsEngine: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let auth: String?
    /// The machine has the credential it needs; else what is missing.
    public let available: Bool
    public let reason: String?
    public let spentThisMonthUsd, budgetUsd: Double?

    enum CodingKeys: String, CodingKey { case id, auth, available, reason, spentThisMonthUsd, budgetUsd }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = OpsText.line(try c.decode(String.self, forKey: .id), max: 60)
        auth = c.lenient(.auth)
        available = c.lenient(.available) ?? false
        reason = c.lenient(String.self, .reason).map { OpsText.line($0, max: 160) }
        spentThisMonthUsd = c.lenient(.spentThisMonthUsd)
        budgetUsd = c.lenient(.budgetUsd)
    }
}

/// An engine on the Floor: its runs over 7 days, its month against its cap.
public struct OpsEngineRow: Equatable, Sendable, Identifiable {
    public let name: String
    public let runs: OpsMetrics.ByEngine?
    /// "$16.00 of $20.00", "$3.10, no cap"; nil when the machine doesn't say.
    public let month: String?
    /// The cap's share; nil without one.
    public let fraction: Double?
    public let atCap: Bool
    /// Why it can't run, in the machine's words.
    public let off: String?
    public var id: String { name }

    /// The ones that ran, in the machine's order, then each other one.
    public static func rows(_ ran: [OpsMetrics.ByEngine]?, _ engines: [OpsEngine]) -> [OpsEngineRow] {
        let ran = ran ?? [], known = Dictionary(engines.map { ($0.id, $0) }) { a, _ in a }
        func row(_ name: String, _ runs: OpsMetrics.ByEngine?, _ e: OpsEngine?) -> OpsEngineRow {
            let spent = e?.spentThisMonthUsd, cap = e?.budgetUsd
            return OpsEngineRow(name: name, runs: runs,
                                month: spent.map { OpsNumbers.dollars($0) + (cap.map { " of \(OpsNumbers.dollars($0))" } ?? ", no cap") },
                                fraction: cap.flatMap { cap in spent.map { cap > 0 ? $0 / cap : 1 } }, atCap: cap.flatMap { cap in spent.map { $0 >= cap } } ?? false,
                                off: e.flatMap { $0.available ? nil : $0.reason ?? "no credential for it" })
        }
        return ran.map { row($0.engine.map { OpsText.line($0, max: 60) } ?? "No engine", $0, $0.engine.flatMap { known[$0] }) }
            + engines.filter { e in !ran.contains { $0.engine == e.id } }.map { row($0.id, nil, $0) }
    }
}

/// A repository on the Floor: one with numbers, or one the machine only knows.
public struct OpsFloorRepo: Equatable, Sendable, Identifiable {
    public let repo: OpsRepo?
    public let metrics: OpsMetrics.ByRepo?
    public let health: RepoHealth?
    public var id: String { repo?.raw ?? "" }
    public var name: String { repo?.label ?? "No repository" }
    /// What waits on you there.
    public var waits: String? { health?.pending.map { $0.isBase ? "base image waits for you" : $0.changed ? "Dockerfile changed since you approved" : "Dockerfile waits for you" } }

    public static func rows(_ metrics: [OpsMetrics.ByRepo], _ health: [RepoHealth]) -> [OpsFloorRepo] {
        metrics.map { m in OpsFloorRepo(repo: m.repo, metrics: m, health: health.first { $0.repo == m.repo }) }
            + health.filter { h in !metrics.contains { $0.repo == h.repo } }.map { OpsFloorRepo(repo: $0.repo, metrics: nil, health: $0) }
    }

    /// ⇥ goes round: every repository (nil), then each.
    public static func step(_ rows: [OpsFloorRepo], from id: String?, by: Int) -> String? {
        let stops: [String?] = [nil] + rows.map(\.id)
        let at = stops.firstIndex(of: id) ?? 0
        return stops[(at + by + stops.count) % stops.count]
    }
}

extension MachineClient {
    public enum MetricsRepo: Equatable, Sendable { case every, none, one(OpsRepo) }

    /// `since`: "7d" or "30d"; `groupBy`: "repo" or "engine".
    public func metrics(since: String, repo: MetricsRepo = .every, groupBy: String? = nil) async throws -> OpsMetrics {
        var query = ["since": since]
        switch repo {
        case .every: break
        case .none: query["repo"] = ""
        case .one(let repo): query["repo"] = repo.raw
        }
        if let groupBy { query["groupBy"] = groupBy }
        return try await send("GET", MachinePath("metrics"), query: query)
    }
    public func opsHealth() async throws -> OpsHealth { try await send("GET", MachinePath("health"), accept: [200, 503]) }
    public func opsEngines() async throws -> [OpsEngine] {
        let list: Lossy<OpsEngine> = try await send("GET", OpsPaths.engines)
        return list.elements
    }
    /// Running stages finish; the queue waits.
    public func drain() async throws -> OpsPool { try await send("POST", OpsPaths.drain, body: [String: String]()) }
    public func resumeWork() async throws -> OpsPool { try await send("POST", MachinePath("resume"), body: [String: String]()) }
    public func setSlots(_ max: Int) async throws -> OpsPool { try await send("PATCH", OpsPaths.slots, body: ["max": max]) }
}
