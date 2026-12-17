#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// Running: the tickets a stage runs on now, as the board's stream keeps them. The pool in pills, a timeline of how long
/// each has run, then one card a ticket: its stage among the pipeline's, what it does now, where Build is, what it spent
/// of its ceiling, and its log. j/k walk the cards, ↩ or L opens the log.
struct RunningView: View {
    let window: MachineWindow

    var body: some View {
        // Elapsed times move on their own; a minute's step is all they show.
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            content(now: window.now())
        }
    }

    private func content(now: Date) -> some View {
        let rows = window.runningRows
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MachineAwayCard(window: window, problem: nil, noun: "Running", readAt: nil)
                pills(rows)
                if rows.isEmpty {
                    MachineCardBox(title: "Now") {
                        OpsChartEmpty(title: window.query.isEmpty ? "Nothing runs now" : "No running ticket matches",
                                      line: "A ticket shows here while a stage runs on it, from Plan to the Ship watch.",
                                      action: window.query.isEmpty ? ("Open Backlog", { window.view = .backlog }) : nil)
                    }
                } else {
                    timeline(rows, now: now)
                    ForEach(rows) { RunningCard(window: window, row: $0, now: now) }
                }
            }
            .padding(16)
        }
    }

    /// The pool and the queue, from the Floor's read.
    private func pills(_ rows: [RunningBoard.Row]) -> some View {
        let pool = window.ops.floor.value?.health?.pool, queued = window.ops.floor.value?.week?.tasks?.queued
        let spent = rows.compactMap(\.spentUsd).reduce(0, +)
        return HStack(spacing: 6) {
            OpsPill(label: "running", value: "\(window.runningCount)")
            if let pool {
                HStack(spacing: 8) {
                    Text("\(pool.active) of \(pool.max)").font(.system(size: 13, weight: .semibold)).monospacedDigit()
                    Text("slots").font(.system(size: 11)).foregroundStyle(.secondary)
                    InspectorMeter(fraction: pool.max > 0 ? Double(pool.active) / Double(pool.max) : 0, warn: pool.active >= pool.max).frame(width: 60)
                }
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Color.primary.opacity(0.06), in: .capsule)
                .accessibilityElement(children: .ignore).accessibilityLabel("\(pool.active) of \(pool.max) slots in use")
                if pool.draining { OpsPill(label: "taking no new work", value: "Draining", waits: true) }
            }
            if let queued { OpsPill(label: "queued", value: "\(queued)") }
            if spent > 0 { OpsPill(label: "spent so far", value: OpsNumbers.dollars(spent)) }
            Spacer(minLength: 0)
        }
    }

    /// One bar a ticket, from its stage's start to now, colored by its stage, on one time scale.
    private func timeline(_ rows: [RunningBoard.Row], now: Date) -> some View {
        let bars = RunningBoard.bars(rows, now: now), stages = RunningStage.all
        return MachineCardBox(title: "Now", trailing: { Text("since each stage started") }) {
            if bars.isEmpty {
                Text("This Harness doesn't say when a stage started. Update it to see the timeline.").foregroundStyle(.secondary)
            } else {
                RunningTimeline(bars: bars, now: now, picked: window.pick) { window.pick($0) }
                LegendRow(items: stages.filter { s in bars.contains { $0.stage == s.name } }.map { ($0.name, $0.color) })
            }
        }
    }
}

/// Rows on one time scale, from the earliest start to now: each bar starts when its stage did and ends now.
struct RunningTimeline: View {
    let bars: [RunningBoard.Bar]
    let now: Date
    let picked: String?
    let pick: (String) -> Void
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let earliest = bars.map(\.start).min() ?? now, span = max(60, now.timeIntervalSince(earliest))
        VStack(alignment: .leading, spacing: 6) {
            ForEach(bars) { bar in
                Button { pick(bar.id) } label: {
                    HStack(spacing: 8) {
                        Text(bar.label).font(.system(size: 11, design: .monospaced)).lineLimit(1).frame(width: 84, alignment: .leading)
                        GeometryReader { g in
                            let x = g.size.width * bar.start.timeIntervalSince(earliest) / span
                            RoundedRectangle(cornerRadius: 3, style: .continuous).fill(RunningStage.color(named: bar.stage))
                                .frame(width: max(4, g.size.width - x)).offset(x: min(x, g.size.width - 4))
                                .overlay(alignment: .topLeading) {
                                    if hovered == bar.id {
                                        ChartTooltip(title: bar.label, rows: [
                                            (RunningStage.color(named: bar.stage), "Stage", bar.stage),
                                            (nil, "Started", bar.start.formatted(date: .omitted, time: .shortened)),
                                            (nil, "Running for", RunningBoard.elapsed(bar.start, now: now) ?? ""),
                                        ])
                                        .fixedSize()
                                        .offset(x: max(0, min(x, g.size.width - 170)), y: 16)
                                        .allowsHitTesting(false)
                                    }
                                }
                        }
                        .frame(height: 12)
                        Text(RunningBoard.elapsed(bar.start, now: now) ?? "").font(.system(size: 10.5)).monospacedDigit().foregroundStyle(.secondary)
                            .frame(width: 56, alignment: .trailing)
                    }
                    .padding(.vertical, 2).padding(.horizontal, 4)
                    .background(hovered == bar.id ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 5, style: .continuous))
                    .opacity((hovered ?? picked) == nil || (hovered ?? picked) == bar.id ? 1 : 0.45)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .zIndex(hovered == bar.id ? 1 : 0)
                .onHover { inside in if inside { hovered = bar.id } else if hovered == bar.id { hovered = nil } }
                .accessibilityLabel("\(bar.label), \(bar.stage), \(RunningBoard.elapsed(bar.start, now: now) ?? "")")
            }
            HStack(spacing: 0) {
                Text(earliest.formatted(date: .omitted, time: .shortened))
                Spacer(minLength: 8)
                Text("now")
            }
            .font(.system(size: 10.5)).foregroundStyle(.tertiary)
            .padding(.leading, 96).padding(.trailing, 68)
        }
        .padding(.top, 6)
        .animation(Motion.press(reduceMotion), value: hovered)
    }
}

/// A stage's color on the timeline and its pill; the order is the pipeline's.
@MainActor
enum RunningStage {
    static var all: [(name: String, color: Color)] {
        RunningBoard.steps.enumerated().map { i, column in (column.rawValue, i < ChartPalette.series.count ? ChartPalette.series[i] : ChartPalette.accent) }
            + [(MachineColumn.triage.rawValue, ChartPalette.other), (MachineColumn.intake.rawValue, ChartPalette.other)]
    }

    static func color(_ column: MachineColumn) -> Color { color(named: column.rawValue) }
    static func color(named name: String) -> Color { all.first { $0.name == name }?.color ?? ChartPalette.other }
}

/// One running ticket: its stage pill, key and title, how long it has run, the pipeline's steps with its own lit,
/// what it does now, Build's slices, the Ship watch's word and its spend against its ceiling.
struct RunningCard: View {
    let window: MachineWindow
    let row: RunningBoard.Row
    let now: Date
    @State private var hovered = false

    var body: some View {
        let on = window.pick == row.id, tint = RunningStage.color(row.column)
        Button { window.pick(row.id) } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(row.column.rawValue.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.4)
                        .foregroundStyle(tint).padding(.horizontal, 7).padding(.vertical, 2)
                        .background(tint.opacity(0.15), in: .capsule)
                    if let key = row.key { Text(key).font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary) }
                    Text(row.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 6)
                    if let elapsed = RunningBoard.elapsed(row.since, now: now) {
                        Label(elapsed, systemImage: "clock").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary).labelStyle(.titleAndIcon)
                    }
                    Button("Log") { window.openLog(task: row.id, title: row.title) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 22, size: 11.5))
                }
                steps
                VStack(alignment: .leading, spacing: 6) {
                    if let activity = row.activity {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "arrow.forward.circle").font(.system(size: 11)).foregroundStyle(tint).accessibilityHidden(true)
                            Text(activity).font(.system(size: 12)).lineLimit(2)
                            if let at = row.activityAt { Text(GitInbox.age(at, now: now)).font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize() }
                        }
                    }
                    if let wait = row.wait {
                        HStack(spacing: 6) {
                            Image(systemName: wait.ready ? "checkmark.circle.fill" : "hourglass").font(.system(size: 11))
                                .foregroundStyle(wait.ready ? ChartPalette.good : InspectorInk.approval).accessibilityHidden(true)
                            Text(wait.ready ? "Ready to merge" : "Waiting: \(wait.why)").font(.system(size: 12)).lineLimit(2)
                        }
                    }
                    HStack(spacing: 16) {
                        if let phase = row.phase { meter("Slice \(min(phase.n + 1, phase.of)) of \(phase.of)", phase.of > 0 ? Double(phase.n) / Double(phase.of) : 0, note: phase.name) }
                        if let spend = RunningBoard.spend(row) {
                            meter("\(OpsNumbers.dollars(row.spentUsd ?? 0)) of \(OpsNumbers.dollars(row.ceilingUsd))", spend, warn: spend >= 0.8, note: "spent of its ceiling")
                        } else if let spent = row.spentUsd {
                            Text("\(OpsNumbers.dollars(spent)) spent").font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                if let project = row.project { Text(project).font(.system(size: 11)).foregroundStyle(.tertiary) }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(on ? SettingsTheme.accent.opacity(0.10) : hovered ? SettingsTheme.tile : Color.primary.opacity(0.035), in: .rect(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .leading) { UnevenRoundedRectangle(topLeadingRadius: 10, bottomLeadingRadius: 10).fill(tint).frame(width: 3) }
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(on ? SettingsTheme.accent : SettingsTheme.cardStroke, lineWidth: on ? 1.5 : 1))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    /// The pipeline's stages: those behind it filled, its own lit and named, those ahead empty.
    private var steps: some View {
        let at = RunningBoard.step(row.column)
        return HStack(spacing: 4) {
            ForEach(Array(RunningBoard.steps.enumerated()), id: \.offset) { i, column in
                let done = at.map { i < $0 } ?? false, current = at == i
                VStack(alignment: .leading, spacing: 3) {
                    Capsule().fill(current ? RunningStage.color(column) : done ? RunningStage.color(column).opacity(0.45) : ChartPalette.track).frame(height: 4)
                    Text(column.rawValue).font(.system(size: 10, weight: current ? .semibold : .regular))
                        .foregroundStyle(current ? Color.primary : done ? Color.secondary : Color.secondary.opacity(0.6))
                }
                .frame(maxWidth: .infinity)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Stage \(row.column.rawValue)" + (at.map { ", \($0 + 1) of \(RunningBoard.steps.count)" } ?? ""))
    }

    private func meter(_ title: String, _ fraction: Double, warn: Bool = false, note: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(title).font(.system(size: 11.5, weight: .medium)).monospacedDigit()
                Text(note).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            InspectorMeter(fraction: fraction, warn: warn).frame(maxWidth: 220)
        }
    }
}

/// The running ticket in focus: its facts and its log.
struct RunningInspector: View {
    let window: MachineWindow
    let row: RunningBoard.Row

    var body: some View {
        MachineInspectorFrame(window: window, id: row.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text(row.key ?? "Running").font(.system(size: 11.5, design: .monospaced)).foregroundStyle(.secondary)
                Text(row.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
            }
        } cards: {
            MachineCardBox(title: "Now") {
                MachineFact("Stage", row.column.rawValue)
                if let since = row.since { MachineFact("Started", since.formatted(date: .omitted, time: .shortened) + " · " + (RunningBoard.elapsed(since, now: window.now()) ?? "")) }
                if let activity = row.activity { MachineFact("Doing", activity) }
                if let phase = row.phase { MachineFact("Build", "\(phase.n) of \(phase.of) slices · \(phase.name)") }
                if let wait = row.wait { MachineFact("Ship watch", wait.ready ? "Ready to merge" : wait.why, tone: wait.ready ? .finished : .approval) }
                MachineFact("Spent", OpsNumbers.dollars(row.spentUsd) + (row.ceilingUsd.map { " of \(OpsNumbers.dollars($0))" } ?? ""))
                if let project = row.project { MachineFact("Project", project) }
            }
        }
    }
}
#endif
