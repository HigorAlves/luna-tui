import SwiftUI
import LunaDesign
import Charts

/// Settings → Claude Code → Usage: what Claude Code and Codex have cost and
/// how they are used, from their transcripts on this Mac, the chat's own API
/// calls and, live, from the luna mod; and how each is paid for.
///
/// One filter row on top; a KPI row; then one card per question — when was
/// the money spent, when do you work, where do the tokens go, which models,
/// which projects, how close are the plan's limits.
extension EnvironmentValues {
    /// Reads the transcripts again: `UsageTracker` is not observable, so `Composition` hands the action in.
    @Entry var scanUsage: @MainActor () -> Void = {}
}

struct UsagePane: View {
    @Environment(IslandState.self) private var island
    @Environment(AssistantSignIn.self) private var signIn
    @Environment(\.scanUsage) private var scanUsage
    @AppStorage("usageRange") private var range: UsageInsights.Range = .week

    private static let ranges: [ThemedSegment<UsageInsights.Range>] = UsageInsights.Range.allCases.map {
        ThemedSegment(id: $0, label: $0.title)
    }

    private var insights: UsageInsights { UsageInsights(days: island.usageDays, range: range) }

    var body: some View {
        let insights = insights
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                // Ours, in the accent: a segmented Picker goes grey while the window isn't key.
                ThemedSegments(segments: Self.ranges, selection: $range)
                    .frame(width: 180)
                Spacer()
                Text("Costs are estimates")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            BoardBudgetsCard()

            if !island.rateLimits.isEmpty {
                PlanLimitsCard(limits: island.rateLimits)
            }

            TimeCard(days: range.days)

            if insights.hasData {
                KPIRow(insights: insights)
                UsageCard(title: "Daily spend", subtitle: busiestCaption(insights)) {
                    DailySpendChart(insights: insights)
                }
                UsageCard(title: "When you work", subtitle: peakCaption(insights)) {
                    ActivityHeatmap(insights: insights)
                }
                UsageCard(title: "Where the tokens go",
                          subtitle: insights.cacheHitRate.map { "\(percent($0)) of input came from the cache" }) {
                    TokenMixView(mix: insights.tokenMix)
                }
                if insights.tools.count > 1 {
                    UsageCard(title: "Claude and Codex") {
                        ToolSplit(tools: insights.tools)
                    }
                }
                if !insights.models.isEmpty {
                    UsageCard(title: "Spend by model") {
                        ModelSpendChart(models: insights.models)
                    }
                }
                if !insights.projects.isEmpty {
                    UsageCard(title: "Projects") {
                        ProjectsTable(projects: insights.projects, coloured: insights.topProjects)
                    }
                }
            } else {
                UsageCard(title: "Nothing yet") {
                    Text(island.usageLoaded
                         ? "No Claude Code or Codex activity in the last \(range.title)."
                         : "Reading Claude Code's and Codex's transcripts…")
                        .foregroundStyle(.secondary)
                }
            }

            UsageCard(title: "How each is paid", subtitle: "Costs above are what the tokens would cost on the API. A subscription is billed by its plan.") {
                PaidFor(status: signIn.status, accounts: island.assistantAccounts)
            }

            SettingsFootnote(text: "Token counts come from Claude Code's and Codex's own transcripts on this Mac, and from the chat's API replies, and are exact. Costs are estimated from a built-in price table and may not match your bill. Plan limits are live from the luna mod.")
        }
        .onAppear {
            scanUsage()
            signIn.refresh()
        }
    }

    private func busiestCaption(_ i: UsageInsights) -> String? {
        guard let day = i.busiest, let date = UsageInsights.date(day.date) else { return nil }
        return "Busiest: \(date.formatted(.dateTime.weekday(.wide).month().day())) · \(UsageFormat.money(day.spend))"
    }

    private func peakCaption(_ i: UsageInsights) -> String? {
        guard let peak = i.peak else { return nil }
        let day = Calendar.current.standaloneWeekdaySymbols[(peak.weekday + Calendar.current.firstWeekday - 1) % 7]
        return "Most active: \(day)s around \(UsageFormat.hour(peak.hour))"
    }

    private func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
}

// MARK: - Claude and Codex

/// Each tool's tokens and estimated spend, side by side.
private struct ToolSplit: View {
    let tools: [UsageInsights.ToolSpend]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(tools) { t in
                HStack(spacing: 8) {
                    Image(t.tool == .claude ? "Logo-claude" : "Logo-codex").resizable().scaledToFit().frame(width: 18, height: 18)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(t.tool.title).font(.system(size: 12, weight: .medium))
                        Text("\(UsageFormat.compact(t.tokens)) tokens · \(UsageFormat.money(t.spend))")
                            .font(.system(size: 11)).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

/// Who pays for what: each CLI's plan, and the chat's choice per provider.
struct PaidFor: View {
    let status: [AssistantProvider: AssistantSignIn.Status]
    let accounts: AssistantAccounts

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Self.rows(status: status, accounts: accounts), id: \.0) { name, detail in
                HStack {
                    Text(name).font(.system(size: 12))
                    Spacer()
                    Text(detail).font(.system(size: 12)).foregroundStyle(.secondary)
                }
            }
        }
    }

    /// The CLIs by what they are signed in with, then the chat by provider.
    nonisolated static func rows(status: [AssistantProvider: AssistantSignIn.Status], accounts: AssistantAccounts) -> [(String, String)] {
        func cli(_ p: AssistantProvider) -> String {
            switch status[p] ?? .unknown {
            case .signedIn(let plan) where plan == "API key": "API key"
            case .signedIn(let plan): "\(plan) subscription"
            case .signedOut: "Not signed in"
            case .notInstalled: "Not installed"
            case .unknown: "—"
            }
        }
        func chat(_ p: AssistantProvider) -> String {
            accounts[p] == .apiKey ? "\(p.displayName) on your API key" : "\(p.displayName) on your subscription"
        }
        return [("Claude Code", cli(.claude)), ("Codex", cli(.codex)),
                ("Chat", "\(chat(.claude)) · \(chat(.codex))")]
    }
}

// MARK: - Formatting

enum UsageFormat {
    static func money(_ amount: Double) -> String {
        if amount > 0 && amount < 0.01 { return "<$0.01" }
        return amount.formatted(.currency(code: "USD").precision(.fractionLength(amount >= 100 ? 0 : 2)))
    }

    /// 1,284 / 12.9K / 4.2M.
    static func compact(_ n: Int) -> String {
        n.formatted(.number.notation(.compactName).precision(.significantDigits(1...3)))
    }

    static func hour(_ h: Int) -> String {
        let date = Calendar.current.date(from: DateComponents(hour: h)) ?? Date()
        return date.formatted(.dateTime.hour())
    }

    /// "↑ 12%" / "↓ 4%"; nil with nothing to compare.
    static func change(_ value: Double?) -> String? {
        guard let value else { return nil }
        let arrow = value > 0.005 ? "↑" : value < -0.005 ? "↓" : "→"
        return arrow + " " + abs(value).formatted(.percent.precision(.fractionLength(0)))
    }
}

// MARK: - Card

/// A titled card in the settings style, holding one chart or table.
struct UsageCard<Content: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let subtitle {
                    Text(subtitle).font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
    }
}

// MARK: - KPI row

private struct KPIRow: View {
    let insights: UsageInsights

    var body: some View {
        let compared = "vs prior \(insights.range.days) days"
        Grid(horizontalSpacing: 10, verticalSpacing: 10) {
            GridRow {
                StatTile(label: "Spend", value: UsageFormat.money(insights.spend),
                         change: insights.spendChange, caption: compared,
                         trend: insights.daily.map(\.spend))
                StatTile(label: "Tokens", value: UsageFormat.compact(insights.tokens),
                         change: insights.tokensChange, caption: compared,
                         trend: insights.daily.map { Double($0.tokens) })
            }
            GridRow {
                StatTile(label: "Cache hit rate",
                         value: insights.cacheHitRate.map { $0.formatted(.percent.precision(.fractionLength(0))) } ?? "—",
                         caption: "of input read from the cache")
                StatTile(label: "Responses", value: UsageFormat.compact(insights.responses),
                         change: insights.responsesChange,
                         caption: "\(insights.activeDays) active day\(insights.activeDays == 1 ? "" : "s")")
            }
        }
    }
}

/// Label, value, an optional change against the previous period, and an
/// optional sparkline in the accent hue.
private struct StatTile: View {
    let label: String
    let value: String
    var change: Double? = nil
    var caption: String? = nil
    var trend: [Double]? = nil

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
                Text(value).font(.system(size: 22, weight: .semibold)).lineLimit(1).minimumScaleFactor(0.7)
                HStack(spacing: 4) {
                    if let delta = UsageFormat.change(change) {
                        Text(delta).font(.system(size: 11, weight: .medium)).monospacedDigit()
                    }
                    if let caption {
                        Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 4)
            if let trend, trend.contains(where: { $0 > 0 }) {
                Sparkline(values: trend).frame(width: 64, height: 28)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SettingsTheme.card, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
        .accessibilityElement(children: .combine)
    }
}

private struct Sparkline: View {
    let values: [Double]

    var body: some View {
        Chart(Array(values.enumerated()), id: \.offset) { point in
            AreaMark(x: .value("Day", point.offset), y: .value("Value", point.element))
                .foregroundStyle(ChartPalette.accent.opacity(0.10))
                .interpolationMethod(.monotone)
            LineMark(x: .value("Day", point.offset), y: .value("Value", point.element))
                .foregroundStyle(ChartPalette.accent)
                .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .accessibilityHidden(true)
    }
}

/// The board's budgets, above the charts: today's, and each project's month, with their 80 and 90 % ticks.
struct BoardBudgetsCard: View {
    @Environment(BoardStore.self) private var store

    /// The rows to show: today's when set, then each project with a month budget.
    nonisolated static func rows(board: Board, now: Date = Date()) -> [(title: String, line: BoardBudget.Line)] {
        var out: [(String, BoardBudget.Line)] = []
        let month = now.formatted(.dateTime.month(.wide))
        for p in board.projects where !p.archived {
            if let m = BoardBudget.month(p, board: board, now: now) { out.append(("\(p.name), \(month)", m)) }
        }
        return out
    }

    var body: some View {
        let rows = Self.rows(board: store.board)
        if !rows.isEmpty {
            UsageCard(title: "Board budgets", subtitle: "What the board's runs spent, against Settings → Harness → Budgets") {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in BudgetRow(title: r.title, line: r.line) }
                }
            }
        }
    }
}
