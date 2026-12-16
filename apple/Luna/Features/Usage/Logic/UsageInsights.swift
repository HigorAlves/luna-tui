import Foundation

// MARK: - UsageInsights
// Everything the Usage pane shows, computed once from the daily history for a
// range. Pure: the calendar and "today" are inputs, so it is tested exactly.

struct UsageInsights {

    enum Range: String, CaseIterable, Identifiable {
        case week, month
        var id: String { rawValue }
        var days: Int { self == .week ? 7 : 30 }
        var title: String { self == .week ? "7 days" : "30 days" }
        /// How the delta names the period it compares with.
        var previousTitle: String { self == .week ? "previous 7 days" : "previous 30 days" }
    }

    /// Projects beyond the top three share this one, gray, series.
    static let other = "Other"
    static let colouredProjects = 3

    struct Day: Identifiable, Equatable {
        let date: String
        let spend: Double
        let tokens: Int
        let responses: Int
        var id: String { date }
    }

    struct ProjectSpend: Identifiable, Equatable {
        let date: String
        let project: String
        let spend: Double
        var id: String { date + "|" + project }
    }

    struct Project: Identifiable, Equatable {
        let name: String
        let spend: Double
        let share: Double
        var id: String { name }
    }

    enum TokenKind: String, CaseIterable {
        case cacheRead, cacheWrite, output, input
        var title: String {
            switch self {
            case .cacheRead:  "Cache reads"
            case .cacheWrite: "Cache writes"
            case .output:     "Output"
            case .input:      "Input"
            }
        }
    }

    struct TokenShare: Identifiable, Equatable {
        let kind: TokenKind
        let tokens: Int
        let share: Double
        var id: TokenKind { kind }
    }

    struct ModelSpend: Identifiable, Equatable {
        let name: String
        let spend: Double
        let tokens: Int
        var id: String { name }
    }

    /// Claude's share and Codex's.
    struct ToolSpend: Identifiable, Equatable {
        let tool: UsageTool
        let spend: Double
        let tokens: Int
        var id: UsageTool { tool }
    }

    struct HeatCell: Identifiable, Equatable {
        /// 0 is the calendar's first weekday (Monday here).
        let weekday: Int
        let hour: Int
        let responses: Int
        var id: Int { weekday * 24 + hour }
    }

    let range: Range
    let daily: [Day]
    let dailyByProject: [ProjectSpend]
    let topProjects: [String]
    let projects: [Project]
    let tokenMix: [TokenShare]
    let models: [ModelSpend]
    let tools: [ToolSpend]
    let heatmap: [HeatCell]

    let spend: Double
    let tokens: Int
    let responses: Int
    let activeDays: Int
    let cacheHitRate: Double?
    /// Relative change against the period before; nil with nothing to compare.
    let spendChange: Double?
    let tokensChange: Double?
    let responsesChange: Double?

    var peak: HeatCell? { heatmap.filter { $0.responses > 0 }.max { $0.responses < $1.responses } }
    var busiest: Day? { daily.filter { $0.spend > 0 }.max { $0.spend < $1.spend } }
    var hasData: Bool { tokens > 0 }

    init(days history: [UsageDay], range: Range, today: Date = Date(), calendar: Calendar = .current) {
        self.range = range
        let byDate = Dictionary(history.map { ($0.date, $0) }, uniquingKeysWith: { a, _ in a })

        func dates(endingDaysAgo offset: Int) -> [String] {
            (0..<range.days).reversed().compactMap { back in
                calendar.date(byAdding: .day, value: -(back + offset), to: today)
                    .map { UsageTracker.dayString(from: $0, calendar: calendar) }
            }
        }
        let current = dates(endingDaysAgo: 0)
        let previous = dates(endingDaysAgo: range.days)
        let inRange = current.compactMap { byDate[$0] }
        let before = previous.compactMap { byDate[$0] }

        daily = current.map { date in
            let d = byDate[date]
            return Day(date: date, spend: d.map(UsageTracker.cost(of:)) ?? 0,
                       tokens: d?.totals.total ?? 0, responses: d?.responses ?? 0)
        }

        let counts = inRange.reduce(TokenCounts()) { $0 + $1.totals }
        spend = daily.reduce(0) { $0 + $1.spend }
        tokens = counts.total
        responses = daily.reduce(0) { $0 + $1.responses }
        activeDays = daily.filter { $0.tokens > 0 }.count

        let readable = counts.input + counts.cacheRead + counts.cacheWrite5m + counts.cacheWrite1h
        cacheHitRate = readable > 0 ? Double(counts.cacheRead) / Double(readable) : nil

        // Only against a period the history fully covers: four recorded days
        // are not "the previous 30 days". Dates are yyyy-MM-dd, so they sort.
        let covered = history.map(\.date).min().map { $0 <= (previous.first ?? "") } ?? false
        func change(_ now: Double, _ then: Double) -> Double? {
            covered && then > 0 ? (now - then) / then : nil
        }
        spendChange = change(spend, before.reduce(0) { $0 + UsageTracker.cost(of: $1) })
        tokensChange = change(Double(tokens), Double(before.reduce(0) { $0 + $1.totals.total }))
        responsesChange = change(Double(responses), Double(before.reduce(0) { $0 + $1.responses }))

        // Projects: color follows the project, ranked by spend over the range.
        var projectTotals: [String: Double] = [:]
        for d in inRange { for (p, s) in d.costByProject { projectTotals[p, default: 0] += s } }
        let ranked = projectTotals.filter { $0.value > 0 }.sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
        let topList = ranked.prefix(Self.colouredProjects).map(\.key)
        let total = spend
        topProjects = topList
        projects = ranked.map { Project(name: $0.key, spend: $0.value, share: total > 0 ? $0.value / total : 0) }
        let top = Set(topList)
        dailyByProject = current.flatMap { date -> [ProjectSpend] in
            let costs = byDate[date]?.costByProject ?? [:]
            var rows = topList.compactMap { p in costs[p].map { ProjectSpend(date: date, project: p, spend: $0) } }
            let rest = costs.filter { !top.contains($0.key) }.values.reduce(0, +)
            if rest > 0 { rows.append(ProjectSpend(date: date, project: Self.other, spend: rest)) }
            return rows
        }

        let kinds: [(TokenKind, Int)] = [(.cacheRead, counts.cacheRead),
                                          (.cacheWrite, counts.cacheWrite5m + counts.cacheWrite1h),
                                          (.output, counts.output), (.input, counts.input)]
        tokenMix = counts.total > 0
            ? kinds.map { TokenShare(kind: $0.0, tokens: $0.1, share: Double($0.1) / Double(counts.total)) }
            : []

        var modelTotals: [String: (spend: Double, tokens: Int)] = [:]
        var toolTotals: [UsageTool: (spend: Double, tokens: Int)] = [:]
        for d in inRange {
            for (model, c) in d.byModel {
                let name = AgentTask.displayModel(model)
                let cost = UsageTracker.cost(c, rate: UsageTracker.rate(forModel: model))
                modelTotals[name, default: (0, 0)].spend += cost
                modelTotals[name, default: (0, 0)].tokens += c.total
                toolTotals[UsageTool(model: model), default: (0, 0)].spend += cost
                toolTotals[UsageTool(model: model), default: (0, 0)].tokens += c.total
            }
        }
        tools = toolTotals.map { ToolSpend(tool: $0.key, spend: $0.value.spend, tokens: $0.value.tokens) }
            .filter { $0.tokens > 0 }
            .sorted { $0.tokens > $1.tokens }
        models = modelTotals.map { ModelSpend(name: $0.key, spend: $0.value.spend, tokens: $0.value.tokens) }
            .filter { $0.tokens > 0 }
            .sorted { $0.spend > $1.spend }

        var grid = Array(repeating: 0, count: 7 * 24)
        for d in inRange {
            guard let hours = d.responsesByHour, let date = Self.date(d.date, calendar: calendar) else { continue }
            let weekday = (calendar.component(.weekday, from: date) - calendar.firstWeekday + 7) % 7
            for (hour, n) in hours.enumerated() where hour < 24 { grid[weekday * 24 + hour] += n }
        }
        heatmap = grid.enumerated().map { HeatCell(weekday: $0.offset / 24, hour: $0.offset % 24, responses: $0.element) }
    }

    /// Short weekday names in heatmap order, starting on the calendar's first weekday.
    static func weekdayNames(calendar: Calendar = .current) -> [String] {
        let symbols = calendar.shortWeekdaySymbols
        return (0..<7).map { symbols[($0 + calendar.firstWeekday - 1) % 7] }
    }

    static func date(_ day: String, calendar: Calendar = .current) -> Date? {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
