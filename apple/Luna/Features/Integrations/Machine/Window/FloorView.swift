#if !APPSTORE
import LunaMachine
import LunaDesign
import SwiftUI
import BuddyEngine

/// The Floor: the numbers over the range, by repository and by engine, how stages and gates spread, how runs end,
/// and the machine's pool. What runs now is the Running view's. ⇥ focuses a repository.
struct FloorView: View {
    let window: MachineWindow

    var body: some View {
        let floor = window.ops.floor
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                MachineAwayCard(window: window, problem: floor.problem, noun: floor.value == nil ? "The Floor" : "Part of the Floor", readAt: floor.readAt)
                if let value = floor.value {
                    let m = metrics(value)
                    tiles(value)
                    flow(m)
                    scoreboard(m)
                    charts(value)
                    pair { quality(value) } and: { runs(value) }
                    pair { stageTimes(m); firstPass(m) } and: { gates(m); perTicket(m); pool(value) }
                    engines(value)
                    reasons(m)
                    repos
                    hours(value)
                } else if floor.problem == nil, window.ops.away == nil {
                    Text("Reading…").font(.system(size: 12)).foregroundStyle(.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(16)
            .hoverCardHost()
        }
    }

    /// The range's numbers; the other range's when this one wasn't read.
    private func metrics(_ floor: MachineOpsDomain.Floor) -> OpsMetrics? {
        (window.ops.range == 7 ? floor.week : floor.month) ?? floor.week ?? floor.month
    }

    /// Two columns of cards that end level: the shorter column's cards grow. One column when the window is narrow.
    private func pair<A: View, B: View>(@ViewBuilder _ a: () -> A, @ViewBuilder and b: () -> B) -> some View {
        let a = a(), b = b()
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 12) {
                VStack(spacing: 12) { a }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                VStack(spacing: 12) { b }.frame(minWidth: 340, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            }
            .fixedSize(horizontal: false, vertical: true)
            VStack(spacing: 12) { a; b }
        }
    }

    /// A Floor card: it fills its column, and its chart keeps a gap under the title.
    private func card<T: View, C: View>(_ title: String, @ViewBuilder trailing: @escaping () -> T, @ViewBuilder content: @escaping () -> C) -> some View {
        MachineCardBox(title: title, fills: true, trailing: trailing) {
            VStack(alignment: .leading, spacing: 6) { content() }.padding(.top, 6)
        }
    }

    // MARK: Tiles

    private func tiles(_ floor: MachineOpsDomain.Floor) -> some View {
        let range = window.ops.range
        let tiles = OpsCharts.tiles(metrics: range == 7 ? floor.week : floor.month, series: floor.series, range: range)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { ForEach(tiles) { OpsTileView(tile: $0).frame(minWidth: 130) } }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 130), spacing: 8)], spacing: 8) { ForEach(tiles) { OpsTileView(tile: $0) } }
        }
    }

    // MARK: Flow

    /// The range's counts as pills.
    @ViewBuilder private func flow(_ m: OpsMetrics?) -> some View {
        let pills = FloorCharts.flow(m)
        if !pills.isEmpty { OpsPillRow(pills: pills) }
    }

    // MARK: Scoreboard

    /// Time to a pull request against its targets, each stage's pass rate and where the time is lost. An older Harness says so; no run says so too.
    @ViewBuilder private func scoreboard(_ m: OpsMetrics?) -> some View {
        let range = window.ops.range
        switch FloorScoreboard.showing(m) {
        case .hidden:
            EmptyView()
        case .older:
            card("Scoreboard", trailing: { EmptyView() }) {
                OpsChartEmpty(title: "No scoreboard yet", line: "This Harness sends no scoreboard. Update it to see time to a pull request, and where runs are lost.")
            }
        case .empty:
            card("Scoreboard", trailing: { Text("\(range) days") }) { Text("No run in the last \(range) days to score").foregroundStyle(.secondary) }
        case .board:
            if let board = m?.scoreboard {
                let sizes = FloorScoreboard.sizeTiles(board), stages = FloorScoreboard.stageRows(board)
                let lost = FloorScoreboard.lostStages(board), helpers = FloorScoreboard.helperRows(board)
                if !sizes.isEmpty || board.timeToPr.open > 0 {
                    card("Time to a pull request", trailing: { Text("median machine time · \(range) days") }) {
                        if sizes.isEmpty { Text("No pull request opened in \(range) days").foregroundStyle(.secondary) }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 170), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                            ForEach(sizes) { OpsSizeTileView(tile: $0) }
                        }
                        if let open = FloorScoreboard.openLine(board.timeToPr.open) { Text(open).font(.system(size: 11)).foregroundStyle(.secondary) }
                    }
                }
                if !stages.isEmpty || !lost.isEmpty {
                    pair {
                        card("Pass rate by stage", trailing: { Text("mark at \(OpsNumbers.percent(FloorScoreboard.passTarget)) · \(range) days") }) {
                            if stages.isEmpty { Text("No run yet").foregroundStyle(.secondary) } else { OpsPassRateRows(rows: stages) }
                        }
                    } and: {
                        card("Where the time is lost", trailing: { Text("most lost first · \(range) days") }) {
                            if lost.isEmpty { Text("No run lost time").foregroundStyle(.secondary) } else { OpsLostTime(stages: lost) }
                        }
                    }
                }
                if !helpers.isEmpty { OpsHelperCalls(rows: helpers) }
            }
        }
    }

    // MARK: Charts

    /// Closed a day by repository, and spend a day by engine, over the range, each with its average day. Without a series: why, never a blank card.
    @ViewBuilder private func charts(_ floor: MachineOpsDomain.Floor) -> some View {
        let range = window.ops.range
        if let series = floor.series {
            let days = Array(series.compare(range: range).current)
            if days.isEmpty || series.compare(range: range).isEmpty {
                card("History", trailing: { EmptyView() }) {
                    OpsChartEmpty(title: "No runs in the last \(range) days",
                                  line: "Charts appear after the Harness finishes its first ticket. Start one from the Backlog.",
                                  action: ("Open Backlog", { window.view = .backlog }))
                }
            } else {
                let closed = OpsCharts.closedByRepo(days), spend = OpsCharts.spendByEngine(days)
                pair { closedCard(closed, range) } and: { spendCard(spend, range) }
            }
        } else {
            card("History", trailing: { EmptyView() }) {
                OpsChartEmpty(title: "No history yet", line: "This Harness sends totals only. Update it to see each day, and how each number changed.")
            }
        }
    }

    private func closedCard(_ stacked: OpsCharts.Stacked, _ range: Int) -> some View {
        card("Closed a day", trailing: { Text("by repository · \(range) days") }) {
            OpsStackedDays(stacked: stacked, format: { "\(Int($0.rounded()))" }, average: FloorCharts.dailyMean(stacked), label: "Closed tickets a day by repository")
        }
    }

    private func spendCard(_ stacked: OpsCharts.Stacked, _ range: Int) -> some View {
        card("Spent a day", trailing: { Text("by engine · \(range) days") }) {
            OpsStackedDays(stacked: stacked, format: { OpsNumbers.dollars($0) }, average: FloorCharts.dailyMean(stacked), label: "Spend a day by engine")
        }
    }

    // MARK: Quality and runs

    /// First pass a day with its average, and what escalated, on the same days.
    private func quality(_ floor: MachineOpsDomain.Floor) -> some View {
        let q = FloorCharts.quality(floor.series.map { Array($0.compare(range: window.ops.range).current) } ?? [])
        return card("Quality a day", trailing: { Text(q.escalated > 0 ? "\(q.escalated) escalated · \(window.ops.range) days" : "\(window.ops.range) days") }) {
            if q.days.isEmpty { Text("No day to show").foregroundStyle(.secondary) } else { OpsQualityChart(days: q.days, mean: q.mean) }
        }
    }

    /// The last runs placed by start and duration, and the strip of how each ended.
    private func runs(_ floor: MachineOpsDomain.Floor) -> some View {
        let points = FloorCharts.runPoints(floor.recent)
        return card("Recent runs", trailing: { Text("last \(floor.recent.count)") }) {
            if floor.recent.isEmpty {
                Text("No run yet").foregroundStyle(.secondary)
            } else {
                if !points.isEmpty { OpsRunScatter(points: points) }
                OpsRunStrip(outcomes: floor.recent.map(\.outcome), markWidth: 7, markHeight: 10)
            }
        }
    }

    // MARK: Stages and gates

    private func stageTimes(_ m: OpsMetrics?) -> some View {
        let spreads = FloorCharts.stages(m)
        return card("Time in each stage", trailing: { Text("\(window.ops.range) days") }) {
            if spreads.isEmpty { Text("No run yet").foregroundStyle(.secondary) } else { OpsRangeBars(spreads: spreads, label: "Time in each stage, median and p90") }
        }
    }

    private func gates(_ m: OpsMetrics?) -> some View {
        let spreads = FloorCharts.gates(m)
        return card("Waits for you", trailing: {
            if let m, m.gatesAnswered > 0 { Text("\(OpsNumbers.percent(m.gatesWithinSla)) of \(m.gatesAnswered) in time") }
        }) {
            if spreads.isEmpty { Text("No gate answered in this range").foregroundStyle(.secondary) } else { OpsRangeBars(spreads: spreads, label: "How long each gate waited for you, median and p90") }
        }
    }

    // MARK: First pass and per ticket

    private func firstPass(_ m: OpsMetrics?) -> some View {
        let rates = FloorCharts.firstPass(m)
        return card("First pass", trailing: { Text("runs that passed the first time") }) {
            if rates.isEmpty { Text("No run yet").foregroundStyle(.secondary) } else { OpsRateBars(rates: rates, label: "First pass by stage") }
        }
    }

    private func perTicket(_ m: OpsMetrics?) -> some View {
        card("A ticket", trailing: { Text("median, and p90") }) {
            HStack(alignment: .top, spacing: 8) {
                ForEach(FloorCharts.spreads(m)) { OpsSpreadTileView(tile: $0) }
            }
        }
    }

    // MARK: Why they escalated

    @ViewBuilder private func reasons(_ m: OpsMetrics?) -> some View {
        let reasons = FloorCharts.reasons(m?.reasons ?? [])
        if !reasons.isEmpty {
            card("Why they escalated", trailing: { Text(OpsNumbers.percent(m?.escalationRate) + " escalated") }) {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 280), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                    ForEach(reasons) { OpsReasonCard(reason: $0) }
                }
            }
        }
    }

    // MARK: Work by hour

    @ViewBuilder private func hours(_ floor: MachineOpsDomain.Floor) -> some View {
        let heat = OpsCharts.heat(floor.series?.hours ?? [])
        if !heat.isEmpty {
            card("When work runs", trailing: { Text("weekday × hour") }) { OpsHeatmap(heat: heat) }
        }
    }

    // MARK: The pool

    private func pool(_ floor: MachineOpsDomain.Floor) -> some View {
        let off = window.ops.offline
        return card("Slots", trailing: {
            if let health = floor.health { MachineTag(text: health.ok ? "Working" : "Can't work", tone: health.ok ? .finished : .error) }
        }) {
            if let pool = floor.health?.pool {
                HStack(spacing: 10) {
                    InspectorMeter(fraction: pool.max > 0 ? Double(pool.active) / Double(pool.max) : 0)
                    Text("\(pool.active) of \(OpsText.count(pool.max, "slot"))").monospacedDigit().foregroundStyle(.secondary).fixedSize()
                    HStack(spacing: 2) {
                        InspectorIconButton(symbol: "minus", help: "One slot less…") { window.desk.ask(window.slotsPrompt(pool.max - 1)) }.disabled(off != nil || pool.max <= 1)
                        InspectorIconButton(symbol: "plus", help: "One slot more…") { window.desk.ask(window.slotsPrompt(pool.max + 1)) }.disabled(off != nil)
                    }
                }
                HStack(spacing: 8) {
                    Text(pool.draining ? "Taking no new work: what runs finishes, the queue waits" : "Takes work from the queue").font(.system(size: 11.5))
                        .foregroundStyle(pool.draining ? InspectorInk.approval : Color.secondary).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    if pool.draining {
                        Button("Resume") { window.resumeWork() }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(off != nil)
                    } else {
                        Button("Drain…") { window.desk.ask(window.drainPrompt) }.buttonStyle(InspectorButtonStyle(tone: .grey, height: 24)).disabled(off != nil)
                    }
                }
                .help(off.map { "Off: \($0)" } ?? ":slots 3, :drain, :resume")
                ForEach(pool.latched, id: \.owner) { latch in
                    Text("\(OpsText.words(latch.owner))'s usage window is spent; its queued work waits until \(MachineTime.date(latch.until)?.formatted(date: .omitted, time: .shortened) ?? "it opens")")
                        .font(.system(size: 11.5)).foregroundStyle(InspectorInk.approval).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Not read").foregroundStyle(.secondary)
            }
            ForEach(floor.health?.problems ?? [], id: \.self) { problem in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).foregroundStyle(InspectorInk.removed).accessibilityHidden(true)
                    Text(problem).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let keys = floor.health?.notInForce, !keys.isEmpty {
                Text("Set and not in force: \(keys.joined(separator: ", "))").font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            GitSheetFailure(text: window.ops.refusals["pool"])
        }
    }

    // MARK: Engines

    private func engines(_ floor: MachineOpsDomain.Floor) -> some View {
        let rows = OpsEngineRow.rows(floor.byEngine, floor.engines)
        return card("Engines", trailing: { Text("7 days · this month") }) {
            if rows.isEmpty { Text("The Harness doesn't report engines").foregroundStyle(.secondary) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 8, alignment: .top)], alignment: .leading, spacing: 8) {
                ForEach(rows) { row in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Circle().fill(row.off != nil ? InspectorInk.state(.idle) : row.atCap ? InspectorInk.state(.error) : InspectorInk.state(.finished)).frame(width: 7, height: 7).accessibilityHidden(true)
                            Text(row.name).font(.system(size: 12, weight: .semibold)).lineLimit(1)
                            Spacer(minLength: 4)
                            if let runs = row.runs { Text(OpsNumbers.dollars(runs.costUsd)).font(.system(size: 12, weight: .medium)).monospacedDigit() }
                        }
                        if let runs = row.runs {
                            WrapLayout(spacing: 4) {
                                OpsPill(label: "runs", value: "\(runs.stageRuns)").fixedSize()
                                OpsPill(label: "first pass", value: OpsNumbers.percent(runs.firstPassRate)).fixedSize()
                                if runs.escalations > 0 { OpsPill(label: "escalated", value: "\(runs.escalations)", waits: true).fixedSize() }
                            }
                        }
                        if let off = row.off {
                            Text(off).font(.system(size: 11)).foregroundStyle(InspectorInk.approval).lineLimit(2).help(off)
                        } else if let month = row.month {
                            VStack(alignment: .leading, spacing: 3) {
                                if let fraction = row.fraction { InspectorMeter(fraction: fraction, warn: fraction >= 0.8) }
                                Text("this month " + month + (row.atCap ? " · at its cap" : "")).font(.system(size: 10.5)).monospacedDigit()
                                    .foregroundStyle(row.atCap ? InspectorInk.removed : Color.secondary).lineLimit(1)
                            }
                        }
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.035), in: .rect(cornerRadius: 8, style: .continuous))
                }
            }
        }
    }

    // MARK: Repositories

    /// Each repository that did or holds something as a card, the most spent first; the quiet ones by name. A card focuses the Floor on it.
    private var repos: some View {
        let cards = FloorCharts.repoCards(window.floorRepos), every = window.floorPick == nil
        return card("Repositories", trailing: {
            Button { window.focusFloor(nil) } label: {
                Text("Every repository").font(.system(size: 11, weight: every ? .semibold : .regular))
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .foregroundStyle(every ? Color.white : Color.primary)
                    .background(every ? SettingsTheme.accent : Color.primary.opacity(0.06), in: .capsule)
            }
            .buttonStyle(.plain).accessibilityAddTraits(every ? .isSelected : [])
            Text("7 days")
        }) {
            if cards.active.isEmpty { Text("No repository did anything in 7 days").foregroundStyle(.secondary) }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 250), spacing: 10, alignment: .top)], alignment: .leading, spacing: 10) {
                ForEach(cards.active) { card in
                    OpsRepoCardView(card: card, on: window.floorPick?.id == card.id) { window.focusFloor(card.id) }
                }
            }
            if !cards.quiet.isEmpty {
                Text("Quiet in 7 days").font(.system(size: 11)).foregroundStyle(.secondary).padding(.top, 2)
                WrapLayout(spacing: 6) {
                    ForEach(cards.quiet) { row in
                        let on = window.floorPick?.id == row.id
                        Button { window.focusFloor(row.id) } label: {
                            Text(row.name).font(.system(size: 11)).padding(.horizontal, 8).padding(.vertical, 2)
                                .foregroundStyle(on ? Color.white : Color.secondary)
                                .background(on ? SettingsTheme.accent : Color.primary.opacity(0.05), in: .capsule)
                                .fixedSize()
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
    }
}

/// The repository in focus: its image and what waits for approval, its graph, its week.
struct FloorRepoInspector: View {
    let window: MachineWindow
    let pick: OpsFloorRepo

    var body: some View {
        MachineInspectorFrame(window: window, id: pick.id) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Repository").font(.system(size: 11.5)).foregroundStyle(.secondary)
                Text(pick.name).font(.system(size: 15, weight: .semibold))
            }
        } cards: {
            if let health = pick.health { RepoHealthCards(window: window, health: health) }
            if let m = pick.metrics {
                MachineCardBox(title: "Its 7 days") {
                    MachineFact("Closed", OpsText.count(m.tasks.closed, "ticket"))
                    MachineFact("Open", "\(m.tasks.open)" + (m.tasks.waitingOnYou > 0 ? " · \(m.tasks.waitingOnYou) need you" : ""))
                    MachineFact("Escalated", OpsNumbers.percent(m.escalationRate))
                    MachineFact("First pass", "\(OpsNumbers.percent(m.firstPassVerifying)) in Verify")
                    MachineFact("Spent", OpsNumbers.dollars(m.costUsd))
                }
            } else {
                Text("No ticket ran here in 7 days.").font(.system(size: 12)).foregroundStyle(.secondary).padding(.horizontal, 4)
            }
        }
    }
}

/// A repository's image, what waits for you there, and its graph: the Floor's and Repos'.
struct RepoHealthCards: View {
    let window: MachineWindow
    let health: RepoHealth

    var body: some View {
        if let pending = health.pending {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "shippingbox").font(.system(size: 12.5)).foregroundStyle(InspectorInk.approval).accessibilityHidden(true)
                    Text(pending.isBase ? "Base image waits for you" : pending.changed ? "Dockerfile changed since you approved" : "Dockerfile waits for you").font(.system(size: 12.5, weight: .semibold))
                }
                Text(verbatim: pending.label).font(.system(size: 11, design: .monospaced)).foregroundStyle(InspectorInk.terminalText).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8).background(InspectorInk.terminal, in: .rect(cornerRadius: 8, style: .continuous))
                Text(pending.warning + ". Until you approve it, it runs on the Harness's own image.").font(.system(size: 11.5)).foregroundStyle(GitInk.strong).fixedSize(horizontal: false, vertical: true)
                if window.view != .floor {
                    Button("Approve…") { if let prompt = window.basePrompt(health) { window.desk.ask(prompt) } }
                        .buttonStyle(InspectorButtonStyle(tone: .tinted)).disabled(window.ops.offline != nil).help(window.ops.offline.map { "Off: \($0)" } ?? "Names the repository and the image first")
                }
            }
            .inspectorCard()
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(InspectorInk.state(.approval), lineWidth: 1.5))
        }
        MachineCardBox(title: "Health") {
            MachineFact("Image", health.imageLine(age: { window.age($0) }), tone: health.failed ? .approval : nil)
            MachineFact("Graph", health.graphLine(age: { window.age($0) }))
            ForEach(health.bounds, id: \.self) { MachineFact("Policy", $0) }
            ForEach(health.notes, id: \.self) { MachineFact("Note", $0) }
        }
    }
}
#endif
