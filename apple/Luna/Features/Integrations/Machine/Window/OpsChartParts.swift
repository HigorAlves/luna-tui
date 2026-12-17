#if !APPSTORE
import Charts
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

// The pieces the Harness mode's charts share: one range, a tile with a sparkline, stacked days with a
// tooltip, the work heatmap and a strip of runs. Marks follow Usage's spec (UsageCharts): bars at most
// 24 pt, a hairline grid, text in text colors, a legend on every multi-series chart, a hover tooltip.
// Series colors are ChartPalette's; green, amber and red are states, always with a label.

// MARK: - Range

/// The one range the Floor and the Economy cover.
struct OpsRangeControl: View {
    let window: MachineWindow

    var body: some View {
        Picker("Range", selection: Binding(get: { window.ops.range }, set: { window.ops.setRange($0) })) {
            Text("7 days").tag(7)
            Text("30 days").tag(30)
        }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .help("Every chart on this screen covers this range")
    }
}

// MARK: - Tile

/// A number, how it changed against the range before, and a sparkline of its days.
struct OpsTileView: View {
    let tile: OpsCharts.Tile

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tile.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            Text(tile.value).font(.system(size: 20, weight: .semibold)).monospacedDigit()
                .foregroundStyle(tile.needsYou ? InspectorInk.approval : Color.primary).lineLimit(1)
            Text(tile.changeText).font(.system(size: 11)).monospacedDigit().foregroundStyle(ink).lineLimit(1)
            OpsSparkline(values: tile.spark).frame(height: 24).padding(.top, 2)
        }
        .inspectorCard(padding: EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 14))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile.label): \(tile.value), \(tile.changeText)")
    }

    private var ink: Color {
        if tile.note != nil { return GitInk.faint }
        return switch tile.changeTone {
        case .good: ChartPalette.good
        case .bad: ChartPalette.critical
        case .neutral: GitInk.faint
        }
    }
}

/// One line and its area, no axes: a trend, not a reading.
struct OpsSparkline: View {
    let values: [Double]

    var body: some View {
        if values.count > 1 {
            Chart(Array(values.enumerated()), id: \.offset) { point in
                AreaMark(x: .value("Day", point.offset), y: .value("Value", point.element)).foregroundStyle(ChartPalette.accent.opacity(0.14))
                LineMark(x: .value("Day", point.offset), y: .value("Value", point.element)).foregroundStyle(ChartPalette.accent)
                    .lineStyle(StrokeStyle(lineWidth: 1.6, lineJoin: .round)).interpolationMethod(.monotone)
            }
            .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
            .chartYScale(domain: .automatic(includesZero: false))
            .accessibilityHidden(true)
        } else {
            Color.clear.accessibilityHidden(true)
        }
    }
}

// MARK: - Stacked days

/// Columns a day, stacked by series, with a hover card that lists every series and, when given, a dashed limit.
struct OpsStackedDays: View {
    let stacked: OpsCharts.Stacked
    let format: (Double) -> String
    var limit: Double? = nil
    var limitLabel = "Limit"
    /// A dashed line at an average day of the range.
    var average: Double? = nil
    let label: String
    @State private var hovered: Date?
    /// What is hovered at first: the snapshot suite's.
    var startHovered: Date? = nil

    private func color(_ name: String) -> Color {
        if let i = stacked.names.firstIndex(of: name), name != OpsCharts.other, i < ChartPalette.series.count { return ChartPalette.series[i] }
        return ChartPalette.other
    }

    var body: some View {
        let days = Array(Set(stacked.rows.map { ChartHover.start(of: $0.date) })).sorted()
        let top = ChartHover.stackedTop(stacked, rules: [limit, average])
        VStack(alignment: .leading, spacing: 8) {
            Chart {
                ForEach(stacked.rows) { row in
                    BarMark(x: .value("Day", ChartHover.middle(of: row.date)), y: .value("Value", row.value), width: .fixed(days.count > 10 ? 9 : 22))
                        .foregroundStyle(by: .value("Series", row.series))
                        .opacity(hovered == nil || hovered == ChartHover.start(of: row.date) ? 1 : 0.35)
                }
                if let limit {
                    RuleMark(y: .value(limitLabel, limit)).foregroundStyle(ChartPalette.critical).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .trailing, spacing: 2) {
                            Text("\(limitLabel) \(format(limit))").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                }
                if let average, average > 0 {
                    RuleMark(y: .value("Average", average)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text("average \(format(average))").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                }
            }
            .chartXScale(domain: ChartHover.xDomain(days: days))
            .chartYScale(domain: 0...top)
            .chartForegroundStyleScale(domain: stacked.names, range: stacked.names.map(color))
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(SettingsTheme.cardStroke)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(format(v)) } }
                }
            }
            .chartXAxis { utcDayAxis(days) }
            .dayHover(days: days, hovered: $hovered, start: startHovered) { tooltip($0) }
            .frame(height: 150)
            .accessibilityLabel(label)
            if !stacked.names.isEmpty { LegendRow(items: stacked.names.map { ($0, color($0)) }) }
        }
    }

    /// The day's series, the biggest first, its total, and how it compares with the average day.
    private func tooltip(_ day: Date) -> some View {
        let rows = stacked.rows.filter { ChartHover.start(of: $0.date) == day && $0.value > 0 }.sorted { $0.value > $1.value }
        let total = rows.reduce(0) { $0 + $1.value }
        var lines: [(color: Color?, label: String, value: String)] = rows.map { (color($0.series), $0.series, format($0.value)) }
        lines.append((nil, "Total", format(total)))
        if let average, average > 0 {
            let change = Int(((total - average) / average * 100).rounded())
            lines.append((nil, "Against the average", change == 0 ? "the same" : "\(change > 0 ? "+" : "−")\(abs(change))%"))
        }
        return ChartTooltip(title: ChartHover.title(day), rows: lines)
    }
}

// MARK: - Heatmap

/// Stage runs by weekday and hour, Monday first: one hue, darker is busier. Exact cells, so not a Chart.
struct OpsHeatmap: View {
    let heat: OpsCharts.Heat
    /// What is hovered at first: the snapshot suite's.
    var startHovered: (day: Int, hour: Int)? = nil
    @State private var hovered: (day: Int, hour: Int)?
    @State private var width: CGFloat = 0

    private static let names = ["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"]
    private static let label: CGFloat = 26, spacing: CGFloat = 2, cell: CGFloat = 12, rowGap: CGFloat = 3

    var body: some View {
        VStack(alignment: .leading, spacing: Self.rowGap) {
            VStack(alignment: .leading, spacing: Self.rowGap) {
                ForEach(0..<7, id: \.self) { day in
                    HStack(spacing: Self.spacing) {
                        Text(Self.names[day]).font(.system(size: 10)).foregroundStyle(.secondary).frame(width: Self.label, alignment: .leading)
                        ForEach(0..<24, id: \.self) { hour in
                            let n = heat.cells[day][hour], on = hovered?.day == day && hovered?.hour == hour
                            RoundedRectangle(cornerRadius: 2, style: .continuous)
                                .fill(n == 0 ? ChartPalette.empty : ChartPalette.accent.opacity(0.25 + 0.75 * Double(n) / Double(max(heat.busiest, 1))))
                                .overlay(RoundedRectangle(cornerRadius: 2, style: .continuous).strokeBorder(Color.primary.opacity(on ? 0.8 : 0), lineWidth: 1.5))
                                .frame(maxWidth: .infinity).frame(height: Self.cell)
                        }
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .contentShape(.rect)
            .onContinuousHover { phase in
                switch phase {
                case .active(let at):
                    // 24 cells and 23 gaps after the day's name: each cell owns the gap that follows it.
                    let found = ChartHover.cell(at: at, origin: CGPoint(x: Self.label + Self.spacing, y: 0),
                                                pitch: CGSize(width: max(1, (width - Self.label) / 24), height: Self.cell + Self.rowGap), rows: 7, columns: 24)
                    let next = found.map { (day: $0.row, hour: $0.column) }
                    if hovered?.day != next?.day || hovered?.hour != next?.hour { hovered = next }
                case .ended:
                    if hovered != nil { hovered = nil }
                }
            }
            Text(caption).font(.system(size: 11)).foregroundStyle(.secondary).frame(height: 14)
        }
        .onAppear { if hovered == nil { hovered = startHovered } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Work by weekday and hour")
        .accessibilityValue(heat.isEmpty ? "No runs" : "Busiest cell \(heat.busiest) runs")
    }

    private var caption: String {
        guard let (day, hour) = hovered else { return heat.isEmpty ? "" : "Hours are UTC. Hover a cell." }
        return "\(Self.names[day]) \(String(format: "%02d", hour)):00 · \(OpsText.count(heat.cells[day][hour], "run"))"
    }
}

// MARK: - Run strip

/// One mark a run, oldest first: passed, needed you, failed. A label says it for VoiceOver and the help.
struct OpsRunStrip: View {
    let outcomes: [OpsRecentRuns.Outcome]
    var markWidth: CGFloat = 8
    var markHeight: CGFloat = 16

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(outcomes.enumerated()), id: \.offset) { _, outcome in
                RoundedRectangle(cornerRadius: 2.5, style: .continuous).fill(Self.color(outcome)).frame(width: markWidth, height: markHeight)
            }
        }
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Last \(outcomes.count) runs")
        .accessibilityValue(summary)
    }

    static func color(_ outcome: OpsRecentRuns.Outcome) -> Color {
        switch outcome {
        case .passed: ChartPalette.good
        case .needsYou: ChartPalette.warning
        case .failed: ChartPalette.critical
        case .unknown: ChartPalette.other
        }
    }

    var summary: String {
        let passed = outcomes.filter { $0 == .passed }.count, needs = outcomes.filter { $0 == .needsYou }.count, failed = outcomes.filter { $0 == .failed }.count
        return outcomes.isEmpty ? "No run yet" : "\(passed) passed · \(needs) needed you · \(failed) failed"
    }
}

/// The strip's key: a color is never the only word.
struct OpsRunLegend: View {
    var body: some View {
        LegendRow(items: [("Passed", ChartPalette.good), ("Needed you", ChartPalette.warning), ("Failed", ChartPalette.critical)])
    }
}

// MARK: - Filter chips

/// A row of filters, each with its count: the one that is chosen is filled. Repos and Compliance use it.
struct OpsFilterChips<Filter: Hashable & Identifiable & RawRepresentable>: View where Filter.RawValue == String {
    let filters: [Filter]
    let counts: [Filter: Int]
    @Binding var selection: Filter

    var body: some View {
        HStack(spacing: 6) {
            ForEach(filters) { filter in
                let on = selection == filter
                Button { selection = filter } label: {
                    Text("\(filter.rawValue) · \(counts[filter] ?? 0)").font(.system(size: 12)).monospacedDigit()
                        .padding(.horizontal, 10).padding(.vertical, 3)
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .background(on ? SettingsTheme.accent : Color.primary.opacity(0.06), in: .capsule)
                }
                .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Empty

/// A card with nothing to draw: why, and one way forward. Never a blank.
struct OpsChartEmpty: View {
    let title: String
    let line: String
    var action: (title: String, run: () -> Void)? = nil

    var body: some View {
        VStack(spacing: 6) {
            Text(title).font(.system(size: 12.5, weight: .semibold))
            Text(line).font(.system(size: 12)).foregroundStyle(GitInk.strong).multilineTextAlignment(.center)
            if let action { Button(action.title, action: action.run).buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)) }
        }
        .frame(maxWidth: .infinity).padding(.vertical, 18)
    }
}
#endif
