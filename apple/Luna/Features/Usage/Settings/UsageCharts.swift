import SwiftUI
import LunaDesign
import Charts

// The cards of the Usage pane. Marks follow one spec: bars at most 24 pt
// thick, a 2 pt line, hairline recessive grid, values and labels in text
// colors (never the series color), a legend for every multi-series chart,
// and a hover tooltip on every plot.

// MARK: - Tooltip

/// The hover card: a title and a few label/value rows.
struct ChartTooltip: View {
    let title: String
    let rows: [(color: Color?, label: String, value: String)]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11, weight: .semibold))
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(spacing: 6) {
                    if let color = row.color {
                        RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 8, height: 8)
                    }
                    Text(row.label).foregroundStyle(.secondary)
                    Spacer(minLength: 10)
                    Text(row.value).monospacedDigit()
                }
                .font(.system(size: 11))
            }
        }
        .padding(8)
        .frame(minWidth: 150)
        .background(.regularMaterial, in: .rect(cornerRadius: 8, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(SettingsTheme.cardStroke))
        .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
    }
}

/// A legend row: a swatch and a name, in text color.
struct LegendRow: View {
    let items: [(name: String, color: Color)]

    var body: some View {
        HStack(spacing: 14) {
            ForEach(items, id: \.name) { item in
                HStack(spacing: 5) {
                    RoundedRectangle(cornerRadius: 2).fill(item.color).frame(width: 10, height: 10)
                    Text(item.name).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
    }
}

// MARK: - Daily spend

/// Spend per day, stacked by project: the top three in their own colors,
/// the rest as Other. Hover a day for its breakdown.
struct DailySpendChart: View {
    let insights: UsageInsights
    /// The start of the hovered day, never the instant under the pointer.
    @State private var hovered: Date?

    /// The day an instant falls in. The pointer crosses a new instant with
    /// every pixel it moves, and each one used to re-evaluate the whole chart;
    /// snapped, the state only changes when the pointer reaches another bar.
    static func snapped(_ date: Date?, calendar: Calendar = .current) -> Date? {
        date.map { calendar.startOfDay(for: $0) }
    }

    private var series: [String] {
        insights.topProjects + (insights.dailyByProject.contains { $0.project == UsageInsights.other }
                                ? [UsageInsights.other] : [])
    }

    private func color(_ project: String) -> Color {
        if let i = insights.topProjects.firstIndex(of: project), i < ChartPalette.series.count {
            return ChartPalette.series[i]
        }
        return ChartPalette.other
    }

    var body: some View {
        // Once per body, not once per bar: each day's date used to be parsed
        // for its marks, and again for every mark to find the hovered day.
        let dates = Dictionary(insights.daily.compactMap { day in UsageInsights.date(day.date).map { (day.date, $0) } },
                               uniquingKeysWith: { first, _ in first })
        let hoveredDay = hovered.flatMap { hovered in
            insights.daily.first { dates[$0.date].map { Calendar.current.isDate($0, inSameDayAs: hovered) } ?? false }
        }
        VStack(alignment: .leading, spacing: 10) {
            Chart {
                ForEach(insights.dailyByProject) { row in
                    if let date = dates[row.date] {
                        BarMark(x: .value("Day", date, unit: .day),
                                y: .value("Spend", row.spend),
                                width: .fixed(insights.range == .week ? 24 : 9))
                            .foregroundStyle(by: .value("Project", row.project))
                            .opacity(hoveredDay == nil || hoveredDay?.date == row.date ? 1 : 0.45)
                    }
                }
                if let day = hoveredDay, let date = dates[day.date] {
                    RuleMark(x: .value("Day", date, unit: .day))
                        .foregroundStyle(.clear)
                        .annotation(position: .top, spacing: 0,
                                    overflowResolution: .init(x: .fit(to: .chart), y: .disabled)) {
                            tooltip(for: day, on: date)
                        }
                }
            }
            .chartForegroundStyleScale(domain: series, range: series.map(color))
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(SettingsTheme.cardStroke)
                    AxisValueLabel {
                        if let v = value.as(Double.self) { Text(UsageFormat.money(v)) }
                    }
                }
            }
            .chartXAxis {
                AxisMarks(values: .stride(by: .day, count: insights.range == .week ? 1 : 7)) { _ in
                    AxisValueLabel(format: insights.range == .week
                                   ? .dateTime.weekday(.abbreviated)
                                   : .dateTime.month(.abbreviated).day())
                }
            }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    Rectangle().fill(.clear).contentShape(Rectangle())
                        .onContinuousHover { phase in
                            guard case .active(let point) = phase, let frame = proxy.plotFrame else {
                                hovered = nil
                                return
                            }
                            let day = Self.snapped(proxy.value(atX: point.x - geo[frame].origin.x, as: Date.self))
                            if hovered != day { hovered = day }
                        }
                }
            }
            .frame(height: 170)
            .accessibilityLabel("Daily spend by project")

            LegendRow(items: series.map { ($0, color($0)) })
        }
    }

    private func tooltip(for day: UsageInsights.Day, on date: Date) -> some View {
        let rows = insights.dailyByProject.filter { $0.date == day.date }
        return ChartTooltip(
            title: date.formatted(.dateTime.weekday(.wide).month().day()),
            rows: rows.map { (color($0.project), $0.project, UsageFormat.money($0.spend)) }
                + [(nil, "Total", UsageFormat.money(day.spend))]
        )
    }
}

// MARK: - Activity heatmap

/// Responses by weekday and hour: one hue, darker is busier. A plain grid of
/// cells rather than a Chart — 168 fixed cells need exact geometry, not scales.
struct ActivityHeatmap: View {
    let insights: UsageInsights
    @State private var hovered: UsageInsights.HeatCell?

    private let names = UsageInsights.weekdayNames()

    private func color(_ n: Int, of maximum: Int, in ramp: [Color]) -> Color {
        guard n > 0, maximum > 0 else { return ChartPalette.empty }
        let step = Int((Double(n) / Double(maximum)) * Double(ramp.count) - 0.0001)
        return ramp[min(max(step, 0), ramp.count - 1)]
    }

    var body: some View {
        // Once per body, not per cell: the ramp is rebuilt from the buddy's
        // theme at every read, and the maximum scans all 168 cells.
        let ramp = ChartPalette.ramp
        let maximum = insights.heatmap.map(\.responses).max() ?? 0
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                VStack(alignment: .trailing, spacing: 2) {
                    ForEach(names, id: \.self) { name in
                        Text(name).frame(height: 14)
                    }
                }
                .font(.system(size: 10))
                .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    VStack(spacing: 2) {
                        ForEach(0..<7, id: \.self) { weekday in
                            HStack(spacing: 2) {
                                ForEach(0..<24, id: \.self) { hour in
                                    let cell = insights.heatmap[weekday * 24 + hour]
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(color(cell.responses, of: maximum, in: ramp))
                                        .frame(maxWidth: .infinity)
                                        .frame(height: 14)
                                        .overlay {
                                            if hovered == cell {
                                                RoundedRectangle(cornerRadius: 2).strokeBorder(.primary.opacity(0.6), lineWidth: 1)
                                            }
                                        }
                                        .onHover { inside in
                                            if inside { hovered = cell } else if hovered == cell { hovered = nil }
                                        }
                                }
                            }
                        }
                    }
                    // Hour labels under 0, 6, 12, 18.
                    GeometryReader { geo in
                        ForEach([0, 6, 12, 18], id: \.self) { hour in
                            Text(UsageFormat.hour(hour))
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .fixedSize()
                                .position(x: geo.size.width * (Double(hour) + 0.5) / 24, y: 6)
                        }
                    }
                    .frame(height: 12)
                }
            }

            HStack(spacing: 4) {
                Text("Fewer").font(.system(size: 10)).foregroundStyle(.secondary)
                ForEach(Array(([ChartPalette.empty] + ramp).enumerated()), id: \.offset) { _, c in
                    RoundedRectangle(cornerRadius: 2).fill(c).frame(width: 10, height: 10)
                }
                Text("More").font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer()
                if let hovered {
                    Text("\(names[hovered.weekday]) \(UsageFormat.hour(hovered.hour)) · \(hovered.responses.formatted()) responses")
                        .font(.system(size: 11)).monospacedDigit()
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Responses by weekday and hour")
        .accessibilityValue(insights.peak.map { "Busiest: \(names[$0.weekday]) at \(UsageFormat.hour($0.hour))" } ?? "No activity")
    }
}

// MARK: - Token mix

/// Part of the whole: one horizontal bar of token kinds, with every share
/// spelled out beside its swatch so no color has to be read alone.
struct TokenMixView: View {
    let mix: [UsageInsights.TokenShare]

    private func color(_ kind: UsageInsights.TokenKind) -> Color {
        let i = UsageInsights.TokenKind.allCases.firstIndex(of: kind) ?? 0
        return ChartPalette.series[i % ChartPalette.series.count]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(mix.filter { $0.share > 0 }) { part in
                        Rectangle()
                            .fill(color(part.kind))
                            .frame(width: max(2, (geo.size.width - 2 * CGFloat(mix.count - 1)) * part.share))
                            .help("\(part.kind.title): \(UsageFormat.compact(part.tokens)) tokens")
                    }
                }
                .clipShape(.rect(cornerRadius: 4))
            }
            .frame(height: 14)

            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 5) {
                ForEach(mix) { part in
                    GridRow {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2).fill(color(part.kind)).frame(width: 10, height: 10)
                            Text(part.kind.title)
                        }
                        Text(UsageFormat.compact(part.tokens)).monospacedDigit().foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(part.share.formatted(.percent.precision(.fractionLength(part.share < 0.01 ? 1 : 0))))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: 12))
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Tokens by kind")
    }
}

// MARK: - Spend by model

/// One series, so one hue: a bar per model scaled to the biggest, the value
/// beside it in text color.
struct ModelSpendChart: View {
    let models: [UsageInsights.ModelSpend]

    private var biggest: Double { max(models.map(\.spend).max() ?? 0, 0.0001) }

    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
            ForEach(models) { model in
                GridRow {
                    Text(model.name).lineLimit(1)
                    GeometryReader { geo in
                        UnevenRoundedRectangle(cornerRadii: .init(bottomTrailing: 4, topTrailing: 4))
                            .fill(ChartPalette.accent)
                            .frame(width: max(2, geo.size.width * model.spend / biggest))
                    }
                    .frame(height: 14)
                    Text(UsageFormat.money(model.spend))
                        .monospacedDigit()
                        .gridColumnAlignment(.trailing)
                    Text("\(UsageFormat.compact(model.tokens)) tokens")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .gridColumnAlignment(.trailing)
                }
                .font(.system(size: 12))
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Estimated spend by model")
    }
}

// MARK: - Projects

/// Every project, biggest first, with its share as a meter. The three that
/// carry a color in the daily chart wear it here too.
struct ProjectsTable: View {
    let projects: [UsageInsights.Project]
    let coloured: [String]
    @State private var showAll = false

    private var shown: [UsageInsights.Project] { showAll ? projects : Array(projects.prefix(6)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 8) {
                ForEach(shown) { project in
                    GridRow {
                        HStack(spacing: 6) {
                            RoundedRectangle(cornerRadius: 2)
                                .fill(swatch(project.name))
                                .frame(width: 10, height: 10)
                            Text(project.name).lineLimit(1)
                        }
                        Meter(fraction: project.share)
                            .frame(height: 6)
                        Text(project.share.formatted(.percent.precision(.fractionLength(0))))
                            .monospacedDigit().foregroundStyle(.secondary)
                            .gridColumnAlignment(.trailing)
                        Text(UsageFormat.money(project.spend))
                            .monospacedDigit()
                            .gridColumnAlignment(.trailing)
                    }
                    .font(.system(size: 12))
                }
            }
            if projects.count > 6 {
                Button(showAll ? "Show fewer" : "Show all \(projects.count) projects") { showAll.toggle() }
                    .buttonStyle(.link)
                    .font(.system(size: 11))
            }
        }
    }

    private func swatch(_ name: String) -> Color {
        if let i = coloured.firstIndex(of: name), i < ChartPalette.series.count { return ChartPalette.series[i] }
        return ChartPalette.other
    }
}

/// A share of a whole: the fill in the accent, the track a lighter step of
/// the same ramp.
struct Meter: View {
    let fraction: Double
    var fill: Color = ChartPalette.accent
    var track: Color = ChartPalette.track

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(track.opacity(0.55))
                Capsule().fill(fill).frame(width: max(3, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
    }
}

// MARK: - Plan limits

/// The plan's rate-limit windows, live from the luna mod. Severity is a
/// status color, always beside its percentage and an icon.
struct PlanLimitsCard: View {
    let limits: [RateLimitWindow]

    var body: some View {
        UsageCard(title: "Plan limits", subtitle: "Live, as Claude Code last measured them") {
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 10) {
                ForEach(limits, id: \.kind) { window in
                    GridRow {
                        Text(window.label).font(.system(size: 12, weight: .medium))
                        Meter(fraction: Double(window.percentUsed) / 100, fill: status(window.percentUsed).color)
                            .frame(height: 6)
                        HStack(spacing: 4) {
                            Image(systemName: status(window.percentUsed).symbol)
                                .foregroundStyle(status(window.percentUsed).color)
                            Text("\(window.percentUsed)%").monospacedDigit()
                        }
                        .font(.system(size: 12))
                        .gridColumnAlignment(.trailing)
                        Text(window.resetsAt.map { "resets \($0.formatted(.relative(presentation: .named)))" } ?? "")
                            .font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func status(_ percent: Int) -> (color: Color, symbol: String) {
        switch percent {
        case ..<70: (ChartPalette.good, "checkmark.circle.fill")
        case ..<90: (ChartPalette.warning, "exclamationmark.triangle.fill")
        default:    (ChartPalette.critical, "xmark.octagon.fill")
        }
    }
}
