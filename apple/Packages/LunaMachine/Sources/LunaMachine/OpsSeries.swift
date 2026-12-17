import Foundation

/// The factory's numbers one day at a time (`GET /metrics/series`): what the Floor's tiles and charts draw.
/// A machine without the route answers 404; the Floor then keeps its totals and says there is no history.
public struct OpsSeries: Decodable, Equatable, Sendable {
    public struct RepoPart: Decodable, Equatable, Sendable {
        public let repo: OpsRepo?
        public let closed: Int
        public let costUsd: Double
        enum CodingKeys: String, CodingKey { case repo, closed, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            repo = c.lenient(.repo)
            closed = c.lenient(.closed) ?? 0
            costUsd = c.lenient(.costUsd) ?? 0
        }
    }
    public struct EnginePart: Decodable, Equatable, Sendable {
        public let engine: String?
        public let stageRuns: Int
        public let costUsd: Double
        enum CodingKeys: String, CodingKey { case engine, stageRuns, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            engine = c.lenient(.engine)
            stageRuns = c.lenient(.stageRuns) ?? 0
            costUsd = c.lenient(.costUsd) ?? 0
        }
    }
    public struct Day: Decodable, Equatable, Sendable, Identifiable {
        /// "2026-12-15", a UTC day.
        public let day: String
        public let closed, waitingOnYou, escalated: Int
        public let firstPassRate: Double?
        public let costUsd: Double
        public let byRepo: [RepoPart]
        public let byEngine: [EnginePart]
        public var id: String { day }
        enum CodingKeys: String, CodingKey { case day, closed, waitingOnYou, escalated, firstPassRate, costUsd, byRepo, byEngine }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            day = try c.decode(String.self, forKey: .day)
            closed = c.lenient(.closed) ?? 0
            waitingOnYou = c.lenient(.waitingOnYou) ?? 0
            escalated = c.lenient(.escalated) ?? 0
            firstPassRate = c.lenient(.firstPassRate)
            costUsd = c.lenient(.costUsd) ?? 0
            byRepo = c.list(.byRepo)
            byEngine = c.list(.byEngine)
        }
        public var date: Date? { OpsSeries.date(day) }
    }
    /// Stage runs started in one weekday and hour (UTC). `weekday` 0 is Monday.
    public struct Hour: Decodable, Equatable, Sendable {
        public let weekday, hour, runs: Int
        enum CodingKeys: String, CodingKey { case weekday, hour, runs }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            weekday = c.lenient(.weekday) ?? 0
            hour = c.lenient(.hour) ?? 0
            runs = c.lenient(.runs) ?? 0
        }
    }

    public let days: [Day]
    public let hours: [Hour]

    enum CodingKeys: String, CodingKey { case days, hours }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        days = c.list(.days)
        hours = c.list(.hours)
    }
    public init(days: [Day], hours: [Hour] = []) { (self.days, self.hours) = (days, hours) }

    /// A UTC day as a date; nil when the machine sent something else.
    public static func date(_ day: String) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The last `range` days and the `range` days before them, for a tile's change. The series is read for twice the range.
    public func compare(range: Int) -> Comparison {
        let sorted = days.sorted { $0.day < $1.day }
        let current = Array(sorted.suffix(range))
        let previous = Array(sorted.dropLast(current.count).suffix(range))
        return Comparison(current: current, previous: previous)
    }

    public struct Comparison: Equatable, Sendable {
        public let current, previous: [Day]

        public var closed: Double { Double(current.reduce(0) { $0 + $1.closed }) }
        public var waitingOnYou: Double { Double(current.reduce(0) { $0 + $1.waitingOnYou }) }
        public var escalated: Double { Double(current.reduce(0) { $0 + $1.escalated }) }
        public var cost: Double { current.reduce(0) { $0 + $1.costUsd } }

        /// What each tile's sparkline draws: one value a day, oldest first.
        public func values(_ pick: (Day) -> Double) -> [Double] { current.map(pick) }

        /// The change against the period before, in percent; nil when there was nothing before to compare to.
        public func change(_ pick: (Day) -> Double) -> Double? {
            let before = previous.reduce(0) { $0 + pick($1) }
            guard before > 0, !previous.isEmpty else { return nil }
            let now = current.reduce(0) { $0 + pick($1) }
            return ((now - before) / before * 100).rounded()
        }

        /// No closed, escalated or paid work in the window: the Floor says so, in place of empty charts.
        public var isEmpty: Bool { current.allSatisfy { $0.closed == 0 && $0.escalated == 0 && $0.waitingOnYou == 0 && $0.costUsd == 0 } }
    }
}

/// `GET /runs/recent`: the last runs, newest last, for a strip of marks.
public struct OpsRecentRuns: Decodable, Equatable, Sendable {
    public enum Outcome: String, LenientEnum, CaseIterable { case passed, needsYou = "needs_you", failed, unknown }
    public struct Run: Decodable, Equatable, Sendable, Identifiable {
        public let id: String
        public let taskId: String?
        public let repo: OpsRepo?
        public let stage: String
        public let outcome: Outcome
        public let startedAt: String?
        public let durationMs: Double?
        public let costUsd: Double?
        enum CodingKeys: String, CodingKey { case id, taskId, repo, stage, outcome, startedAt, durationMs, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(String.self, forKey: .id)
            taskId = c.lenient(.taskId)
            repo = c.lenient(.repo)
            stage = OpsText.line(c.lenient(.stage) ?? "")
            outcome = c.lenient(.outcome) ?? .unknown
            startedAt = c.lenient(.startedAt)
            durationMs = c.lenient(.durationMs)
            costUsd = c.lenient(.costUsd)
        }
    }
    public let runs: [Run]
    enum CodingKeys: String, CodingKey { case runs }
    public init(from decoder: Decoder) throws { runs = try decoder.container(keyedBy: CodingKeys.self).list(.runs) }
    public init(runs: [Run]) { self.runs = runs }
}

/// What `GET /repos` adds for a repository's card: its status, its queue, its last runs and its week.
public struct RepoActivity: Decodable, Equatable, Sendable {
    public enum Status: String, LenientEnum, CaseIterable { case needsYou = "needs_you", failing, ready, idle, unknown }
    public struct Week: Decodable, Equatable, Sendable {
        public let runs: Int
        public let firstPassRate, escalationRate: Double?
        public let costUsd: Double
        enum CodingKeys: String, CodingKey { case runs, firstPassRate, escalationRate, costUsd }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            runs = c.lenient(.runs) ?? 0
            firstPassRate = c.lenient(.firstPassRate)
            escalationRate = c.lenient(.escalationRate)
            costUsd = c.lenient(.costUsd) ?? 0
        }
    }
    public let status: Status
    public let queued: Int
    /// The last 24 runs, oldest first.
    public let recent: [OpsRecentRuns.Outcome]
    public let week: Week

    enum CodingKeys: String, CodingKey { case status, queued, recent, week }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        status = c.lenient(.status) ?? .unknown
        queued = c.lenient(.queued) ?? 0
        recent = c.list(.recent)
        week = try c.decode(Week.self, forKey: .week)
    }
    public init(status: Status, queued: Int = 0, recent: [OpsRecentRuns.Outcome] = [], week: Week) {
        (self.status, self.queued, self.recent, self.week) = (status, queued, recent, week)
    }
}

extension RepoActivity.Week {
    public init(runs: Int, firstPassRate: Double? = nil, escalationRate: Double? = nil, costUsd: Double = 0) {
        (self.runs, self.firstPassRate, self.escalationRate, self.costUsd) = (runs, firstPassRate, escalationRate, costUsd)
    }
}

/// `GET /economy/series`: what the economy saved and how its facts bore out, a day at a time.
public struct OpsEconomySeries: Decodable, Equatable, Sendable {
    public struct Day: Decodable, Equatable, Sendable, Identifiable {
        public let day: String
        /// Nil when the machine has no honest figure for it; never drawn as zero.
        public let tokensSaved: Double?
        /// Nil when the machine doesn't date its facts' confirmations; never drawn as zero.
        public let confirmed, contradicted: Int?
        /// Effective tokens of the day's stages and of the overhead around them; nil from a machine that doesn't count them.
        public let execTokens, overheadTokens: Double?
        public var id: String { day }
        enum CodingKeys: String, CodingKey { case day, tokensSaved, confirmed, contradicted, execTokens, overheadTokens }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            day = try c.decode(String.self, forKey: .day)
            tokensSaved = c.lenient(.tokensSaved)
            confirmed = c.lenient(.confirmed)
            contradicted = c.lenient(.contradicted)
            execTokens = c.lenient(.execTokens)
            overheadTokens = c.lenient(.overheadTokens)
        }
        public var date: Date? { OpsSeries.date(day) }
    }
    public let days: [Day]
    enum CodingKeys: String, CodingKey { case days }
    public init(from decoder: Decoder) throws { days = try decoder.container(keyedBy: CodingKeys.self).list(.days) }
    public var hasTokens: Bool { days.contains { $0.tokensSaved != nil } }
}

extension MachineClient {
    /// `since`: "14d" or "60d", twice the range shown, so each tile can say how it changed.
    public func metricsSeries(since: String, repo: MetricsRepo = .every) async throws -> OpsSeries {
        var query = ["since": since]
        switch repo {
        case .every: break
        case .none: query["repo"] = ""
        case .one(let repo): query["repo"] = repo.raw
        }
        return try await send("GET", MachinePath("metrics", "series"), query: query)
    }

    public func recentRuns(limit: Int = 30, repo: MetricsRepo = .every) async throws -> OpsRecentRuns {
        var query = ["limit": String(limit)]
        if case .one(let repo) = repo { query["repo"] = repo.raw }
        return try await send("GET", MachinePath("runs", "recent"), query: query)
    }

    public func economySeries(repo: OpsRepo, since: String) async throws -> OpsEconomySeries {
        try await send("GET", MachinePath("economy", "series"), query: ["repo": repo.raw, "since": since])
    }
}
