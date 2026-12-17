#if !APPSTORE
import Charts
import LunaMachine
import LunaDesign
import SwiftUI

// The Floor's scoreboard: a tile for each size against its time target, a row for each stage's pass rate, and the
// causes behind the time lost. Green and red are states and always come with a symbol and words; the 70% mark is a
// line, so a bar's side of it reads without its colour. Sizes scale with the text size.

/// A bar from 0 to 1 on a track, with an optional mark (the target) drawn across it.
struct OpsScoreBar: View {
    let value: Double
    var mark: Double? = nil
    let ink: Color

    var body: some View {
        let fill = min(1.0, max(0.02, value))
        Chart {
            BarMark(xStart: .value("From", 0.0), xEnd: .value("To", 1.0), y: .value("Row", "bar"), height: .ratio(0.6))
                .foregroundStyle(ChartPalette.track)
            BarMark(xStart: .value("From", 0.0), xEnd: .value("Share", fill), y: .value("Row", "bar"), height: .ratio(0.6))
                .foregroundStyle(ink)
            if let mark {
                RuleMark(x: .value("Target", mark))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .lineStyle(StrokeStyle(lineWidth: 1.5))
            }
        }
        .chartXScale(domain: 0.0...1.0)
        .chartXAxis(.hidden).chartYAxis(.hidden).chartLegend(.hidden)
        .frame(height: 14)
        .accessibilityHidden(true)
    }
}

/// A size's median machine time against its target: the state is a symbol and words beside the number.
struct OpsSizeTileView: View {
    let tile: FloorScoreboard.SizeTile
    @ScaledMetric(relativeTo: .title3) private var big: CGFloat = 20
    @ScaledMetric(relativeTo: .caption) private var small: CGFloat = 11

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(tile.size == "No size" ? tile.size : "Size \(tile.size)").font(.system(size: small)).foregroundStyle(.secondary).lineLimit(1)
            Text(tile.value).font(.system(size: big, weight: .semibold)).monospacedDigit().lineLimit(1).minimumScaleFactor(0.8)
            Text(tile.detail).font(.system(size: small)).monospacedDigit().foregroundStyle(.secondary).lineLimit(2)
            if let word = tile.stateWord {
                Label { Text(word).font(.system(size: small, weight: .medium)) } icon: {
                    Image(systemName: tile.state == .met ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").font(.system(size: small))
                }
                .foregroundStyle(tile.state == .met ? ChartPalette.good : ChartPalette.critical)
                .padding(.top, 2)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 8, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tile.label)
    }
}

/// One row a stage, the most time lost first: its pass rate on a bar with the 70% mark, the median runs a ticket and the time lost.
struct OpsPassRateRows: View {
    let rows: [FloorScoreboard.StageRow]
    /// What is hovered at first: the snapshot suite's.
    var startHovered: String? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .caption) private var small: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption) private var name: CGFloat = 92
    @ScaledMetric(relativeTo: .caption) private var rate: CGFloat = 62
    @ScaledMetric(relativeTo: .caption) private var runs: CGFloat = 58
    @ScaledMetric(relativeTo: .caption) private var lost: CGFloat = 56
    @State private var hovered: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Stage").frame(width: name, alignment: .leading)
                Text("Pass rate").frame(maxWidth: .infinity, alignment: .leading)
                Text("").frame(width: rate)
                Text("Runs / ticket").frame(width: runs, alignment: .trailing)
                Text("Lost").frame(width: lost, alignment: .trailing)
            }
            .font(.system(size: small - 1)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            ForEach(rows) { row in
                let on = hovered == row.id
                HStack(spacing: 8) {
                    Text(row.label).font(.system(size: small, weight: on ? .semibold : .regular)).lineLimit(1).frame(width: name, alignment: .leading)
                    OpsScoreBar(value: row.rate ?? 0, mark: FloorScoreboard.passTarget, ink: ink(row.band)).frame(minWidth: 60)
                    HStack(spacing: 3) {
                        if row.band != .unknown {
                            Image(systemName: row.band == .reached ? "checkmark" : "exclamationmark.triangle.fill").font(.system(size: small - 2, weight: .semibold))
                                .foregroundStyle(ink(row.band))
                        }
                        Text(row.rateText).font(.system(size: small, weight: .medium)).monospacedDigit()
                    }
                    .frame(width: rate, alignment: .trailing)
                    Text(row.runsPerTask).font(.system(size: small)).monospacedDigit().foregroundStyle(.secondary).frame(width: runs, alignment: .trailing)
                    Text(row.lost).font(.system(size: small)).monospacedDigit().frame(width: lost, alignment: .trailing)
                }
                .padding(.vertical, 3).padding(.horizontal, 4)
                .background(on ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 5, style: .continuous))
                .opacity(hovered == nil || on ? 1 : 0.45)
                .hoverRow(row.id)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(row.sentence)
            }
        }
        .rowHover($hovered, start: startHovered)
        .animation(.hover(reduceMotion), value: hovered)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Pass rate by stage, the most time lost first")
    }

    private func ink(_ band: FloorScoreboard.Band) -> Color {
        switch band {
        case .reached: ChartPalette.good
        case .short: ChartPalette.critical
        case .unknown: ChartPalette.other
        }
    }
}

/// The stages that lost the most time, each with its causes by minutes lost.
struct OpsLostTime: View {
    let stages: [FloorScoreboard.LostStage]
    @ScaledMetric(relativeTo: .caption) private var small: CGFloat = 11.5
    @ScaledMetric(relativeTo: .caption) private var name: CGFloat = 138
    @ScaledMetric(relativeTo: .caption) private var count: CGFloat = 34
    @ScaledMetric(relativeTo: .caption) private var time: CGFloat = 76

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(stages) { stage in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(stage.label).font(.system(size: small + 0.5, weight: .semibold))
                        Spacer(minLength: 4)
                        Text("\(stage.lost) lost").font(.system(size: small)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .accessibilityElement(children: .combine)
                    ForEach(stage.causes) { cause in
                        HStack(spacing: 8) {
                            Text(cause.label).font(.system(size: small)).lineLimit(1).frame(width: name, alignment: .leading)
                            OpsScoreBar(value: cause.share, ink: ChartPalette.accent).frame(minWidth: 40)
                            Text("\(cause.count)×").font(.system(size: small, weight: .medium)).monospacedDigit().frame(width: count, alignment: .trailing)
                            Text(cause.minutes).font(.system(size: small)).monospacedDigit().foregroundStyle(.secondary).frame(width: time, alignment: .trailing)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(cause.sentence)
                    }
                    if let more = stage.more { Text(more).font(.system(size: small - 1)).foregroundStyle(.secondary) }
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel("\(stage.label), \(stage.lost) in runs that did not pass")
            }
        }
    }
}

/// The helper calls of each stage family, as pills.
struct OpsHelperCalls: View {
    let rows: [FloorScoreboard.HelperRow]

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("Helper calls").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize()
            WrapLayout(spacing: 6) {
                ForEach(rows) { row in
                    OpsPill(label: "\(row.label) · \(row.calls) · \(row.failed)", value: row.cost).fixedSize()
                        .accessibilityElement(children: .ignore).accessibilityLabel(row.sentence)
                }
            }
        }
    }
}
#endif
