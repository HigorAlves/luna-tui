#if !APPSTORE
import Foundation
import LunaMachine

/// Pure: what the Floor's newer charts and cards draw, from the range's numbers, the daily series and the last runs.
enum FloorCharts {
    // MARK: Names

    /// The pipeline's stages in the order a ticket meets them, by the board's words.
    static let stageOrder: [(state: String, label: String)] = [
        ("triage", "Triage"), ("setup", "Setup"), ("planning", "Plan"), ("test_design", "Test design"), ("implementing", "Build"),
        ("verifying", "Verify"), ("e2e", "E2E"), ("reviewing", "Review"), ("ci_watch", "CI"), ("evidence", "Evidence"),
        ("delivering", "Deliver"), ("shipping", "Ship"), ("awaiting_ship", "Ship watch"), ("reviewing_memory", "Memory review"),
    ]

    static func stageName(_ state: String) -> String {
        stageOrder.first { $0.state == state }?.label ?? OpsText.words(state)
    }

    private static func rank(_ state: String) -> Int { stageOrder.firstIndex { $0.state == state } ?? stageOrder.count }

    // MARK: Spreads

    /// A median and its p90, for a range bar.
    struct Spread: Identifiable, Equatable {
        let id: String
        let label: String
        let median: Double
        var p90: Double?
        var runs: Int?
        var costUsd: Double?
    }

    /// Each stage's time, the pipeline's order; a stage with no median has nothing to draw.
    static func stages(_ m: OpsMetrics?) -> [Spread] {
        (m?.stages ?? []).compactMap { s in
            s.median.map { Spread(id: s.name, label: stageName(s.name), median: $0, p90: s.p90, runs: s.runs, costUsd: s.costUsd) }
        }
        .sorted { (rank($0.id), $0.id) < (rank($1.id), $1.id) }
    }

    /// Each gate's wait for you, the longest first.
    static func gates(_ m: OpsMetrics?) -> [Spread] {
        (m?.gateWaits ?? [:]).compactMap { key, stats in
            stats.median.map { Spread(id: key, label: OpsText.words(key.replacingOccurrences(of: "awaiting_", with: "")), median: $0, p90: stats.p90) }
        }
        .sorted { ($1.median, $0.id) < ($0.median, $1.id) }
    }

    // MARK: First pass

    struct Rate: Identifiable, Equatable {
        let id: String
        let label: String
        let value: Double
    }

    /// The share of runs that passed the first time, each stage the pipeline's order.
    static func firstPass(_ m: OpsMetrics?) -> [Rate] {
        (m?.firstPass ?? [:]).map { Rate(id: $0.key, label: stageName($0.key), value: $0.value) }
            .sorted { (rank($0.id), $0.id) < (rank($1.id), $1.id) }
    }

    // MARK: Why they escalated

    struct Reason: Identifiable, Equatable {
        let count: Int
        let text: String
        var id: String { text }
    }

    /// "3× the image could not be built" as its count and its words; the machine's text may carry HTML's escapes.
    static func reasons(_ lines: [String]) -> [Reason] {
        lines.map { line in
            let parts = line.split(separator: "×", maxSplits: 1)
            if parts.count == 2, let count = Int(parts[0].trimmingCharacters(in: .whitespaces)) {
                return Reason(count: count, text: plain(parts[1].trimmingCharacters(in: .whitespaces)))
            }
            return Reason(count: 1, text: plain(line))
        }
    }

    private static func plain(_ text: String) -> String {
        [("&gt;", ">"), ("&lt;", "<"), ("&quot;", "\""), ("&#39;", "'"), ("&#x27;", "'"), ("&amp;", "&")]
            .reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    // MARK: Pills

    struct Pill: Identifiable, Equatable {
        let label: String
        let value: String
        /// Amber: something waits on the person.
        var waits = false
        var id: String { label }
    }

    /// The range's counts, one pill each.
    static func flow(_ m: OpsMetrics?) -> [Pill] {
        guard let m else { return [] }
        let t = m.tasks
        return [
            Pill(label: "Created", value: "\(t?.created ?? 0)"),
            Pill(label: "Closed", value: "\(m.closed)"),
            Pill(label: "Running", value: "\(t?.running ?? 0)"),
            Pill(label: "Queued", value: "\(t?.queued ?? 0)"),
            Pill(label: "Needs you", value: "\(m.waitingOnYou)", waits: m.waitingOnYou > 0),
            Pill(label: "Slots in use", value: OpsNumbers.percent(m.utilisation)),
            Pill(label: "Gates in time", value: "\(OpsNumbers.percent(m.gatesWithinSla)) of \(m.gatesAnswered)"),
        ]
    }

    /// A median, its p90, and where the median sits on it.
    struct SpreadTile: Identifiable, Equatable {
        let label: String
        let median: String
        let p90: String
        /// Median over p90; nil without both.
        let fraction: Double?
        var id: String { label }
    }

    static func spreads(_ m: OpsMetrics?) -> [SpreadTile] {
        guard let m else { return [] }
        func tile(_ label: String, _ s: OpsMetrics.Stats, _ format: (Double?) -> String) -> SpreadTile {
            let fraction: Double? = if let median = s.median, let p90 = s.p90, p90 > 0 { min(1, median / p90) } else if s.median == 0, s.p90 != nil { 0 } else { nil }
            return SpreadTile(label: label, median: format(s.median), p90: format(s.p90), fraction: fraction)
        }
        return [
            tile("Cycle time", m.cycle, OpsNumbers.duration),
            tile("Retries a ticket", m.retries, OpsNumbers.count),
            tile("Cost a ticket", m.costPerTask, OpsNumbers.dollars),
        ]
    }

    // MARK: Quality a day

    struct QualityDay: Identifiable, Equatable {
        let day: String
        let date: Date
        let firstPass: Double?
        let escalated: Int
        var id: String { day }
    }

    /// The days in order; the mean of the days that have a first-pass rate.
    static func quality(_ days: [OpsSeries.Day]) -> (days: [QualityDay], mean: Double?, escalated: Int) {
        let out = days.sorted { $0.day < $1.day }.compactMap { d in d.date.map { QualityDay(day: d.day, date: $0, firstPass: d.firstPassRate, escalated: d.escalated) } }
        let rates = out.compactMap(\.firstPass)
        return (out, rates.isEmpty ? nil : rates.reduce(0, +) / Double(rates.count), out.reduce(0) { $0 + $1.escalated })
    }

    // MARK: Recent runs

    struct RunPoint: Identifiable, Equatable {
        let id: String
        let date: Date
        let minutes: Double
        let costUsd: Double
        let outcome: OpsRecentRuns.Outcome
        let stage: String
    }

    /// A run with a start and a duration; the others can't be placed.
    static func runPoints(_ runs: [OpsRecentRuns.Run]) -> [RunPoint] {
        runs.compactMap { run in
            guard let at = run.startedAt.flatMap(MachineTime.date), let ms = run.durationMs, ms.isFinite else { return nil }
            return RunPoint(id: run.id, date: at, minutes: ms / 60_000, costUsd: run.costUsd ?? 0, outcome: run.outcome, stage: stageName(run.stage))
        }
    }

    // MARK: Repositories

    struct RepoCard: Identifiable, Equatable {
        let id: String
        let name: String
        let closed, open, needsYou: Int
        let escalated, firstPass: Double?
        let spent: Double
        /// Its share of what every card spent.
        let share: Double
        let waits: String?
    }

    /// The repositories that did or hold something, the most spent first; the quiet ones only by name.
    static func repoCards(_ rows: [OpsFloorRepo]) -> (active: [RepoCard], quiet: [OpsFloorRepo]) {
        func busy(_ row: OpsFloorRepo) -> Bool {
            guard let m = row.metrics else { return false }
            return m.tasks.closed + m.tasks.open + m.tasks.waitingOnYou > 0 || m.costUsd > 0
        }
        let active = rows.filter(busy), total = active.reduce(0) { $0 + ($1.metrics?.costUsd ?? 0) }
        let cards = active.compactMap { row -> RepoCard? in
            guard let m = row.metrics else { return nil }
            return RepoCard(id: row.id, name: row.name, closed: m.tasks.closed, open: m.tasks.open, needsYou: m.tasks.waitingOnYou,
                            escalated: m.escalationRate, firstPass: m.firstPassVerifying, spent: m.costUsd, share: total > 0 ? m.costUsd / total : 0, waits: row.waits)
        }
        .sorted { ($1.spent, $1.closed, $0.name) < ($0.spent, $0.closed, $1.name) }
        return (cards, rows.filter { !busy($0) })
    }

    // MARK: Averages

    /// What the stacked chart's columns hold on an average day of the range.
    static func dailyMean(_ stacked: OpsCharts.Stacked) -> Double? {
        let days = Set(stacked.rows.map(\.date)).count
        guard days > 0 else { return nil }
        return stacked.rows.reduce(0) { $0 + $1.value } / Double(days)
    }
}
#endif
