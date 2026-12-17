import SwiftUI
import LunaDesign
import BuddyEngine

/// A ritual as a mode of Today, as the Luna UI Study's Rituals draw it: the
/// band becomes the steps, the buddy asks the step's question, the center is
/// the step; Not planned and the day's timeline stay beside it, live, so a
/// choice shows where it lands. Every change is made to your real tasks as you
/// go; leaving keeps them and the step (opening it again comes back to it).
/// ⌘↩ and esc are the ritual's only while it has the keys: never while the
/// inspector beside it (its description's ⌘↩) or a field has them.
struct RitualView<Timeline: View>: View {
    @Environment(IslandState.self) private var island
    let ritual: BoardNavigator.Ritual
    let board: Board
    /// The ritual's day, stamped as it opened (`BoardNavigator.ritualDay`):
    /// a shutdown finished after midnight is the evening's.
    let today: String
    let events: (String) -> [CalendarEventItem]
    let running: Set<UUID>
    let selected: UUID?
    var proposal: DayPlanner.Proposal? = nil
    var onPlanDay: (() -> Void)? = nil
    var onKeep: () -> Void = {}
    var onDiscard: () -> Void = {}
    let onSelect: (UUID) -> Void
    /// A card's one line about now.
    let line: (BoardTask) -> String?
    /// The day's timeline: today's for planning, tomorrow's for the shutdown.
    @ViewBuilder let timeline: (String) -> Timeline

    @Environment(BoardStore.self) private var store
    @Environment(BoardNavigator.self) private var nav
    /// The cards a step is about, as it opened: a card moved on stays in its row, showing where it went.
    @State private var kept: [UUID] = []
    @FocusState private var hasKeys: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var steps: [String] { Rituals.steps(ritual) }
    private var step: Int { min(nav.ritualStep[ritual] ?? 0, steps.count - 1) }
    private var tomorrow: String { BoardLogic.day(today, plus: 1) }
    private var minuteNow: Int { TodayPlan.minute(of: Date()) }

    /// What the shown step reads, worked out once a draw and only for that
    /// step: a streamed reply redraws the window 30 times a second.
    struct Facts {
        /// The day's open cards (carried ones included).
        var todays: [BoardTask] = []
        var review: Rituals.Review? = nil
        var over: (day: String, planned: Int, limit: Int)? = nil
        var agents: (runs: Int, usd: Double)? = nil
    }

    nonisolated static func facts(_ ritual: BoardNavigator.Ritual, step: Int, board: Board, today: String) -> Facts {
        var f = Facts(todays: BoardLogic.tasks(onDay: today, of: board, today: today).filter { !$0.isDone })
        switch (ritual, step) {
        case (.planning, 0): f.review = Rituals.review(board, day: BoardLogic.day(today, plus: -1))
        case (.planning, 2): f.over = Rituals.overThisWeek(board, today: today)
        case (.shutdown, 0):
            f.review = Rituals.review(board, day: today)
            f.agents = Rituals.agents(board, day: today)
        default: break
        }
        return f
    }

    var body: some View {
        let f = Self.facts(ritual, step: step, board: board, today: today)
        VStack(spacing: 0) {
            band
            HStack(spacing: 0) {
                if ritual == .planning {
                    notPlanned.frame(width: TodayView<EmptyView>.notPlannedWidth)
                    Divider()
                }
                center(f).frame(maxWidth: .infinity)
                Divider()
                if ritual == .planning { timeline(today) } else { tomorrowPane }
            }
        }
        // The keys are the ritual's while focus is in it: the inspector's
        // editor or a field elsewhere keeps its own ⌘↩ and esc.
        .focusable().focusEffectDisabled().focused($hasKeys)
        .onKeyPress(phases: .down) { press in
            guard !BoardView.isTyping() else { return .ignored }
            switch Self.key(press.key, command: press.modifiers.contains(.command)) {
            case .next?: next(); return .handled
            case .leave?: leave(); return .handled
            case nil: return .ignored
            }
        }
        .onAppear { hasKeys = true; keep() }
        .onChange(of: step) { _, _ in keep() }
    }

    enum Key: Equatable { case next, leave }

    /// ⌘↩ goes on (or finishes), esc leaves; nothing else is the ritual's.
    nonisolated static func key(_ key: KeyEquivalent, command: Bool) -> Key? {
        if key == .return, command { return .next }
        if key == .escape, !command { return .leave }
        return nil
    }

    // MARK: - The band: the steps, and the way out

    private var band: some View {
        WindowBand {
            Image(systemName: ritual == .planning ? "sunrise" : "moon").font(.system(size: 14)).foregroundStyle(SettingsTheme.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text("\(ritual == .planning ? "Plan the day" : "Shut down") · \(TodayPlan.title(day: today, today: today).replacingOccurrences(of: "Today · ", with: ""))")
                    .font(.system(size: 13, weight: .semibold))
                Text(ritual == .planning ? "Daily planning · ⌘⇧P · changes go to your real tasks as you go"
                                         : "Daily shutdown · what is left goes where you say, nowhere else")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            stepper
            Spacer(minLength: 12)
            Button { leave() } label: {
                HStack(spacing: 6) {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    Text("Leave")
                    ListKeycap("esc")
                }
                .font(.system(size: 12)).padding(.horizontal, 9).frame(height: 26)
                .background(WindowChrome.raised, in: .rect(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help(ritual == .planning ? "Leave: what you chose stays, and ⌘⇧P comes back to this step"
                                      : "Leave: what you moved stays, and Shut down in the band comes back to this step")
        }
    }

    private var stepper: some View {
        HStack(spacing: 4) {
            ForEach(Array(steps.enumerated()), id: \.offset) { i, name in
                Button { go(i) } label: {
                    HStack(spacing: 6) {
                        ZStack {
                            Circle().fill(i < step ? Color(hex: BotState.finished.hex) : i == step ? SettingsTheme.accent : .clear)
                            if i >= step { Circle().strokeBorder(i == step ? .clear : Color.primary.opacity(0.25), lineWidth: 1.3) }
                            if i < step {
                                Image(systemName: "checkmark").font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
                            } else {
                                Text("\(i + 1)").font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(i == step ? AnyShapeStyle(SettingsTheme.onAccent) : AnyShapeStyle(.secondary))
                            }
                        }
                        .frame(width: 16, height: 16)
                        Text(name).font(.system(size: 11.5, weight: i == step ? .semibold : .regular)).lineLimit(1)
                            .foregroundStyle(i == step ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.secondary))
                    }
                    .padding(.horizontal, 9).frame(height: 24)
                    .background(i == step ? SettingsTheme.accentWash : .clear, in: Capsule())
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(i == step ? .isSelected : [])
                if i < steps.count - 1 { Rectangle().fill(Color.primary.opacity(0.15)).frame(width: 14, height: 1) }
            }
        }
        .fixedSize()
    }

    // MARK: - The center: the buddy's question, the step, the keys

    private func center(_ f: Facts) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            say(question(f))
            ScrollView {
                VStack(alignment: .leading, spacing: 10) { content(f) }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 8)
            }
            .scrollIndicators(.never)
            .transition(.opacity)
            .id(step)
            footer
        }
        .padding(.horizontal, 20).padding(.vertical, 16)
        .animation(Motion.fade(reduceMotion), value: step)
    }

    private func say(_ l: Rituals.Line) -> some View {
        HStack(spacing: 12) {
            BuddyPreviewView(buddy: island.buddySettings.buddy, state: .idle).frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(l.question).font(.system(size: 15, weight: .semibold))
                Text(l.detail).font(.system(size: 11.5)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Text(ritual == .planning ? "Leaving keeps what you chose. ⌘⇧P comes back to this step." : "Nothing moves unless you say.")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            Spacer()
            if step > 0 {
                Button("Back") { go(step - 1) }.buttonStyle(InspectorButtonStyle(tone: .grey))
            }
            Button { next() } label: {
                HStack(spacing: 6) { Text(nextTitle); ListKeycap("⌘↩") }
            }
            .buttonStyle(InspectorButtonStyle(tone: .primary))
        }
        .padding(.top, 12)
        .overlay(alignment: .top) { Rectangle().fill(WindowChrome.hairline).frame(height: 1) }
    }

    private var nextTitle: String {
        if step < steps.count - 1 { return steps[step + 1] }
        return ritual == .planning ? "Start the day" : "Shut down"
    }

    // MARK: - Each step

    private func question(_ f: Facts) -> Rituals.Line {
        let b = board
        switch (ritual, step) {
        case (.planning, 0): return Rituals.reviewLine(f.review ?? Rituals.review(b, day: BoardLogic.day(today, plus: -1)))
        case (.planning, 1):
            let m = meetings(today)
            return Rituals.chooseLine(limit: b.settings.workdayMinutes, meetings: m.count, meetingMinutes: m.reduce(0) { $0 + Int($1.endDate.timeIntervalSince($1.startDate) / 60) })
        case (.planning, 2): return Rituals.fitLine(over: f.over, today: today, limit: b.settings.workdayMinutes)
        case (.planning, _): return Rituals.timeboxLine(untimed: f.todays.filter { !TodayPlan.isTimed($0, on: today) }.count)
        case (.shutdown, 0): return Rituals.didLine(f.review ?? Rituals.review(b, day: today))
        case (.shutdown, 1): return Rituals.leftLine(left: left(f).count, tomorrow: capacity(tomorrow))
        case (.shutdown, _):
            return Rituals.tomorrowLine(day: tomorrow, today: today, capacity: capacity(tomorrow), meetings: meetings(tomorrow).count, planningAt: b.settings.planningAt)
        }
    }

    @ViewBuilder private func content(_ f: Facts) -> some View {
        switch (ritual, step) {
        case (.planning, 0): reviewStep(f)
        case (.planning, 1): chooseStep(f.todays)
        case (.planning, 2): fitStep(f.over)
        case (.planning, _): timeboxStep(f.todays)
        case (.shutdown, 0): didStep(f)
        case (.shutdown, 1): leftStep
        case (.shutdown, _): tomorrowStep
        }
    }

    // Plan · 1: what yesterday took, and where what wasn't done goes.
    @ViewBuilder private func reviewStep(_ f: Facts) -> some View {
        let r = f.review ?? Rituals.review(board, day: BoardLogic.day(today, plus: -1))
        heading("Done yesterday")
        if r.done.isEmpty { quiet("Nothing was done yesterday.") }
        ForEach(r.done) { t in meterRow(t) }
        let missed = kept.compactMap { id in board.tasks.first { $0.id == id } }
        if !missed.isEmpty {
            heading("Not done").padding(.top, 4)
            ForEach(missed) { t in
                taskRow(t) {
                    moveChips(t, [("Today", today), ("Tomorrow", tomorrow), ("Not planned", nil)])
                }
            }
        }
        byLabel(r)
    }

    // Plan · 2: today's cards as you choose them, against the workday.
    @ViewBuilder private func chooseStep(_ todays: [BoardTask]) -> some View {
        capacityMeter(today)
        heading("Today", accent: true)
        if todays.isEmpty { quiet("Nothing yet: + Today on anything in Not planned, a template, or drag.") }
        ForEach(todays) { t in
            taskRow(t, time: TodayPlan.timeRange(t, on: today, snap: board.settings.snapMinutes) ?? "No time") {
                if t.estimateMinutes == nil {
                    estimateChips(t)
                } else {
                    iconAct("xmark", help: "Back to Not planned") { store.moveOn(t.id, to: nil) }
                }
            }
        }
    }

    // Plan · 3: the week from today, and what can wait on the day that is over.
    @ViewBuilder private func fitStep(_ over: (day: String, planned: Int, limit: Int)?) -> some View {
        weekStrip(over: over?.day)
        if let o = over {
            heading("On \(Rituals.dayName(o.day, today: today))")
            let next = Rituals.nextWorkday(after: o.day)
            // The day's cards as the strip counts them: today's carried ones too.
            ForEach(BoardLogic.tasks(onDay: o.day, of: board, today: today).filter { !$0.isDone }.sorted { ($0.estimateMinutes ?? 0) > ($1.estimateMinutes ?? 0) }) { t in
                taskRow(t) {
                    moveChips(t, [(Rituals.dayName(next, today: today), next), ("Next week", BoardLogic.day(o.day, plus: 7)), ("Not planned", nil)])
                }
            }
            HStack(spacing: 8) {
                Text("Or keep it all:").font(.system(size: 11.5)).foregroundStyle(.secondary)
                let raised = (o.planned + 14) / 15 * 15
                act("Raise your workday to \(BoardLogic.duration(minutes: raised))", on: false) {
                    var s = board.settings; s.workdayMinutes = raised; store.setSettings(s)
                }
                Spacer()
                Text("Settings → Harness → Tickets & Planner keeps your workday").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }

    // Plan · 4: Plan my day's blocks, and the cards with no time yet.
    @ViewBuilder private func timeboxStep(_ todays: [BoardTask]) -> some View {
        if let p = proposal {
            HStack(spacing: 8) {
                Image(systemName: "sparkles").foregroundStyle(SettingsTheme.accent)
                Text("\(Text("Plan my day").fontWeight(.bold)) · \(p.blocks.count) block\(p.blocks.count == 1 ? "" : "s") · \(BoardLogic.duration(minutes: p.minutes))")
                    .font(.system(size: 11.5)).foregroundStyle(SettingsTheme.accent)
                Spacer()
                Button("Keep") { onKeep() }.buttonStyle(InspectorButtonStyle(tone: .primary, height: 22, size: 11))
                Button("Discard") { onDiscard() }.buttonStyle(InspectorButtonStyle(tone: .plain, height: 22, size: 11))
            }
            .padding(.horizontal, 11).padding(.vertical, 9)
            .background(SettingsTheme.accent.opacity(0.10), in: .rect(cornerRadius: 9, style: .continuous))
        } else if let onPlanDay, todays.contains(where: { !TodayPlan.isTimed($0, on: today) }) {
            Button { onPlanDay() } label: { Label("Plan my day", systemImage: "sparkles") }
                .buttonStyle(InspectorButtonStyle(tone: .grey))
        }
        let blocks = Dictionary(uniqueKeysWithValues: (proposal?.blocks ?? []).map { ($0.taskId, $0) })
        ForEach(todays.sorted { ($0.startMinute ?? 9999, $0.number) < ($1.startMinute ?? 9999, $1.number) }) { t in
            let suggested = blocks[t.id].map { String(format: "%02d:%02d – %02d:%02d", $0.start / 60, $0.start % 60, ($0.start + $0.minutes) / 60 % 24, ($0.start + $0.minutes) % 60) }
            taskRow(t, time: TodayPlan.timeRange(t, on: today, snap: board.settings.snapMinutes) ?? suggested ?? "No time", timeAccent: suggested != nil && !TodayPlan.isTimed(t, on: today)) { EmptyView() }
        }
        Text("Start the day offers the first block's Focus in the notch.").font(.system(size: 11)).foregroundStyle(.secondary)
    }

    // Shut down · 1: what the day took, and what the agents did.
    @ViewBuilder private func didStep(_ f: Facts) -> some View {
        let r = f.review ?? Rituals.review(board, day: today)
        let agents = f.agents ?? Rituals.agents(board, day: today)
        let left = left(f)
        let stillWorking = board.tasks.filter { running.contains($0.id) }.count
        HStack(spacing: 10) {
            stat("Done today", "\(r.done.count)", "\(BoardLogic.duration(minutes: r.actualMinutes)) of work")
            stat("Agents", agents.runs == 1 ? "1 run" : "\(agents.runs) runs",
                 String(format: "$%.2f", agents.usd) + (stillWorking > 0 ? " · \(stillWorking) still working" : ""))
            stat("Left", "\(left.count)", BoardLogic.duration(minutes: BoardLogic.plannedMinutes(left, labels: board.labels)))
        }
        if r.done.isEmpty { quiet("Nothing was marked done today.") }
        ForEach(r.done) { t in meterRow(t) }
        byLabel(r)
    }

    // Shut down · 2: what is left, each where you say; agents at work keep going.
    @ViewBuilder private var leftStep: some View {
        let rows = kept.compactMap { id in board.tasks.first { $0.id == id } }
        HStack {
            heading("What's left")
            Spacer()
            if !rows.isEmpty {
                // Only what is still on today: a card you already sent somewhere stays there.
                act("All to tomorrow", on: false) { for id in Self.stillOnDay(rows, day: today) { store.moveOn(id, to: tomorrow) } }
            }
        }
        if rows.isEmpty { quiet("Everything planned for today is done.") }
        ForEach(rows) { t in
            taskRow(t) {
                moveChips(t, [("Tomorrow", tomorrow), ("Next week", BoardLogic.day(today, plus: 7)), ("Not planned", nil)])
                act("Done", on: t.isDone) { store.setDone(t.id, !t.isDone) }
            }
        }
        ForEach(board.tasks.filter { running.contains($0.id) }) { t in
            taskRow(t, ring: Color(hex: BotState.working.hex)) {
                Text("Keeps working · it tells the notch").font(.system(size: 11)).foregroundStyle(InspectorInk.working)
            }
        }
    }

    // Shut down · 3: tomorrow, as it stands.
    @ViewBuilder private var tomorrowStep: some View {
        let cards = BoardLogic.tasks(onDay: tomorrow, of: board, today: today).filter { !$0.isDone }
        let events = meetings(tomorrow)
        if cards.isEmpty, events.isEmpty { quiet("Nothing on tomorrow yet.") }
        ForEach(events) { e in
            HStack(spacing: 10) {
                Text(e.startDate.formatted(date: .omitted, time: .shortened)).font(.system(size: 11.5)).monospacedDigit().foregroundStyle(.secondary)
                    .frame(width: 86, alignment: .leading)
                Text(e.title).font(.system(size: 12.5))
                Spacer()
                Image(systemName: "calendar").font(.system(size: 11)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .background(WindowChrome.raised.opacity(0.6), in: .rect(cornerRadius: 9, style: .continuous))
        }
        ForEach(cards) { t in
            taskRow(t, time: TodayPlan.timeRange(t, on: tomorrow, snap: board.settings.snapMinutes) ?? "No time") { EmptyView() }
        }
        Text("Agents still working keep going, and still ask you in the notch.").font(.system(size: 11)).foregroundStyle(.secondary)
    }

    // MARK: - Beside the center

    /// Planning's left pane: Not planned by stage with + Today, and the templates.
    private var notPlanned: some View {
        let sections = TodayPlan.sections(board)
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text("Not planned").font(.system(size: 13, weight: .semibold))
                Text("\(sections.reduce(0) { $0 + $1.tasks.count })").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6).padding(.bottom, 6)
            ScrollView {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(sections) { s in
                        Text(s.title.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(.tertiary)
                            .padding(.horizontal, 8).padding(.top, 8).padding(.bottom, 2)
                        ForEach(s.tasks) { t in
                            HStack(spacing: 8) {
                                Circle().fill(board.project(t.projectId).map { Color(hex: BoardPalette.hex($0.hue)) } ?? Color.primary.opacity(0.2)).frame(width: 6, height: 6)
                                Text(t.title).font(.system(size: 12)).lineLimit(1)
                                Spacer(minLength: 4)
                                Text(t.estimateMinutes.map { BoardLogic.duration(minutes: $0) } ?? "—").font(.system(size: 11)).foregroundStyle(.secondary)
                                act("+ Today", on: true) { store.schedule(t.id, on: today) }
                            }
                            .padding(.horizontal, 9).padding(.vertical, 6)
                            .background(WindowChrome.raised, in: .rect(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.07)))
                            .contentShape(.rect)
                            .onTapGesture { onSelect(t.id) }
                            .onDrag { nav.dragging = .task(t.id); return NSItemProvider(object: t.id.uuidString as NSString) }
                        }
                    }
                    if board.settings.templates, !board.templates.isEmpty {
                        Text("TEMPLATES").font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(.tertiary)
                            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 2)
                        WrapLayout(spacing: 5) {
                            ForEach(board.templates) { tpl in
                                act("+ \(tpl.title)\(tpl.estimateMinutes.map { " · \(BoardLogic.duration(minutes: $0))" } ?? "")", on: false) {
                                    _ = store.use(template: tpl.id, day: today)
                                }
                            }
                        }
                        .padding(.horizontal, 4)
                    }
                }
            }
            .scrollIndicators(.never)
            Text("+ Today, or drag onto the day.").font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6)
        }
        .padding(.horizontal, 10).padding(.vertical, 14)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    /// The shutdown's right pane: tomorrow's capacity over its timeline.
    private var tomorrowPane: some View {
        let c = capacity(tomorrow)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("Tomorrow").font(.system(size: 13, weight: .semibold))
                Text("\(TodayPlan.weekday(tomorrow, today: today)) \(TodayPlan.dayNumber(tomorrow)) · \(c.line)").font(.system(size: 11)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14).padding(.top, 14)
            bar(c).padding(.horizontal, 14)
            timeline(tomorrow)
        }
        .frame(width: TimeboxRail.width)
        .background(WindowChrome.raised.opacity(0.5))
    }

    // MARK: - Pieces

    /// What is left of today: open cards on it whose agent is not at work.
    private func left(_ f: Facts) -> [BoardTask] { f.todays.filter { !running.contains($0.id) } }

    /// The open cards of `rows` still on `day` (or carried onto it from an earlier one).
    nonisolated static func stillOnDay(_ rows: [BoardTask], day: String) -> [UUID] {
        rows.filter { t in !t.isDone && (t.day.map { $0 <= day } ?? false) }.map(\.id)
    }

    private func meetings(_ day: String) -> [CalendarEventItem] {
        events(day).filter { !$0.isAllDay && BoardLogic.dayKey($0.startDate) == day }
    }

    private func capacity(_ day: String) -> BoardLogic.Capacity {
        BoardLogic.capacity(of: BoardLogic.tasks(onDay: day, of: board, today: today).filter { !$0.isDone }, board: board)
    }

    private func heading(_ title: String, accent: Bool = false) -> some View {
        Text(title.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6)
            .foregroundStyle(accent ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.tertiary))
    }

    private func quiet(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
    }

    private func capacityMeter(_ day: String) -> some View {
        let c = capacity(day)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(c.line).font(.system(size: 12, weight: .semibold)).monospacedDigit()
                Spacer()
                if let free = TodayPlan.free(c) {
                    Text(c.limit > 0 && c.planned == c.limit ? "Full: the next one goes over" : free).font(.system(size: 11, weight: c.over ? .semibold : .regular))
                        .foregroundStyle(c.over || c.planned == c.limit ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary))
                }
            }
            bar(c)
        }
    }

    private func bar(_ c: BoardLogic.Capacity) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(0.07))
                Capsule().fill(c.over ? Color(hex: BotState.approval.hex) : SettingsTheme.accent).frame(width: g.size.width * c.fraction)
            }
        }
        .frame(height: 6)
    }

    private func weekStrip(over: String?) -> some View {
        let week = Rituals.week(from: today)
        let byDay = TodayPlan.byDay(week, board: board, today: today)
        return HStack(spacing: 4) {
            ForEach(week, id: \.self) { d in
                let c = BoardLogic.capacity(of: (byDay[d] ?? []).filter { !$0.isDone }, board: board)
                let isOver = d == over, isToday = d == today
                VStack(spacing: 3) {
                    Text(TodayPlan.weekday(d, today: today)).font(.system(size: 11, weight: isToday ? .semibold : .regular))
                    Text(TodayPlan.dayNumber(d)).font(.system(size: 14, weight: .semibold))
                    Capsule().fill(Color.primary.opacity(0.08)).frame(width: 34, height: 3)
                        .overlay(alignment: .leading) {
                            Capsule().fill(c.over ? Color(hex: BotState.approval.hex) : SettingsTheme.accent).frame(width: 34 * c.fraction, height: 3)
                        }
                }
                .foregroundStyle(isOver ? AnyShapeStyle(InspectorInk.approval) : isToday ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.primary))
                .frame(maxWidth: .infinity).padding(.top, 6).padding(.bottom, 7)
                .background(isOver ? Color(hex: BotState.approval.hex).opacity(0.10) : isToday ? WindowChrome.raised : .clear,
                            in: .rect(cornerRadius: 9, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(isOver ? Color(hex: BotState.approval.hex).opacity(0.45) : isToday ? SettingsTheme.accent : .clear, lineWidth: isToday ? 1.5 : 1)
                }
                .opacity(TodayPlan.isWeekend(d) && !isOver && !isToday ? 0.55 : 1)
            }
        }
    }

    private func stat(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title.uppercased()).font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(.tertiary)
            Text(value).font(.system(size: 20, weight: .bold)).monospacedDigit()
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 14).padding(.vertical, 12)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }

    /// A done card: what it took against its estimate, amber when over.
    private func meterRow(_ t: BoardTask) -> some View {
        let actual = t.actualSeconds / 60
        let over = t.estimateMinutes.map { actual > $0 } ?? false
        let fraction = t.estimateMinutes.map { $0 > 0 ? min(1, Double(actual) / Double($0)) : 1 } ?? (actual > 0 ? 1 : 0)
        return HStack(spacing: 10) {
            Text(t.title).font(.system(size: 12)).lineLimit(1)
            Spacer(minLength: 8)
            Capsule().fill(Color.primary.opacity(0.07)).frame(width: 120, height: 5)
                .overlay(alignment: .leading) {
                    Capsule().fill(over ? Color(hex: BotState.approval.hex) : SettingsTheme.accent).frame(width: 120 * fraction, height: 5)
                }
            Text(BoardLogic.duration(minutes: actual) + (t.estimateMinutes.map { " of \(BoardLogic.duration(minutes: $0))" } ?? ""))
                .font(.system(size: 11)).monospacedDigit().foregroundStyle(over ? AnyShapeStyle(InspectorInk.approval) : AnyShapeStyle(.secondary))
                .frame(width: 100, alignment: .trailing)
        }
        .contentShape(.rect)
        .onTapGesture { onSelect(t.id) }
    }

    private func byLabel(_ r: Rituals.Review) -> some View {
        HStack(spacing: 10) {
            if !r.byLabel.isEmpty { Text("By label").foregroundStyle(.secondary) }
            ForEach(r.byLabel.prefix(4), id: \.label) { l in
                let hue = board.labels.first { $0.name.caseInsensitiveCompare(l.label) == .orderedSame }?.hue
                HStack(spacing: 4) {
                    Circle().fill(hue.map { Color(hex: BoardPalette.hex($0)) } ?? Color.primary.opacity(0.25)).frame(width: 6, height: 6)
                    Text("\(l.label) \(BoardLogic.duration(minutes: l.minutes))").foregroundStyle(.secondary)
                }
            }
        }
        .font(.system(size: 11))
    }

    /// A card in a step: its time when it has one, title, line, stage, and the step's actions.
    private func taskRow<Actions: View>(_ t: BoardTask, time: String? = nil, timeAccent: Bool = false, ring: Color? = nil,
                                        @ViewBuilder actions: () -> Actions) -> some View {
        let meta = [board.displayId(of: t), line(t), t.estimateMinutes.map { BoardLogic.duration(minutes: $0) }].compactMap { $0 }
        return HStack(spacing: 10) {
            if let time {
                Text(time).font(.system(size: 11.5, weight: timeAccent ? .semibold : .regular)).monospacedDigit().lineLimit(1)
                    .foregroundStyle(timeAccent ? AnyShapeStyle(SettingsTheme.accent) : time == "No time" ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
                    .frame(width: 86, alignment: .leading)
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(t.title).font(.system(size: 13, weight: .medium)).lineLimit(1).strikethrough(t.isDone)
                if !meta.isEmpty { Text(meta.joined(separator: " · ")).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 8)
            StagePill(stage: BoardLogic.stage(of: t))
            HStack(spacing: 4) { actions() }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .background(WindowChrome.raised, in: .rect(cornerRadius: 9, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .strokeBorder(selected == t.id ? SettingsTheme.accent : ring ?? Color.primary.opacity(0.07), lineWidth: selected == t.id || ring != nil ? 1.5 : 1)
        }
        .opacity(t.isDone ? 0.6 : 1)
        .contentShape(.rect)
        .onTapGesture { onSelect(t.id) }
    }

    /// Where a card goes: the chosen place lit, a click moves it there.
    @ViewBuilder private func moveChips(_ t: BoardTask, _ places: [(String, String?)]) -> some View {
        ForEach(Array(places.enumerated()), id: \.offset) { _, p in
            act(p.0, on: !t.isDone && t.day == p.1) { store.moveOn(t.id, to: p.1) }
        }
    }

    private func estimateChips(_ t: BoardTask) -> some View {
        HStack(spacing: 4) {
            Text("give it").font(.system(size: 11)).foregroundStyle(SettingsTheme.accent)
            ForEach([30, 60, 120], id: \.self) { m in
                act(BoardLogic.duration(minutes: m), on: false) { store.edit(t.id) { $0.estimateMinutes = m } }
            }
        }
    }

    private func act(_ title: String, on: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.system(size: 11, weight: on ? .semibold : .regular)).lineLimit(1)
                .foregroundStyle(on ? AnyShapeStyle(SettingsTheme.accent) : AnyShapeStyle(.primary))
                .padding(.horizontal, 8).frame(height: 22)
                .background(on ? SettingsTheme.accentWash : SettingsTheme.tile, in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func iconAct(_ symbol: String, help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 9, weight: .semibold))
                .frame(width: 22, height: 22)
                .background(SettingsTheme.tile, in: .rect(cornerRadius: 6, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain).help(help)
    }

    // MARK: - Moving through

    /// The cards a step is about, as it opens.
    private func keep() {
        switch (ritual, step) {
        case (.planning, 0): kept = Rituals.review(board, day: BoardLogic.day(today, plus: -1)).missed.map(\.id)
        case (.shutdown, 1): kept = left(Self.facts(ritual, step: step, board: board, today: today)).map(\.id)
        default: kept = []
        }
    }

    private func go(_ i: Int) {
        nav.ritualStep[ritual] = max(0, min(i, steps.count - 1))
    }

    private func next() {
        if step < steps.count - 1 { go(step + 1); return }
        finish()
    }

    private func leave() { nav.ritual = nil }

    /// The last step's button: the ritual done for its day. Start the day offers the first block's Focus in the notch.
    private func finish() {
        switch ritual {
        case .planning:
            store.markPlanned(on: today)
            // Only on the day itself: a block of a day that has turned is not up next.
            if today == store.today, let first = Rituals.firstBlock(board, today: today, minute: minuteNow) {
                let end = TodayPlan.end(first, snap: board.settings.snapMinutes).map { TodayPlan.date(minute: $0, of: Date()) }
                nav.say(PlanNudge(kind: .timebox, text: "First up: \(first.title).",
                                             detail: TodayPlan.timeRange(first, on: today, snap: board.settings.snapMinutes), taskId: first.id,
                                             day: today, until: end))
            }
        case .shutdown:
            store.markShutDown(on: today)
        }
        nav.ritualStep[ritual] = nil
        nav.ritual = nil
    }
}
