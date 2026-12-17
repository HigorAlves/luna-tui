#if !APPSTORE
import Foundation
import LunaMachine

/// Pure: what the Harness mode's tiles and charts draw, from the numbers and the daily series.
enum OpsCharts {
    static let other = "Other"

    // MARK: Tiles

    /// What a change means: a rise in closed tickets is good, a rise in what needs you is not.
    enum Tone: Equatable { case good, bad, neutral }

    struct Tile: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
        /// Percent against the range before; nil when there is nothing before.
        let change: Double?
        /// Which way is good.
        let risingIs: Tone
        let spark: [Double]
        /// Amber: something waits for the person.
        var needsYou = false
        /// What the line under the value says when there is no change to show: "of 12 drafts", "median".
        var note: String? = nil

        /// "▲ 18%", "▼ 9%", "no change", or "no earlier period".
        var changeText: String {
            if let note { return note }
            guard let change else { return "no earlier period" }
            return change == 0 ? "no change" : "\(change > 0 ? "▲" : "▼") \(Int(abs(change)))%"
        }

        /// The change's tone: only a change that matters is colored.
        var changeTone: Tone {
            guard let change, change != 0 else { return .neutral }
            switch risingIs {
            case .good: return change > 0 ? .good : .bad
            case .bad: return change > 0 ? .bad : .good
            case .neutral: return .neutral
            }
        }
    }

    /// The five tiles of the Floor. Values are the machine's own totals for the range; change and sparkline come from the series.
    static func tiles(metrics: OpsMetrics?, series: OpsSeries?, range: Int) -> [Tile] {
        let comparison = series?.compare(range: range)
        func change(_ pick: (OpsSeries.Day) -> Double) -> Double? { comparison?.change(pick) }
        func spark(_ pick: (OpsSeries.Day) -> Double) -> [Double] { comparison?.values(pick) ?? [] }
        let waiting = metrics?.waitingOnYou ?? 0
        return [
            Tile(id: "closed", label: "Closed", value: metrics.map { "\($0.closed)" } ?? OpsNumbers.none,
                 change: change { Double($0.closed) }, risingIs: .good, spark: spark { Double($0.closed) }),
            Tile(id: "needs", label: "Needs you", value: metrics.map { "\($0.waitingOnYou)" } ?? OpsNumbers.none,
                 change: change { Double($0.waitingOnYou) }, risingIs: .bad, spark: spark { Double($0.waitingOnYou) }, needsYou: waiting > 0),
            Tile(id: "cycle", label: "Cycle time", value: OpsNumbers.duration(metrics?.cycle.median),
                 change: nil, risingIs: .bad, spark: [], note: "median"),
            Tile(id: "escalated", label: "Escalated", value: OpsNumbers.percent(metrics?.escalationRate),
                 change: change { Double($0.escalated) }, risingIs: .bad, spark: spark { Double($0.escalated) }),
            Tile(id: "spent", label: "Spent", value: OpsNumbers.dollars(metrics?.costUsd),
                 change: change { $0.costUsd }, risingIs: .neutral, spark: spark { $0.costUsd }),
        ]
    }

    // MARK: Stacked days

    struct Stack: Identifiable, Equatable {
        let date: Date
        let day: String
        let series: String
        let value: Double
        var id: String { "\(day)|\(series)" }
    }

    struct Stacked: Equatable {
        var rows: [Stack] = []
        /// In the order of their colors: the biggest first, "Other" last.
        var names: [String] = []
        var isEmpty: Bool { rows.allSatisfy { $0.value == 0 } }
    }

    /// Closed tickets a day, by repository: the top `limit` by their total, the rest as "Other".
    static func closedByRepo(_ days: [OpsSeries.Day], limit: Int = 3) -> Stacked {
        stacked(days, limit: limit) { day in day.byRepo.map { ($0.repo?.label ?? "No repository", Double($0.closed)) } }
    }

    /// Spend a day, by engine.
    static func spendByEngine(_ days: [OpsSeries.Day], limit: Int = 3) -> Stacked {
        stacked(days, limit: limit) { day in day.byEngine.map { (engineName($0.engine), $0.costUsd) } }
    }

    private static func stacked(_ days: [OpsSeries.Day], limit: Int, parts: (OpsSeries.Day) -> [(String, Double)]) -> Stacked {
        var totals: [String: Double] = [:]
        for day in days { for (name, value) in parts(day) { totals[name, default: 0] += value } }
        let top = totals.filter { $0.value > 0 }.sorted { ($1.value, $0.key) < ($0.value, $1.key) }.prefix(limit).map(\.key)
        var out = Stacked()
        var hasOther = false
        for day in days.sorted(by: { $0.day < $1.day }) {
            guard let date = day.date else { continue }
            var sums: [String: Double] = [:]
            for (name, value) in parts(day) {
                let key = top.contains(name) ? name : other
                if key == other, value > 0 { hasOther = true }
                sums[key, default: 0] += value
            }
            for name in top + [other] where name != other || hasOther || sums[other] != nil {
                out.rows.append(Stack(date: date, day: day.day, series: name, value: sums[name] ?? 0))
            }
        }
        out.names = top + (hasOther ? [other] : [])
        out.rows = out.rows.filter { out.names.contains($0.series) }
        return out
    }

    /// "claude:opus" is Claude; the machine's host-only stages have no engine.
    static func engineName(_ raw: String?) -> String {
        guard let raw, !raw.isEmpty else { return "No engine" }
        switch raw.split(separator: ":").first.map(String.init) ?? raw {
        case "claude": return "Claude"
        case "codex": return "Codex"
        case "openai": return "OpenAI"
        case "apple": return "Apple"
        case let other: return OpsText.words(other)
        }
    }

    // MARK: Work by hour

    /// Seven weekdays (Monday first) of 24 hours, and the busiest cell.
    struct Heat: Equatable {
        var cells: [[Int]] = Array(repeating: Array(repeating: 0, count: 24), count: 7)
        var busiest = 0
        var isEmpty: Bool { busiest == 0 }
    }

    static func heat(_ hours: [OpsSeries.Hour]) -> Heat {
        var heat = Heat()
        for h in hours where (0..<7).contains(h.weekday) && (0..<24).contains(h.hour) && h.runs > 0 {
            heat.cells[h.weekday][h.hour] += h.runs
            heat.busiest = max(heat.busiest, heat.cells[h.weekday][h.hour])
        }
        return heat
    }

    // MARK: Economy

    /// Tokens saved a day; the days the machine has no figure for are left out, never drawn as zero.
    static func saved(_ series: OpsEconomySeries?) -> [(date: Date, tokens: Double)] {
        (series?.days ?? []).compactMap { day in
            guard let tokens = day.tokensSaved, let date = day.date else { return nil }
            return (date, tokens)
        }
        .sorted { $0.date < $1.date }
    }

    /// Facts confirmed and contradicted a day; none when the machine doesn't date them.
    static func facts(_ series: OpsEconomySeries?) -> [Stack] {
        (series?.days ?? []).sorted { $0.day < $1.day }.flatMap { day -> [Stack] in
            guard let date = day.date, day.confirmed != nil || day.contradicted != nil else { return [] }
            return [Stack(date: date, day: day.day, series: "Confirmed", value: Double(day.confirmed ?? 0)),
                    Stack(date: date, day: day.day, series: "Contradicted", value: Double(day.contradicted ?? 0))]
        }
    }

    /// Effective tokens a day, the stages' and the overhead's; empty when the machine doesn't count them.
    static func tokensPerDay(_ series: OpsEconomySeries?) -> Stacked {
        var out = Stacked(names: ["Stages", "Overhead"])
        for day in (series?.days ?? []).sorted(by: { $0.day < $1.day }) {
            guard let date = day.date, day.execTokens != nil || day.overheadTokens != nil else { continue }
            out.rows.append(Stack(date: date, day: day.day, series: "Stages", value: day.execTokens ?? 0))
            out.rows.append(Stack(date: date, day: day.day, series: "Overhead", value: day.overheadTokens ?? 0))
        }
        if out.rows.isEmpty { out.names = [] }
        return out
    }

    // MARK: Hover

    /// The day a pointer at `at` is over: a column of a day is drawn across its 24 hours, so the nearest middle wins.
    /// The series' days are UTC midnights; the Mac's own start of day would pick the day before west of UTC.
    static func day(at: Date, in days: [Date]) -> Date? {
        days.min { abs(at.timeIntervalSince($0) - 43_200) < abs(at.timeIntervalSince($1) - 43_200) }
            .flatMap { abs(at.timeIntervalSince($0) - 43_200) <= 43_200 * 1.5 ? $0 : nil }
    }

    // MARK: Summaries

    /// One line for VoiceOver and the card's caption: what the chart says in words.
    static func summary(_ noun: String, total: Double, change: Double?, format: (Double) -> String) -> String {
        let base = "\(noun): \(format(total))"
        guard let change, change != 0 else { return base }
        return "\(base), \(change > 0 ? "up" : "down") \(Int(abs(change))) percent on the range before"
    }
}

/// The repositories as cards: filter, order and counts. Pure.
enum RepoFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All", needsYou = "Needs you", failing = "Failing", ready = "Ready", idle = "Idle"
    var id: String { rawValue }

    func matches(_ status: RepoActivity.Status) -> Bool {
        switch self {
        case .all: true
        case .needsYou: status == .needsYou
        case .failing: status == .failing
        case .ready: status == .ready || status == .unknown
        case .idle: status == .idle
        }
    }
}

enum RepoBoard {
    /// The machine's word when it sends one; else what its image and graph say.
    static func status(_ health: RepoHealth) -> RepoActivity.Status {
        if let status = health.activity?.status, status != .unknown { return status }
        if health.pending != nil { return .needsYou }
        return health.failed ? .failing : .ready
    }

    private static func rank(_ status: RepoActivity.Status) -> Int {
        switch status {
        case .needsYou: 0
        case .failing: 1
        case .ready, .unknown: 2
        case .idle: 3
        }
    }

    /// What needs you first, then what fails, then the rest; by name inside each.
    static func ordered(_ rows: [RepoHealth], filter: RepoFilter = .all) -> [RepoHealth] {
        rows.filter { filter.matches(status($0)) }
            .sorted { (rank(status($0)), $0.repo) < (rank(status($1)), $1.repo) }
    }

    static func counts(_ rows: [RepoHealth]) -> [RepoFilter: Int] {
        Dictionary(uniqueKeysWithValues: RepoFilter.allCases.map { filter in (filter, rows.filter { filter.matches(status($0)) }.count) })
    }

    /// "1 base image waits for you · 1 failing": the band's line; zero is left out.
    static func summary(_ rows: [RepoHealth]) -> String {
        let waits = rows.filter { status($0) == .needsYou }.count, fails = rows.filter { status($0) == .failing }.count
        let parts = [waits > 0 ? "\(waits) waiting on you" : nil, fails > 0 ? "\(fails) failing" : nil].compactMap { $0 }
        return parts.isEmpty ? "\(rows.count) repositor\(rows.count == 1 ? "y" : "ies")" : parts.joined(separator: " · ")
    }
}

/// Where a draft stands, for the filter and the funnel.
enum ComplianceFilter: String, CaseIterable, Identifiable, Sendable {
    case all = "All", waiting = "Waiting on you", posting = "Posting", posted = "Posted", failed = "Failed", ignored = "Ignored"
    var id: String { rawValue }

    func matches(_ draft: ComplianceDraft) -> Bool { self == .all || ComplianceBoard.stage(draft) == self }
}

enum ComplianceBoard {
    /// What waits is first; a tap that failed without settling the draft is a failure only when nothing waits on you.
    static func stage(_ draft: ComplianceDraft) -> ComplianceFilter {
        if draft.isWaiting { return .waiting }
        if draft.status == "posting" { return .posting }
        if draft.status == "posted" { return .posted }
        if draft.status == "ignored" { return .ignored }
        return draft.error != nil || draft.status == "failed" ? .failed : .ignored
    }

    static func counts(_ drafts: [ComplianceDraft]) -> [ComplianceFilter: Int] {
        Dictionary(uniqueKeysWithValues: ComplianceFilter.allCases.map { filter in (filter, drafts.filter { filter.matches($0) }.count) })
    }

    /// One kind's drafts and how many wait: "Change evidence: 4, 2 wait".
    struct Kind: Identifiable, Equatable {
        let label: String
        let total, waiting: Int
        var id: String { label }
    }

    /// The kinds with the most waiting first, then the most drafts.
    static func kinds(_ drafts: [ComplianceDraft]) -> [Kind] {
        Dictionary(grouping: drafts, by: \.kindLabel)
            .map { Kind(label: $0.key, total: $0.value.count, waiting: $0.value.filter(\.isWaiting).count) }
            .sorted { ($1.waiting, $1.total, $0.label) < ($0.waiting, $0.total, $1.label) }
    }

    /// "3 waiting on you · 1 failed": the band's line; none left out.
    static func summary(_ drafts: [ComplianceDraft]) -> String {
        let c = counts(drafts)
        let parts = [c[.waiting].flatMap { $0 > 0 ? "\($0) waiting on you" : nil }, c[.failed].flatMap { $0 > 0 ? "\($0) failed" : nil }].compactMap { $0 }
        return parts.isEmpty ? "\(drafts.count) draft\(drafts.count == 1 ? "" : "s")" : parts.joined(separator: " · ")
    }
}
#endif
