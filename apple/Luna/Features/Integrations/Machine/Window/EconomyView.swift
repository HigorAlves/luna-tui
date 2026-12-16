#if !APPSTORE
import LunaMachine
import LunaDesign
import Charts
import SwiftUI
import BuddyEngine

/// What the machine learned of a repository's token spend: facts, tools, the loop guard, then the cost and the envelopes.
struct EconomyView: View {
    let window: MachineWindow

    var body: some View {
        let rows = window.economyRows
        if window.ops.economyOff {
            MachineEmpty(title: "The economy is off on this Harness", line: "It learns nothing while it is: no fact, no mask, no envelope.").padding(.top, 32)
        } else if window.ops.economyRepo == nil, window.ops.repos.value?.isEmpty == true {
            MachineEmpty(title: "The Harness knows no repository", line: "Its economy is one repository's.").padding(.top, 32)
        } else {
            MachineListFrame(window: window, part: window.ops.economy, noun: "The economy", isEmpty: rows.isEmpty && window.ops.economy.value?.envelopes.isEmpty != false,
                             empty: ("Nothing learned yet", "Import past runs to start from what the Harness already did.")) {
                MachineJobs(window: window, kinds: [.economyImport])
                if let economy = window.ops.economy.value { EconomyCharts(window: window, economy: economy).padding(.bottom, 10) }
                ForEach(Economy.Row.Section.allCases, id: \.self) { section in
                    let here = rows.filter { $0.section == section }
                    if !here.isEmpty {
                        MachineSectionHeader(title: section.rawValue, count: here.count, info: Self.info(section))
                        ForEach(here) { row in
                            MachineRow(window: window, id: row.id, title: row.title, facts: row.detail.isEmpty ? [] : [row.detail], dim: ["dropped", "retired"].contains(row.tag), leadWidth: 72) {
                                MachineTag(text: row.tag, tone: Self.tone(row))
                            } trailing: {
                                if case .guardEvent(let g) = row.kind, let age = window.age(g.at) { Text(age) }
                            }
                        }
                    }
                }
            }
        }
    }

    static func info(_ section: Economy.Row.Section) -> String {
        switch section {
        case .facts: EconomyBoard.factsInfo
        case .tools: EconomyBoard.toolsInfo
        case .guardEvents: EconomyBoard.guardInfo
        }
    }

    nonisolated static func tone(_ row: Economy.Row) -> BotState? {
        switch row.kind {
        case .fact(let f): f.state == "active" ? .finished : f.state == "candidate" ? .working : nil
        case .masked: nil
        case .proposed: .approval
        case .guardEvent(let g): g.action.lowercased() == "stop" ? .error : nil
        }
    }
}

/// What the economy did, drawn: tokens saved and where tokens went, how the facts bore out, what the loop guard did
/// against each pack's envelope, and the tools left out. Each card says what it is for behind its ⓘ.
private struct EconomyCharts: View {
    let window: MachineWindow
    let economy: Economy

    var body: some View {
        let range = window.ops.range
        let series = window.ops.economySeries
        let saved = OpsCharts.saved(series)
        let facts = OpsCharts.facts(series)
        VStack(spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { tiles(saved, series).frame(minWidth: 0) }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) { tiles(saved, series) }
            }
            let pills = EconomyBoard.pills(economy)
            if !pills.isEmpty { OpsPillRow(pills: pills).frame(maxWidth: .infinity, alignment: .leading) }
            pair { split } and: { savedCard(saved, series, range) }
            if facts.contains(where: { $0.value > 0 }) {
                pair { boreOut } and: {
                    card("Facts a day", trailing: { Text("confirmed and contradicted · \(range) days") }) {
                        OpsStackedDays(stacked: .init(rows: facts, names: ["Confirmed", "Contradicted"]), format: { "\(Int($0.rounded()))" }, label: "Facts confirmed and contradicted a day")
                    }
                }
            } else {
                boreOut
            }
            pair { loopGuard } and: { envelopes }
            tools
        }
    }

    /// Two columns of cards that end level; one column when the window is narrow.
    private func pair<A: View, B: View>(@ViewBuilder _ a: () -> A, @ViewBuilder and b: () -> B) -> some View {
        let a = a(), b = b()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) { a }.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                VStack(spacing: 12) { b }.frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) { a; b }
        }
    }

    private func card<T: View, C: View>(_ title: String, info: String? = nil, @ViewBuilder trailing: @escaping () -> T, @ViewBuilder content: @escaping () -> C) -> some View {
        MachineCardBox(title: title, info: info, fills: true, trailing: trailing) {
            VStack(alignment: .leading, spacing: 6) { content() }.padding(.top, 6)
        }
    }

    // MARK: Tiles

    @ViewBuilder private func tiles(_ saved: [(date: Date, tokens: Double)], _ series: OpsEconomySeries?) -> some View {
        let active = economy.rows.filter { if case .fact(let f) = $0.kind { f.state == "active" } else { false } }.count
        let proposed = economy.rows.filter { if case .proposed = $0.kind { true } else { false } }.count
        let dated = series?.days.compactMap(\.contradicted)
        let contradicted = dated?.isEmpty == false ? dated?.reduce(0, +) : nil
        let used = OpsCharts.tokensPerDay(series)
        let usedByDay = Dictionary(grouping: used.rows, by: \.day).sorted { $0.key < $1.key }.map { $0.value.reduce(0) { $0 + $1.value } }
        if saved.isEmpty, !usedByDay.isEmpty {
            OpsTileView(tile: .init(id: "used", label: "Tokens used", value: OpsNumbers.compact(usedByDay.reduce(0, +)), change: nil, risingIs: .neutral, spark: usedByDay, note: "last \(window.ops.range) days"))
        } else {
            OpsTileView(tile: .init(id: "saved", label: "Tokens saved", value: saved.isEmpty ? OpsNumbers.none : OpsNumbers.compact(saved.reduce(0) { $0 + $1.tokens }),
                                    change: nil, risingIs: .good, spark: saved.map(\.tokens), note: "last \(window.ops.range) days"))
        }
        OpsTileView(tile: .init(id: "active", label: "Active facts", value: "\(active)", change: nil, risingIs: .good, spark: [], note: "now"))
        OpsTileView(tile: .init(id: "contradicted", label: "Contradicted", value: contradicted.map { "\($0)" } ?? OpsNumbers.none, change: nil, risingIs: .bad, spark: [], note: "last \(window.ops.range) days"))
        OpsTileView(tile: .init(id: "proposed", label: "Waits on you", value: "\(proposed)", change: nil, risingIs: .bad, spark: [], needsYou: proposed > 0, note: "right now"))
    }

    // MARK: Tokens

    private var split: some View {
        let cost = economy.cost
        return card("Effective tokens", info: EconomyBoard.costInfo, trailing: { Text(cost.overheadLine) }) {
            if cost.exec + cost.overhead > 0 {
                HStack(spacing: 18) {
                    Chart {
                        SectorMark(angle: .value("Tokens", cost.exec), innerRadius: .ratio(0.64), angularInset: 1.5).foregroundStyle(ChartPalette.accent)
                        SectorMark(angle: .value("Tokens", cost.overhead), innerRadius: .ratio(0.64), angularInset: 1.5).foregroundStyle(ChartPalette.other)
                    }
                    .chartLegend(.hidden).frame(width: 124, height: 124)
                    .chartBackground { _ in
                        VStack(spacing: 0) {
                            Text(OpsNumbers.percent(cost.exec / (cost.exec + cost.overhead))).font(.system(size: 16, weight: .semibold)).monospacedDigit()
                            Text("stages").font(.system(size: 10)).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Stages \(OpsNumbers.percent(cost.exec / (cost.exec + cost.overhead))) of effective tokens")
                    VStack(alignment: .leading, spacing: 8) {
                        OpsPill(label: "stages", value: OpsNumbers.compact(cost.exec)).fixedSize()
                        OpsPill(label: "overhead", value: OpsNumbers.compact(cost.overhead)).fixedSize()
                        if cost.overheadUnpriced > 0 {
                            Text("\(OpsText.count(cost.overheadUnpriced, "overhead run")) reported no tokens, so overhead is at least this").font(.system(size: 10.5)).foregroundStyle(.tertiary)
                                .frame(maxWidth: 200, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            } else {
                OpsChartEmpty(title: "No tokens counted yet", line: "They are counted from the runs the Harness learns from.")
            }
        }
    }

    private func savedCard(_ saved: [(date: Date, tokens: Double)], _ series: OpsEconomySeries?, _ range: Int) -> some View {
        let used = OpsCharts.tokensPerDay(series)
        return card(saved.isEmpty ? "Tokens a day" : "Saved a day", trailing: { Text(saved.isEmpty ? "stages and overhead · \(range) days" : "tokens · \(range) days") }) {
            if series == nil {
                OpsChartEmpty(title: "No history yet", line: "This Harness doesn't send the economy day by day.")
            } else if !saved.isEmpty {
                let stacked = OpsCharts.Stacked(rows: saved.map { .init(date: $0.date, day: "\($0.date)", series: "Tokens saved", value: $0.tokens) }, names: ["Tokens saved"])
                OpsStackedDays(stacked: stacked, format: { OpsNumbers.compact($0) }, average: FloorCharts.dailyMean(stacked), label: "Tokens saved a day")
            } else if !used.rows.isEmpty {
                OpsStackedDays(stacked: used, format: { OpsNumbers.compact($0) }, average: FloorCharts.dailyMean(used), label: "Effective tokens a day, stages and overhead")
            } else {
                OpsChartEmpty(title: "No token count", line: "The Harness has no honest count of tokens a day, so none is drawn.")
            }
        }
    }

    // MARK: Facts

    private var boreOut: some View {
        let bars = EconomyBoard.boreOut(economy)
        return card("How facts bore out", info: EconomyBoard.boreOutInfo, trailing: { Text("runs that tested each") }) {
            if bars.isEmpty { Text("No run tested a fact yet").foregroundStyle(.secondary) } else { EconomyFactBars(bars: bars) }
        }
    }

    // MARK: Loop guard and envelopes

    private var loopGuard: some View {
        let marks = EconomyBoard.guardMarks(economy)
        return card("Loop guard", info: EconomyBoard.guardInfo, trailing: { Text("last \(OpsText.count(economy.guardEvents.count, "event"))") }) {
            if marks.isEmpty { Text("The loop guard did nothing here yet").foregroundStyle(.secondary) } else { EconomyGuardLanes(marks: marks) }
        }
    }

    private var envelopes: some View {
        let bars = EconomyBoard.envelopes(economy)
        return card("Envelopes", info: EconomyBoard.envelopeInfo, trailing: { Text("tool calls a run") }) {
            if bars.isEmpty { Text("No pack ran here yet").foregroundStyle(.secondary) } else { EconomyEnvelopeBars(bars: bars) }
        }
    }

    // MARK: Tools

    @ViewBuilder private var tools: some View {
        let packs = EconomyBoard.tools(economy)
        if !packs.isEmpty {
            card("Tools by pack", info: EconomyBoard.toolsInfo, trailing: { Text("left out, and proposed") }) {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(packs) { pack in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(pack.label).font(.system(size: 11.5, weight: .medium)).frame(width: 100, alignment: .leading)
                            WrapLayout(spacing: 6) {
                                ForEach(pack.masked, id: \.self) { unit in
                                    Label(unit, systemImage: "eye.slash").font(.system(size: 11)).foregroundStyle(.secondary)
                                        .padding(.horizontal, 8).padding(.vertical, 3)
                                        .background(Color.primary.opacity(0.06), in: .capsule).fixedSize()
                                        .help("Left out of \(pack.label)'s runs")
                                }
                                ForEach(pack.proposed, id: \.unit) { p in
                                    HStack(spacing: 5) {
                                        Text(OpsText.line(p.unit)).font(.system(size: 11, weight: .semibold))
                                        Text("unused in \(OpsText.count(p.unusedRuns, "run"))").font(.system(size: 10.5))
                                    }
                                    .foregroundStyle(InspectorInk.approval)
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(InspectorInk.approval.opacity(0.12), in: .capsule).fixedSize()
                                    .help("Proposed: unused in \(OpsText.count(p.unusedRuns, "run")) over \(OpsText.count(p.cards, "card")). Pick it below to approve or restore.")
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Each fact a runs tested most: its words, then contradictions to the left of a line and confirmations to the right.
private struct EconomyFactBars: View {
    let bars: [EconomyBoard.FactBar]
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let top = Double(bars.map { max($0.confirmed, $0.contradicted) }.max() ?? 1)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(bars) { f in
                let on = hovered == f.id
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        MachineTag(text: f.state, tone: f.state == "active" ? .finished : f.state == "candidate" ? .working : nil)
                        Text(f.text).font(.system(size: 11.5, weight: on ? .medium : .regular)).lineLimit(1).truncationMode(.tail)
                    }
                    HStack(spacing: 0) {
                        GeometryReader { g in
                            Capsule().fill(ChartPalette.critical.opacity(0.8)).frame(width: f.contradicted > 0 ? max(3, g.size.width * Double(f.contradicted) / top) : 0)
                                .frame(maxWidth: .infinity, alignment: .trailing)
                        }
                        .frame(width: 80, height: 8)
                        Rectangle().fill(Color.secondary.opacity(0.5)).frame(width: 1, height: 12).padding(.horizontal, 3)
                        GeometryReader { g in
                            Capsule().fill(ChartPalette.good.opacity(0.85)).frame(width: f.confirmed > 0 ? max(3, g.size.width * Double(f.confirmed) / top) : 0)
                        }
                        .frame(height: 8)
                        HStack(spacing: 6) {
                            Text("\(f.contradicted)").foregroundStyle(f.contradicted > 0 ? ChartPalette.critical : Color.secondary)
                            Text("\(f.confirmed)").foregroundStyle(f.confirmed > 0 ? ChartPalette.good : Color.secondary)
                        }
                        .font(.system(size: 11, weight: on ? .semibold : .medium)).monospacedDigit().frame(width: 48, alignment: .trailing)
                    }
                }
                .padding(.vertical, 3).padding(.horizontal, 4)
                .background(on ? Color.primary.opacity(0.06) : .clear, in: .rect(cornerRadius: 5, style: .continuous))
                .opacity(hovered == nil || on ? 1 : 0.5)
                .contentShape(.rect)
                .onHover { inside in if inside { hovered = f.id } else if hovered == f.id { hovered = nil } }
                .help(f.text)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(f.text): \(f.state), \(f.confirmed) confirmed, \(f.contradicted) contradicted")
            }
            LegendRow(items: [("Contradicted", ChartPalette.critical), ("Confirmed", ChartPalette.good)])
        }
        .animation(Motion.press(reduceMotion), value: hovered)
    }
}

/// What the loop guard did, one lane an action, each event a dot at its time; hover a dot for its run.
private struct EconomyGuardLanes: View {
    let marks: [EconomyBoard.GuardMark]
    @State private var hovered: String?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static func color(_ action: String) -> Color {
        switch action {
        case "stop": ChartPalette.critical
        case "redirect": ChartPalette.warning
        case "judge": ChartPalette.accent
        default: ChartPalette.other
        }
    }

    var body: some View {
        let first = marks.map(\.date).min() ?? .now, last = marks.map(\.date).max() ?? .now
        let span = max(1, last.timeIntervalSince(first))
        VStack(alignment: .leading, spacing: 8) {
            ForEach(EconomyBoard.actions, id: \.self) { action in
                let here = marks.filter { $0.action == action }
                HStack(spacing: 8) {
                    Text(action.capitalized).font(.system(size: 11.5)).frame(width: 64, alignment: .leading)
                    Text("\(here.count)").font(.system(size: 11, weight: .semibold)).monospacedDigit().foregroundStyle(here.isEmpty ? .tertiary : .secondary).frame(width: 20, alignment: .trailing)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ChartPalette.track).frame(height: 2).frame(maxHeight: .infinity)
                            ForEach(here) { m in
                                let x = marks.count == 1 ? g.size.width / 2 : g.size.width * m.date.timeIntervalSince(first) / span
                                Circle().fill(Self.color(action)).frame(width: hovered == m.id ? 13 : 9, height: hovered == m.id ? 13 : 9)
                                    .position(x: min(max(6, x), g.size.width - 6), y: g.size.height / 2)
                                    .onHover { inside in if inside { hovered = m.id } else if hovered == m.id { hovered = nil } }
                                    .overlay {
                                        if hovered == m.id {
                                            ChartTooltip(title: "\(action.capitalized) · \(m.pack)", rows: [
                                                (nil, "When", m.date.formatted(date: .abbreviated, time: .shortened)),
                                                (nil, "After", OpsText.count(m.calls, "call")),
                                            ] + (m.cause.map { [(nil, "Why", $0)] } ?? []))
                                            .fixedSize()
                                            .position(x: min(max(110, x), g.size.width - 110), y: g.size.height / 2 + 50)
                                            .allowsHitTesting(false)
                                        }
                                    }
                            }
                        }
                    }
                    .frame(height: 16)
                }
                .zIndex(marks.contains { $0.action == action && $0.id == hovered } ? 1 : 0)
            }
            HStack {
                Text(first.formatted(date: .abbreviated, time: .omitted))
                Spacer(minLength: 8)
                Text(last.formatted(date: .abbreviated, time: .omitted))
            }
            .font(.system(size: 10.5)).foregroundStyle(.tertiary).padding(.leading, 100)
        }
        .animation(Motion.press(reduceMotion), value: hovered)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("What the loop guard did")
        .accessibilityValue(EconomyBoard.actions.map { a in "\(marks.filter { $0.action == a }.count) \(a)" }.joined(separator: ", "))
    }
}

/// Each pack's envelope as a bar in calls; a pack still learning shows how many passing runs it has of the ones it needs.
private struct EconomyEnvelopeBars: View {
    let bars: [EconomyBoard.EnvelopeBar]

    var body: some View {
        let top = bars.compactMap(\.calls).max() ?? 0, needed = EconomyBoard.envelopeMinSamples
        VStack(alignment: .leading, spacing: 9) {
            ForEach(bars) { b in
                HStack(spacing: 8) {
                    Text(b.label).font(.system(size: 11.5)).lineLimit(1).frame(width: 100, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Capsule().fill(ChartPalette.track)
                            if let calls = b.calls {
                                Capsule().fill(ChartPalette.accent).frame(width: top > 0 ? max(4, g.size.width * calls / top) : 0)
                            } else {
                                Capsule().fill(ChartPalette.warning.opacity(0.7)).frame(width: max(4, g.size.width * b.learned(of: needed)))
                            }
                        }
                    }
                    .frame(height: 8)
                    Group {
                        if let calls = b.calls {
                            Text("\(OpsNumbers.compact(calls)) calls").foregroundStyle(.primary)
                        } else {
                            Text("learning · \(min(b.samples, needed)) of \(needed) runs").foregroundStyle(.secondary)
                        }
                    }
                    .font(.system(size: 11)).monospacedDigit().frame(width: 140, alignment: .trailing)
                }
                .help(b.calls == nil ? "\(b.label) has \(OpsText.count(b.samples, "passing run")); the guard only records until \(needed)." : "From \(OpsText.count(b.samples, "passing run")).")
            }
        }
    }
}

struct EconomyInspector: View {
    let window: MachineWindow
    let row: Economy.Row

    var body: some View {
        MachineInspectorFrame(window: window, id: row.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text([row.section.rawValue, window.ops.economyRepo?.label].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(row.title).font(.system(size: 15, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                MachineTag(text: row.tag, tone: EconomyView.tone(row))
            }
        } cards: {
            switch row.kind {
            case .fact(let f):
                MachineCardBox(title: "How it bore out") {
                    MachineFact("Learned", "\(f.source) · \(f.family)")
                    MachineFact("Confirmed", OpsText.count(f.confirmations, "time"))
                    MachineFact("Contradicted", OpsText.count(f.contradictions, "time"), tone: f.contradictions > 0 ? .approval : nil)
                    MachineFact("Exercised", OpsText.count(f.exercised, "time"))
                    MachineFact("Fired", OpsText.count(f.fired, "time"))
                }
            case .masked(let pack, let unit):
                MachineCardBox(title: "Left out") { Text("\(pack)'s runs start without \(unit). Restored, it isn't proposed again.").foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true) }
            case .proposed(let pack, _):
                MachineCardBox(title: "Waits on you") {
                    MachineFact("Why", row.detail)
                    MachineFact("Approving", "leaves \(OpsText.list(window.ops.economy.value?.proposed(pack) ?? [])) out of \(pack)'s runs")
                    MachineFact("Restoring", "drops this tool from the proposal")
                }
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(InspectorInk.state(.approval), lineWidth: 1.5))
            case .guardEvent(let g):
                MachineCardBox(title: "What the loop guard did") {
                    MachineFact("Did", g.action)
                    MachineFact("Pack", g.pack)
                    MachineFact("After", OpsText.count(g.calls, "call"))
                    if let cause = g.cause { MachineFact("Cause", cause) }
                    if let failure = g.failure { MachineFact("Failure", failure, tone: .error) }
                    MachineFact("Run", g.runId)
                }
            }
        }
    }
}
#endif
