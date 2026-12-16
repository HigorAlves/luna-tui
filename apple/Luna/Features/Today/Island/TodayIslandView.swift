import SwiftUI
import LunaDesign
import BuddyEngine

/// The Today tab (`.plan`), as NotchToday draws it: on the left the block
/// under way as a Live Activity — the time left its headline, its title, a
/// progress bar and its two actions — or a meeting inside ten minutes, which
/// takes the card with Join first; on the right Next up, time-led with one
/// action each, and the day's planned time against its capacity; under both
/// the day as a strip. Nothing left, the day in three numbers and tomorrow.
/// Opened too by the buddy's nudge, Home's Up next or the closed rung
/// (docs/design/island/island-redesign.html, "Today").
struct TodayIslandView: View {
    var state: IslandState
    @Environment(BoardStore.self) private var store
    @Environment(PomodoroEngine.self) private var engine

    var body: some View {
        // "48 m left" and "in 5 m" move with the clock, not with any state:
        // a redraw every half minute while the tab shows, as Home's does.
        TimelineView(.periodic(from: .now, by: 30)) { timeline in
            TodayNow(state: state, store: store, engine: engine, now: timeline.date,
                     focusedMinutes: Int(HomeView.focusTodayMinutes(engine)))
        }
    }
}

/// Today at a moment.
struct TodayNow: View {
    var state: IslandState
    @Environment(BoardNavigator.self) private var navigator
    var store: BoardStore
    var engine: PomodoroEngine
    let now: Date
    let focusedMinutes: Int

    var body: some View {
        let b = store.board
        let items = TodayAgenda.items(board: b, today: store.today, events: state.calendarEvents, now: now)
        let headline = TodayAgenda.headline(items: items, board: b, today: store.today, events: state.calendarEvents,
                                            focusedMinutes: focusedMinutes, now: now)
        let strip = dayStrip(b)
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                lead(headline)
                    .frame(width: Self.leadWidth(islandWidth: IslandConst.expandedWidth))
                    .frame(maxHeight: .infinity, alignment: .top)
                side(headline, rows: TodayAgenda.rest(items, after: headline).map { TodayAgenda.row($0, now: now) })
                    .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity)
            NotchMiniTimeline(blocks: strip.blocks, from: strip.from, to: strip.to, now: now)
        }
        .padding(.leading, IslandConst.contentLeading - 10 - IslandContentView.sideInset)
        .padding(.trailing, 4)
        .padding(.bottom, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The left card's width: the boards' 320 of the 710 points the two
    /// cards share at 820, kept as that share of whatever width the island opens at.
    nonisolated static func leadWidth(islandWidth: CGFloat) -> CGFloat {
        let shared = islandWidth - (IslandConst.contentLeading - 10) - 14
        return (shared * 320 / 710).rounded()
    }

    /// The day's strip, with focus in its own red: done, running and kept
    /// blocks (the window's timeline draws the same; suggestions stay the window's).
    private func dayStrip(_ b: Board) -> TodayAgenda.Strip {
        let focus = FocusBlocks.items(day: store.today, board: b, spans: engine.history?.spans ?? [],
                                      running: engine.focusSpans(now: now))
        // Focus is drawn on the strip and held by its bounds.
        return TodayAgenda.strip(board: b, today: store.today, events: state.calendarEvents,
                                 extra: FocusBlocks.strip(focus, on: now), now: now)
    }

    // MARK: The left card

    @ViewBuilder private func lead(_ h: TodayAgenda.Headline) -> some View {
        switch h {
        case .meeting(let m): meetingCard(m)
        case .now(let block): blockCard(block)
        case .next(let item): nextCard(item)
        case .dayDone(let d): dayDoneCard(d)
        case .nothingPlanned: nothingCard
        }
    }

    private func blockCard(_ block: TodayAgenda.Block) -> some View {
        let item = block.item
        let task = store.task(item.taskId)
        let run = task.flatMap(TodayNow.liveRun)
        // An agent at work on it: working blue. Yours alone: the plan's own, the buddy's colour.
        let ink: Color = run != nil ? Color(hex: NotchInk.working) : NotchInk.theme
        let kicker = "NOW · \(TodayAgenda.clock(block.start)) – \(TodayAgenda.clock(block.end))"
        return TodayCard {
            HStack {
                Text(kicker).font(.system(size: 10.5, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(run != nil ? NotchInk.text(NotchInk.working) : NotchInk.theme)
                Spacer(minLength: 4)
                if let p = task?.effectivePriority, p != .none { NotchPriority(priority: p) }
            }
            headlineFigure(Inbox.span(Double(block.minutesLeft(at: now)) * 60), "left")
            titleLine(item.title)
            ProgressLine(progress: block.progress(at: now), color: ink)
            HStack(spacing: 6) {
                Text(runner(item, task: task, run: run)).font(.system(size: 10.5)).foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if let event = item.event {
                    joinButtons(event, large: false)
                } else if let id = item.taskId {
                    if engine.taskId == id, engine.focusInProgress {
                        Text(engine.isRunning ? "in focus" : "focus paused").font(.system(size: 10.5)).foregroundStyle(NotchInk.text(NotchInk.focus))
                    } else {
                        NotchRowButton("Focus") { engine.startFocus(minutes: block.minutesLeft(at: now), task: id) }
                    }
                    NotchRowButton("Done") { store.setDone(id, true) }
                }
            }
        }
    }

    private func meetingCard(_ m: TodayAgenda.Meeting) -> some View {
        let e = m.event
        let hex = e.colorHex ?? NotchInk.calendar
        let kicker = (m.minutes == 0 ? "STARTED " : "STARTS ") + TodayAgenda.clock(e.startDate)
            + (e.calendarName.map { " · \($0) calendar" } ?? "")
        let length = Inbox.span(e.endDate.timeIntervalSince(e.startDate))
        let detail = [length, e.joinURL.flatMap(CalendarService.provider(of:))].compactMap { $0 }.joined(separator: " · ")
        return TodayCard(wash: hex) {
            Text(kicker).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(NotchInk.text(hex))
                .lineLimit(1)
            headlineFigure(m.minutes == 0 ? "now" : "in \(m.minutes) m", nil)
            titleLine(e.title)
            Text(detail).font(.system(size: 11)).foregroundStyle(Color.white.opacity(0.6)).lineLimit(1)
            HStack(spacing: 6) {
                joinButtons(e, large: true)
                Spacer(minLength: 4)
                if e.joinURL != nil, CalendarService.joinPausesFocus(engine) {
                    Text("pauses your focus").font(.system(size: 10.5)).foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
                }
            }
            .padding(.top, 2)
        }
    }

    /// Join first, in calendar blue, then Open in Calendar; with no link, Open in Calendar alone.
    @ViewBuilder private func joinButtons(_ e: CalendarEventItem, large: Bool) -> some View {
        if e.joinURL != nil {
            NotchRowButton("Join", tone: .calendar, large: large) { CalendarService.join(e, engine: engine) }
            if large { NotchRowButton("Open in Calendar") { CalendarService.openInCalendar(e) } }
        } else {
            NotchRowButton("Open in Calendar", large: large) { CalendarService.openInCalendar(e) }
        }
    }

    private func nextCard(_ item: TodayAgenda.Item) -> some View {
        let s = TodayAgenda.summary(board: store.board, today: store.today)
        let kicker: String
        let figure: (String, String?)
        if case .at(let start) = item.when {
            kicker = "NEXT · " + TodayAgenda.clock(start) + (item.end.map { " – " + TodayAgenda.clock($0) } ?? "")
            figure = (TodayAgenda.inMinutes(start.timeIntervalSince(now)), nil)
        } else {
            kicker = "TODAY · \(s.left) left"
            figure = (Inbox.span(Double(s.minutesLeft) * 60), s.minutesLeft > 0 ? "to go" : nil)
        }
        return TodayCard {
            Text(kicker).font(.system(size: 10.5, weight: .semibold)).monospacedDigit().foregroundStyle(NotchInk.theme)
            headlineFigure(figure.0, figure.1)
            titleLine(item.title)
            HStack(spacing: 6) {
                Text(item.detail ?? (item.kind == .event ? "Calendar" : "")).font(.system(size: 10.5))
                    .foregroundStyle(Color(hex: NotchRowMetrics.timeHex)).lineLimit(1)
                Spacer(minLength: 4)
                if let e = item.event {
                    joinButtons(e, large: false)
                } else if let id = item.taskId {
                    if item.waitsOnYou {
                        NotchRowButton("Approve", tone: .theme) { store.approve(id) }
                    } else {
                        NotchRowButton("Focus") { engine.startFocus(minutes: item.estimate, task: id) }
                        NotchRowButton("Done") { store.setDone(id, true) }
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    private func dayDoneCard(_ d: TodayAgenda.DayDone) -> some View {
        TodayCard(spacing: 6) {
            Text(d.done > 0 ? "Day done. Nicely." : "Day done.")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchInk.theme)
            HStack(alignment: .top, spacing: 18) {
                figure("\(d.done)", "done")
                figure(BoardLogic.duration(minutes: d.focusedMinutes), "focused")
                figure("\(d.rollsOver)", TodayAgenda.leftLabel(d))
            }
        }
    }

    private var nothingCard: some View {
        TodayCard(spacing: 6) {
            Text("Nothing planned for today").font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchInk.primary)
            // No machine: the calendar alone, nothing to plan or capture into.
            if store.readOnly == nil {
                Text("Capture a task, or plan the day on the board.").font(.system(size: 11)).foregroundStyle(NotchInk.tertiary)
                HStack(spacing: 6) {
                    NotchRowButton("Plan the day", tone: .theme) { navigator.start(.planning) }
                    NotchRowButton("Capture ⌃⌥Q") { state.setView(.capture) }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: The right card

    @ViewBuilder private func side(_ h: TodayAgenda.Headline, rows: [TodayAgenda.Row]) -> some View {
        switch h {
        case .dayDone(let d): tomorrowCard(d)
        default: nextUpCard(h, rows: rows)
        }
    }

    private func nextUpCard(_ h: TodayAgenda.Headline, rows: [TodayAgenda.Row]) -> some View {
        let s = TodayAgenda.summary(board: store.board, today: store.today)
        let capacity = BoardLogic.Capacity(planned: s.planned, limit: s.limit)
        let nudge = state.planNudge
        let shown = rows.prefix(nudge == nil ? 4 : 2)
        return TodayCard {
            HStack(spacing: 6) {
                Text(TodayNow.isMeeting(h) ? "THEN" : "NEXT UP").font(.system(size: 10, weight: .bold)).tracking(0.6)
                    .foregroundStyle(Color.white.opacity(0.45))
                Spacer(minLength: 4)
                if state.calendarAccess.canRequest {
                    NotchRowButton("Show my calendar") { CalendarService.shared.requestAccess() }
                } else if capacity.limit > 0, !TodayNow.isMeeting(h) {
                    Text(Inbox.span(Double(capacity.planned) * 60) + " of " + Inbox.span(Double(capacity.limit) * 60))
                        .font(.system(size: 10)).monospacedDigit()
                        .foregroundStyle(capacity.over ? NotchInk.text(NotchInk.needsYou) : Color(hex: NotchRowMetrics.timeHex))
                }
            }
            if let nudge { nudgeRow(nudge) }
            ForEach(shown) { row in
                NotchTimeRow(time: row.time, mark: TodayNow.mark(row.mark), title: row.title, detail: row.detail) {
                    if let a = row.action { action(a) }
                }
                .contentShape(.rect)
                .onTapGesture { if let id = TodayNow.taskId(row.action) { navigator.show(task: id) } }
            }
            if rows.count > shown.count {
                Button { navigator.showToday() } label: {
                    Text("\(rows.count - shown.count) more · Today ↗").font(.system(size: 10.5)).foregroundStyle(NotchInk.tertiary)
                }
                .buttonStyle(.plain)
            } else if rows.isEmpty, nudge == nil {
                Text("Nothing else today.").font(.system(size: 11.5)).foregroundStyle(NotchInk.tertiary).frame(height: NotchRowMetrics.height)
            }
        }
    }

    private func tomorrowCard(_ d: TodayAgenda.DayDone) -> some View {
        TodayCard {
            Text("TOMORROW").font(.system(size: 10, weight: .bold)).tracking(0.6).foregroundStyle(Color.white.opacity(0.45))
            if let e = d.tomorrowEvent {
                NotchTimeRow(time: TodayAgenda.clock(e.startDate), mark: .event(hex: e.colorHex), title: e.title,
                             detail: Inbox.span(e.endDate.timeIntervalSince(e.startDate)))
            }
            if let t = d.tomorrowTask {
                NotchTimeRow(time: t.at.map(TodayAgenda.clock) ?? "first", mark: .task, title: t.title,
                             detail: t.rolled ? "rolled from today" : t.estimate.map { Inbox.span(Double($0) * 60) })
            }
            if d.tomorrowEvent == nil, d.tomorrowTask == nil {
                Text("Nothing planned yet.").font(.system(size: 11.5)).foregroundStyle(NotchInk.tertiary).frame(height: NotchRowMetrics.height)
            }
            if store.readOnly == nil {
                NotchRowButton("Shut down the day", tone: .theme) { navigator.start(.shutdown) }
                    .padding(.top, 2)
            }
        }
    }

    @ViewBuilder private func action(_ a: TodayAgenda.Row.Action) -> some View {
        switch a {
        case .join(let e): NotchRowButton("Join", tone: .calendar) { CalendarService.join(e, engine: engine) }
        case .openInCalendar(let e): NotchRowButton("Open") { CalendarService.openInCalendar(e) }.help("Open in Calendar")
        case .approve(let id): NotchRowButton("Approve", tone: .theme) { store.approve(id) }
        case .done(let id): NotchRowButton("Done") { store.setDone(id, true) }
        case .focus(let id, let minutes):
            if engine.taskId == id, engine.focusInProgress {
                Text("in focus").font(.system(size: 10.5)).foregroundStyle(NotchInk.text(NotchInk.focus))
            } else {
                NotchRowButton("Focus") { engine.startFocus(minutes: minutes, task: id) }
            }
        }
    }

    /// The buddy's line about the plan, in its voice, with its buttons.
    private func nudgeRow(_ n: PlanNudge) -> some View {
        HStack(spacing: 6) {
            Text(n.text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(NotchInk.theme).lineLimit(1)
            Spacer(minLength: 4)
            switch n.kind {
            case .timebox:
                if let id = n.taskId {
                    NotchRowButton("Start focus", tone: .theme) { engine.startFocus(minutes: store.task(id)?.estimateMinutes, task: id); state.planNudge = nil }
                    NotchRowButton("In 15 min") {
                        store.edit(id) { $0.startMinute = ($0.startMinute ?? 0) + 15 }
                        state.planNudge = nil
                    }
                }
            case .due:
                if let id = n.taskId { NotchRowButton("Open", opensWindow: true) { navigator.show(task: id); state.planNudge = nil } }
            case .planning:
                NotchRowButton("Plan the day", tone: .theme) { navigator.start(.planning); state.planNudge = nil }
            case .shutdown:
                NotchRowButton("Shut down", tone: .theme) { navigator.start(.shutdown); state.planNudge = nil }
            case .budget:
                NotchRowButton("Open", opensWindow: true) {
                    if let id = n.taskId { navigator.show(task: id) } else { WindowOpener.openBoard() }
                    state.planNudge = nil
                }
            }
            NotchRowButton("Later") { state.planNudge = nil }
        }
        .frame(height: NotchRowMetrics.height)
    }

    // MARK: Pieces

    private func headlineFigure(_ value: String, _ unit: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(value).font(.system(size: 22, weight: .bold, design: .rounded)).monospacedDigit().foregroundStyle(NotchInk.primary)
                .contentTransition(.numericText())
            if let unit { Text(unit).font(.system(size: 11.5)).foregroundStyle(Color.white.opacity(0.6)) }
        }
    }

    private func titleLine(_ title: String) -> some View {
        Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(NotchInk.primary).lineLimit(1).truncationMode(.tail)
    }

    private func figure(_ value: String, _ label: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(value).font(.system(size: 18, weight: .bold)).monospacedDigit().foregroundStyle(NotchInk.primary)
            Text(label).font(.system(size: 10)).foregroundStyle(Color(hex: NotchRowMetrics.timeHex))
        }
    }

    /// What runs the block: its agent and phase ("Claude Code · phase 3 of 5"),
    /// an event's calendar, or the task's own words.
    private func runner(_ item: TodayAgenda.Item, task: BoardTask?, run: BoardRun?) -> String {
        if let e = item.event {
            return [e.calendarName.map { "\($0) calendar" } ?? "Calendar", e.joinURL.flatMap(CalendarService.provider(of:))]
                .compactMap { $0 }.joined(separator: " · ")
        }
        return TodayAgenda.runnerLine(run: run, detail: item.detail)
    }

    nonisolated static func liveRun(_ t: BoardTask) -> BoardRun? {
        t.runs.last.flatMap { $0.endedAt == nil ? $0 : nil }
    }

    nonisolated static func isMeeting(_ h: TodayAgenda.Headline) -> Bool {
        if case .meeting = h { true } else { false }
    }

    nonisolated static func mark(_ m: TodayAgenda.Row.Mark) -> NotchTimeMark {
        switch m {
        case .event(let hex): .event(hex: hex)
        case .task: .task
        case .now: .now
        }
    }

    nonisolated static func taskId(_ a: TodayAgenda.Row.Action?) -> UUID? {
        switch a {
        case .focus(let id, _), .approve(let id), .done(let id): id
        default: nil
        }
    }
}

/// One of Today's two cards: #141418 at a 14-point radius, the boards'; a
/// meeting's in its calendar's colour, with a bar down its leading edge.
private struct TodayCard<Content: View>: View {
    var wash: String? = nil
    var spacing: CGFloat = 5
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) { content() }
            .padding(.horizontal, 12).padding(.vertical, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background {
                let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
                if let wash {
                    shape.fill(Color(hex: wash).opacity(0.16))
                        .overlay(alignment: .leading) { Rectangle().fill(Color(hex: wash)).frame(width: 3) }
                        .clipShape(shape)
                } else {
                    shape.fill(Color(hex: "#141418"))
                }
            }
    }
}

/// A block's progress: a 4-point bar.
private struct ProgressLine: View {
    let progress: Double
    let color: Color
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.12))
                Capsule().fill(color).frame(width: g.size.width * CGFloat(min(max(progress, 0), 1)))
            }
        }
        .frame(height: 4)
    }
}

/// A small rounded button on the island's black.
struct IslandPill: View {
    @Environment(IslandState.self) private var island
    let title: String
    var primary = false
    let action: () -> Void

    init(_ title: String, primary: Bool = false, action: @escaping () -> Void) {
        self.title = title; self.primary = primary; self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title).font(.system(size: 10.5, weight: primary ? .semibold : .medium))
                .padding(.horizontal, 9).padding(.vertical, 3)
                .foregroundStyle(primary ? Color.black.opacity(0.85) : .white.opacity(0.88))
                .background(primary ? Color(hex: island.theme.island) : Color.white.opacity(0.1), in: Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
    }
}

/// Quick capture in the notch (⌃⌥Q): one line, read as you type, into Intake.
/// What was understood shows as chips before ⏎ adds it.
struct CaptureIslandView: View {
    var state: IslandState
    @Environment(IslandDrafts.self) private var drafts
    @Environment(BoardStore.self) private var store
    @Environment(BoardNavigator.self) private var navigator
    @FocusState private var focused: Bool
    @State private var added: String?

    var body: some View {
        let b = store.board
        let parsed = CaptureParser.parse(drafts.capture, labels: b.labels.map(\.name), projects: b.projects.map(\.name))
        VStack(alignment: .leading, spacing: 8) {
            TextField("Add to Intake…  #label @project =30m tomorrow 10am", text: Bindable(drafts).capture)
                .textFieldStyle(.plain).font(.system(size: 13))
                .foregroundStyle(.white.opacity(0.92))
                .focused($focused)
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color(hex: state.theme.island).opacity(0.55)))
                .onSubmit { add(parsed, open: NSEvent.modifierFlags.contains(.command)) }
                .onKeyPress(.escape) { drafts.capture = ""; state.setView(.plan); return .handled }
            HStack(spacing: 6) {
                if let added {
                    Text("Added \(added)").font(.system(size: 10.5)).foregroundStyle(Color(hex: BotState.finished.hex))
                } else {
                    chip("Column", parsed.day == nil ? BoardStage.intake.name : dayName(parsed.day!))
                    if let m = parsed.startMinute { chip("Time", String(format: "%02d:%02d", m / 60, m % 60)) }
                    if !parsed.labels.isEmpty { chip("Label", parsed.labels.joined(separator: ", ")) }
                    if let p = parsed.project { chip("Project", p) }
                    if let e = parsed.estimateMinutes { chip("Estimate", BoardLogic.duration(minutes: e)) }
                    if let p = parsed.priority { chip("Priority", p.label) }
                }
            }
            HStack(spacing: 12) {
                hint("⏎", "Add")
                hint("⌘⏎", "Add and open")
                hint("esc", "Close")
                Spacer()
                Text("Read on your Mac. Nothing leaves it.").font(.system(size: 10)).foregroundStyle(Color(hex: IslandStyle.quietHex))
            }
        }
        .padding(.leading, IslandConst.contentLeading - 10)
        .padding(.trailing, 22)
        .padding(.top, 4)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { focused = true }
    }

    private func dayName(_ key: String) -> String {
        if key == store.today { return "Today" }
        if key == BoardLogic.day(store.today, plus: 1) { return "Tomorrow" }
        return BoardLogic.date(ofDay: key)?.formatted(.dateTime.weekday(.abbreviated).day()) ?? key
    }

    private func chip(_ name: String, _ value: String) -> some View {
        HStack(spacing: 4) {
            Text(name).foregroundStyle(Color(hex: IslandStyle.quietHex))
            Text(value).foregroundStyle(.white.opacity(0.9))
        }
        .font(.system(size: 10.5))
        .padding(.horizontal, 8).padding(.vertical, 2)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    private func hint(_ key: String, _ does: String) -> some View {
        HStack(spacing: 4) {
            Text(key).font(.system(size: 9.5, design: .monospaced))
                .padding(.horizontal, 4).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.2)))
            Text(does)
        }
        .font(.system(size: 10.5)).foregroundStyle(Color(hex: IslandStyle.quietHex))
    }

    private func add(_ p: CaptureParser.Parsed, open: Bool) {
        let text = drafts.capture.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let b = store.board
        let project = p.project.flatMap { name in b.projects.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.id }
        store.ensureLabels(p.labels)
        let t = store.addTask(title: p.title.isEmpty ? text : p.title, project: project, day: p.day, startMinute: p.startMinute,
                              estimate: p.estimateMinutes, priority: p.priority ?? .none, labels: p.labels, source: .capture)
        drafts.capture = ""
        added = "“\(t.title)”"
        state.buddy.emote(.wink, silent: true)
        if open { navigator.show(task: t.id) }
        Task { try? await Task.sleep(for: .seconds(2)); added = nil }
    }
}
