#if !APPSTORE
import Charts
import LunaMachine
import LunaDesign
import SwiftUI

// The Floor's newer pieces: range bars (median → p90), rate bars, the quality line, the runs scatter, the
// pills and the cards that replace its tables. Marks follow OpsChartParts' rules: a hairline grid, text in
// text colors, a legend on every chart with more than one mark, a hover card; green, amber and red are
// states and always come with a word.

// MARK: - Range bars

/// One row a stage or gate on one scale: a solid bar to the median, a light one on to the p90, the two in words at the
/// end. Rows, not a Chart: the names stay in their own column, and hovering a row says its runs and cost.
struct OpsRangeBars: View {
    let spreads: [FloorCharts.Spread]
    let label: String
    /// What is hovered at first: the snapshot suite's.
    var startHovered: String? = nil
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let top = spreads.map { max($0.p90 ?? $0.median, $0.median) }.max() ?? 0
        VStack(alignment: .leading, spacing: 7) {
            ForEach(spreads) { s in
                let on = hovered == s.id
                HStack(spacing: 8) {
                    Text(s.label).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).frame(width: 118, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            if let p90 = s.p90, p90 > s.median {
                                RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ChartPalette.accent.opacity(0.28)).frame(width: width(p90, top, g.size.width))
                            }
                            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(ChartPalette.accent).frame(width: width(s.median, top, g.size.width))
                        }
                    }
                    .frame(height: 12)
                    Text(words(s)).font(.system(size: 10.5, weight: on ? .medium : .regular)).monospacedDigit()
                        .foregroundStyle(on ? Color.primary : Color.secondary).lineLimit(1).frame(width: 100, alignment: .trailing)
                }
                .padding(.vertical, 2).padding(.horizontal, 4)
                .background(on ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 5, style: .continuous))
                .opacity(hovered == nil || on ? 1 : 0.45)
                .hoverRow(s.id)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(s.label): median \(OpsNumbers.duration(s.median))" + (s.p90.map { ", p90 \(OpsNumbers.duration($0))" } ?? ""))
            }
            LegendRow(items: [("Median", ChartPalette.accent), ("p90", ChartPalette.accent.opacity(0.28))])
                .padding(.top, 2)
        }
        .rowHover($hovered, start: startHovered) { id in
            if let s = spreads.first(where: { $0.id == id }) { ChartTooltip(title: s.label, rows: card(s)) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .animation(.hover(reduceMotion), value: hovered)
    }

    /// The hover card: both numbers, how far the slow ones run past the median, and what the machine adds.
    private func card(_ s: FloorCharts.Spread) -> [(color: Color?, label: String, value: String)] {
        var rows: [(color: Color?, label: String, value: String)] = [(ChartPalette.accent, "Median", OpsNumbers.duration(s.median))]
        if let p90 = s.p90 {
            rows.append((ChartPalette.accent.opacity(0.28), "p90", OpsNumbers.duration(p90)))
            if s.median > 0, p90 > s.median { rows.append((nil, "Slow ones", "\(OpsNumbers.count(p90 / s.median))× the median")) }
        }
        if let runs = s.runs { rows.append((nil, "Runs", "\(runs)")) }
        if let cost = s.costUsd { rows.append((nil, "Spent", OpsNumbers.dollars(cost))) }
        return rows
    }

    private func width(_ value: Double, _ top: Double, _ full: CGFloat) -> CGFloat { top > 0 ? max(3, full * value / top) : 0 }

    private func words(_ s: FloorCharts.Spread) -> String {
        s.p90.map { "\(OpsNumbers.duration(s.median)) · \(OpsNumbers.duration($0))" } ?? OpsNumbers.duration(s.median)
    }

}

// MARK: - Rate bars

/// A share a row, on a 0–100 % track.
struct OpsRateBars: View {
    let rates: [FloorCharts.Rate]
    let label: String
    /// What is hovered at first: the snapshot suite's.
    var startHovered: String? = nil
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(rates) { r in
                let on = hovered == r.id
                HStack(spacing: 8) {
                    Text(r.label).font(.system(size: 11.5, weight: on ? .semibold : .regular)).lineLimit(1).frame(width: 118, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ChartPalette.track)
                            Capsule().fill(ChartPalette.accent).frame(width: max(4, g.size.width * min(1, max(0, r.value))))
                        }
                    }
                    .frame(height: 8)
                    Text(OpsNumbers.percent(r.value)).font(.system(size: 11.5, weight: .medium)).monospacedDigit().frame(width: 40, alignment: .trailing)
                }
                .padding(.vertical, 3).padding(.horizontal, 4)
                .background(on ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 5, style: .continuous))
                .opacity(hovered == nil || on ? 1 : 0.45)
                .hoverRow(r.id)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(r.label): \(OpsNumbers.percent(r.value)) first pass")
            }
        }
        .rowHover($hovered, start: startHovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .animation(.hover(reduceMotion), value: hovered)
        .overlay(alignment: .bottomTrailing) {
            if let r = rates.first(where: { $0.id == hovered }) {
                Text("\(OpsNumbers.percent(r.value)) of \(r.label)'s runs passed the first time; \(OpsNumbers.percent(1 - r.value)) ran again")
                    .font(.system(size: 10.5)).foregroundStyle(.secondary).offset(y: 16).allowsHitTesting(false)
            }
        }
        .padding(.bottom, 14)
    }
}

// MARK: - Quality a day

/// The first-pass rate a day with the range's average, and the escalations a day under it on the same days.
struct OpsQualityChart: View {
    let days: [FloorCharts.QualityDay]
    let mean: Double?
    /// What is hovered at first: the snapshot suite's.
    var startHovered: Date? = nil
    @State private var hovered: Date?

    /// The label column of both plots, so the escalated bars stand under their days.
    private static let labels: CGFloat = 34

    var body: some View {
        let many = days.count > 10, rated = days.filter { $0.firstPass != nil }
        let starts = days.map { ChartHover.start(of: $0.date) }.sorted(), domain = ChartHover.xDomain(days: starts)
        VStack(alignment: .leading, spacing: 6) {
            Chart {
                ForEach(rated) { d in
                    AreaMark(x: .value("Day", ChartHover.middle(of: d.date)), y: .value("First pass", d.firstPass ?? 0))
                        .foregroundStyle(ChartPalette.accent.opacity(0.12)).interpolationMethod(.monotone)
                    LineMark(x: .value("Day", ChartHover.middle(of: d.date)), y: .value("First pass", d.firstPass ?? 0))
                        .foregroundStyle(ChartPalette.accent).lineStyle(StrokeStyle(lineWidth: 1.8, lineJoin: .round)).interpolationMethod(.monotone)
                    PointMark(x: .value("Day", ChartHover.middle(of: d.date)), y: .value("First pass", d.firstPass ?? 0))
                        .foregroundStyle(ChartPalette.accent).symbolSize(hovered == ChartHover.start(of: d.date) ? 70 : 16)
                }
                if let mean {
                    RuleMark(y: .value("Average", mean)).foregroundStyle(Color.secondary).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading, spacing: 2) {
                            Text("average \(OpsNumbers.percent(mean))").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: 0...1)
            .chartYAxis {
                AxisMarks(position: .leading, values: [0, 0.5, 1]) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(SettingsTheme.cardStroke)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(OpsNumbers.percent(v)).frame(width: Self.labels, alignment: .trailing) } }
                }
            }
            .chartXAxis(.hidden)
            .dayHover(days: starts, hovered: $hovered, start: startHovered) { tooltip($0) }
            .frame(height: 120)
            Chart(days) { d in
                BarMark(x: .value("Day", ChartHover.middle(of: d.date)), y: .value("Escalated", d.escalated), width: .fixed(many ? 7 : 18))
                    .foregroundStyle(ChartPalette.critical.opacity(d.escalated == 0 ? 0 : hovered == nil || hovered == ChartHover.start(of: d.date) ? 0.85 : 0.35))
                    .annotation(position: .top, spacing: 1) {
                        if d.escalated > 0 { Text("\(d.escalated)").font(.system(size: 9.5)).monospacedDigit().foregroundStyle(.secondary) }
                    }
            }
            .chartXScale(domain: domain)
            .chartYScale(domain: 0...ChartHover.yTop([Double(days.map(\.escalated).max() ?? 0) * 1.6]))
            .chartYAxis {
                AxisMarks(position: .leading, values: [0]) { _ in AxisValueLabel { Color.clear.frame(width: Self.labels, height: 1) } }
            }
            .chartXAxis { utcDayAxis(starts) }
            .dayHover(days: starts, hovered: $hovered, start: startHovered)
            .frame(height: 48)
            LegendRow(items: [("First pass", ChartPalette.accent), ("Escalated", ChartPalette.critical)])
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("First pass and escalations a day")
        .accessibilityValue(mean.map { "Average first pass \(OpsNumbers.percent($0)), \(days.reduce(0) { $0 + $1.escalated }) escalated" } ?? "No first-pass rate in this range")
    }

    private func tooltip(_ day: Date) -> some View {
        let d = days.first { ChartHover.start(of: $0.date) == day }
        var rows: [(color: Color?, label: String, value: String)] = [(ChartPalette.accent, "First pass", OpsNumbers.percent(d?.firstPass)), (ChartPalette.critical, "Escalated", "\(d?.escalated ?? 0)")]
        if let mean, let rate = d?.firstPass {
            let points = Int(((rate - mean) * 100).rounded())
            rows.append((nil, "Against the average", points == 0 ? "the same" : "\(points > 0 ? "+" : "−")\(abs(points)) points"))
        }
        return ChartTooltip(title: ChartHover.title(day), rows: rows)
    }
}

// MARK: - Runs scatter

/// The last runs: when each started, how long it took, how it ended; a bigger dot cost more.
struct OpsRunScatter: View {
    let points: [FloorCharts.RunPoint]
    /// What is hovered at first: the snapshot suite's.
    var startHovered: String? = nil
    @State private var hovered: String?

    private static let outcomes: [(OpsRecentRuns.Outcome, String, Color)] = [
        (.passed, "Passed", ChartPalette.good), (.needsYou, "Needed you", ChartPalette.warning),
        (.failed, "Failed", ChartPalette.critical), (.unknown, "Unknown", ChartPalette.other),
    ]

    private var scatterDomain: ClosedRange<Date> {
        let range = ChartHover.paddedRange(points.map { $0.date.timeIntervalSince1970 }, by: 0.03)
        return Date(timeIntervalSince1970: range.lowerBound)...Date(timeIntervalSince1970: range.upperBound)
    }

    private static func word(_ o: OpsRecentRuns.Outcome) -> String { outcomes.first { $0.0 == o }?.1 ?? "Unknown" }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Chart(points) { p in
                PointMark(x: .value("Started", p.date), y: .value("Took", p.minutes))
                    .foregroundStyle(by: .value("Outcome", Self.word(p.outcome)))
                    .symbolSize(28 + min(p.costUsd, 5) * 36)
                    .opacity(hovered == nil || hovered == p.id ? 0.9 : 0.3)
            }
            .chartXScale(domain: scatterDomain)
            .chartYScale(domain: 0...ChartHover.yTop(points.map(\.minutes)))
            .chartForegroundStyleScale(domain: Self.outcomes.map(\.1), range: Self.outcomes.map(\.2))
            .chartLegend(.hidden)
            .chartYAxis {
                AxisMarks(position: .leading, values: .automatic(desiredCount: 4)) { value in
                    AxisGridLine(stroke: StrokeStyle(lineWidth: 1)).foregroundStyle(SettingsTheme.cardStroke)
                    AxisValueLabel { if let v = value.as(Double.self) { Text(v == 0 ? "0" : OpsNumbers.duration(v * 60_000)) } }
                }
            }
            .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day().hour()) } }
            .chartOverlay { proxy in
                GeometryReader { geo in
                    if let frame = proxy.plotFrame {
                        let plot = geo[frame]
                        Color.clear.contentShape(Rectangle()).frame(width: plot.width, height: plot.height)
                            .onContinuousHover { phase in
                                switch phase {
                                case .active(let at):
                                    let centers = points.compactMap { p -> (id: String, point: CGPoint)? in
                                        guard let x = proxy.position(forX: p.date), let y = proxy.position(forY: p.minutes) else { return nil }
                                        return (p.id, CGPoint(x: x, y: y))
                                    }
                                    let near = ChartHover.nearest(to: at, in: centers)
                                    if hovered != near { hovered = near }
                                case .ended:
                                    if hovered != nil { hovered = nil }
                                }
                            }
                            .offset(x: plot.minX, y: plot.minY)
                    }
                }
            }
            .frame(height: 150)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Recent runs by start and duration")
            .accessibilityValue(OpsRunStrip(outcomes: points.map(\.outcome)).summary)
            .onAppear { if hovered == nil { hovered = startHovered } }
            HStack(spacing: 14) {
                LegendRow(items: Self.outcomes.dropLast().map { ($0.1, $0.2) })
                Spacer(minLength: 0)
                if let p = points.first(where: { $0.id == hovered }) {
                    Text("\(p.stage) · \(Self.word(p.outcome).lowercased()) · \(OpsNumbers.duration(p.minutes * 60_000)) · \(OpsNumbers.dollars(p.costUsd))")
                        .font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary).lineLimit(1)
                } else {
                    Text("A bigger dot cost more").font(.system(size: 11)).foregroundStyle(.tertiary)
                }
            }
        }
    }
}

// MARK: - Pills

/// A count with its word, in a capsule; amber when it waits on you.
struct OpsPill: View {
    let label: String
    let value: String
    var waits = false

    var body: some View {
        HStack(spacing: 6) {
            Text(value).font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(waits ? InspectorInk.approval : Color.primary)
            Text(label).font(.system(size: 11)).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(waits ? InspectorInk.approval.opacity(0.12) : Color.primary.opacity(0.06), in: .capsule)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value)")
    }
}

/// Pills that wrap to the width they get.
struct OpsPillRow: View {
    let pills: [FloorCharts.Pill]

    var body: some View {
        WrapLayout(spacing: 6) {
            ForEach(pills) { OpsPill(label: $0.label, value: $0.value, waits: $0.waits).fixedSize() }
        }
    }
}

// MARK: - Spread tile

/// A median in big, its p90 under it, and a track that shows where the median sits on the p90.
struct OpsSpreadTileView: View {
    let tile: FloorCharts.SpreadTile

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(tile.label).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(tile.median).font(.system(size: 18, weight: .semibold)).monospacedDigit()
                Text("median").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(ChartPalette.track)
                    if let f = tile.fraction { Capsule().fill(ChartPalette.accent).frame(width: max(4, g.size.width * f)) }
                }
            }
            .frame(height: 6).accessibilityHidden(true)
            Text("p90 \(tile.p90)").font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .inspectorCard(padding: EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(tile.label): median \(tile.median), p90 \(tile.p90)")
    }
}

// MARK: - Reasons

/// Why tickets escalated: one card a reason, its count first, the words cut to two lines (the whole on hover).
struct OpsReasonCard: View {
    let reason: FloorCharts.Reason

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Text("\(reason.count)×").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                .foregroundStyle(InspectorInk.removed)
                .frame(minWidth: 30).padding(.vertical, 3)
                .background(InspectorInk.removed.opacity(0.12), in: .rect(cornerRadius: 6, style: .continuous))
            Text(reason.text).font(.system(size: 11.5)).lineLimit(2).truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
        }
        .padding(8)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8, style: .continuous))
        .help(reason.text)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Repository card

/// A repository's week: its counts as pills, its first pass and escalations, and its share of the spend.
struct OpsRepoCardView: View {
    let card: FloorCharts.RepoCard
    let on: Bool
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text(card.name).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    if let waits = card.waits {
                        Image(systemName: "shippingbox").font(.system(size: 10)).foregroundStyle(InspectorInk.approval).help(waits).accessibilityLabel(waits)
                    }
                    Spacer(minLength: 4)
                    Text(OpsNumbers.dollars(card.spent)).font(.system(size: 12, weight: .medium)).monospacedDigit()
                }
                WrapLayout(spacing: 4) {
                    OpsPill(label: "closed", value: "\(card.closed)").fixedSize()
                    OpsPill(label: "open", value: "\(card.open)").fixedSize()
                    if card.needsYou > 0 { OpsPill(label: "need you", value: "\(card.needsYou)", waits: true).fixedSize() }
                }
                HStack(spacing: 12) {
                    fact("First pass", OpsNumbers.percent(card.firstPass))
                    fact("Escalated", OpsNumbers.percent(card.escalated), warn: (card.escalated ?? 0) >= 0.3)
                }
                VStack(alignment: .leading, spacing: 3) {
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ChartPalette.track)
                            Capsule().fill(ChartPalette.accent).frame(width: card.share > 0 ? max(4, g.size.width * card.share) : 0)
                        }
                    }
                    .frame(height: 5).accessibilityHidden(true)
                    Text("\(OpsNumbers.percent(card.share)) of the spend").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? SettingsTheme.accent.opacity(0.12) : Color.primary.opacity(0.035), in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? SettingsTheme.accent : SettingsTheme.cardStroke, lineWidth: on ? 1.5 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func fact(_ label: String, _ value: String, warn: Bool = false) -> some View {
        HStack(spacing: 4) {
            Text(label).foregroundStyle(.secondary)
            Text(value).monospacedDigit().foregroundStyle(warn ? InspectorInk.removed : Color.primary)
        }
        .font(.system(size: 11))
    }
}
#endif
