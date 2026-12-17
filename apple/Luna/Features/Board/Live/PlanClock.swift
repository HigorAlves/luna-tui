import AppKit
import Observation
import BuddyEngine

/// The board's one timer: it fires once, at the next boundary the plan has
/// today (a timebox starting or ending, something due, a ritual's hour, noon), and
/// is set again after. Between boundaries nothing runs (`IdleCostTests`).
/// Your schedules' next firings (`ScheduledRuns`, Labs: Session tools) are
/// boundaries too, the board shown or not.
/// The day turning is heard (`NSCalendarDayChanged`), never polled.
@MainActor
final class PlanClock {
    static let shared = PlanClock()

    private var timer: Timer?
    private var dayObserver: NSObjectProtocol?
    /// What was said today, so a boundary is said once.
    private var said: Set<String> = []
    private var saidDay = ""

    private let store: BoardStore
    private let state: IslandState
    private let schedules: ScheduledRuns
    private let flags: FeatureFlags
    private let say: PlanSay

    init(store: BoardStore = .shared, state: IslandState = .shared, schedules: ScheduledRuns = .shared,
         flags: FeatureFlags = .shared, say: PlanSay = .shared) {
        self.store = store
        self.state = state
        self.schedules = schedules
        self.flags = flags
        self.say = say
    }

    /// A moment the plan has today, and what it says.
    struct Boundary: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case timeboxStarts(UUID), timeboxEnds(UUID), due(UUID), planning, noon, shutdown, clock, focusStarts(UUID) }
        let at: Date
        let kind: Kind
        var key: String {
            switch kind {
            case .timeboxStarts(let id): "start-\(id)"
            case .timeboxEnds(let id): "end-\(id)"
            case .due(let id): "due-\(id)"
            case .planning: "planning"
            case .noon: "noon"
            case .shutdown: "shutdown"
            case .clock: "clock-\(Int(at.timeIntervalSince1970))"
            case .focusStarts(let id): "focus-\(id)"
            }
        }
    }

    /// Today's boundaries from `now` on, soonest first. Pure, for tests.
    /// Times are the wall clock's: on a day the clocks change, 10:00 is still 10:00.
    nonisolated static func boundaries(board: Board, today: String, now: Date, calendar: Calendar = .current) -> [Boundary] {
        func at(_ minute: Int) -> Date { TodayPlan.date(minute: minute, of: now, calendar: calendar) }
        let snap = board.settings.snapMinutes
        var out: [Boundary] = []
        // A card carried from an earlier day has no time today (`TodayPlan.isTimed`).
        for t in board.tasks where TodayPlan.isTimed(t, on: today) && !t.isDone {
            guard let m = t.startMinute, let end = TodayPlan.end(t, snap: snap) else { continue }
            out.append(Boundary(at: at(m), kind: .timeboxStarts(t.id)))
            out.append(Boundary(at: at(end), kind: .timeboxEnds(t.id)))
        }
        // A kept focus block beginning: the notch offers to start focus on it.
        for f in board.focusBlocks where f.day == today {
            out.append(Boundary(at: at(f.startMinute), kind: .focusStarts(f.id)))
        }
        if board.settings.dueDates {
            for t in board.tasks where !t.isDone {
                if let due = t.dueAt, calendar.isDate(due, inSameDayAs: now) { out.append(Boundary(at: due, kind: .due(t.id))) }
            }
        }
        if board.settings.rituals {
            out.append(Boundary(at: at(board.settings.planningAt), kind: .planning))
            // Planning is offered until noon: the band's button and Today's prompt go then.
            out.append(Boundary(at: at(Rituals.noon), kind: .noon))
            out.append(Boundary(at: at(board.settings.shutdownAt), kind: .shutdown))
        }
        // A ticket's clock turning (80 % or past it): nothing is said, the board redraws.
        // Today's only: the day turning sets the timer again.
        if let turn = BoardClocks.nextTurn(board: board, now: now), calendar.isDate(turn, inSameDayAs: now) {
            out.append(Boundary(at: turn, kind: .clock))
        }
        return out.filter { $0.at > now.addingTimeInterval(-1) }.sorted { $0.at < $1.at }
    }

    func start() {
        guard !HookServer.isTestHost else { return }
        dayObserver = NotificationCenter.default.addObserver(forName: .NSCalendarDayChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.store.dayChanged()
                self?.reschedule()
            }
        }
        // Schedules follow the session tools.
        flags.onChange(of: .sessionsPro) { [weak self] _ in self?.reschedule() }
        reschedule()
    }

    /// Sets the one timer for the next boundary, and the block under way.
    func reschedule(now: Date = Date()) {
        guard !HookServer.isTestHost else { return }
        timer?.invalidate()
        timer = nil
        let schedule = schedules.nextFiring(after: now, enabled: flags.isOn(.sessionsPro))
        var next = schedule
        let current = TodayAgenda.current(board: store.board, today: store.today, now: now)
        if state.planNow != current { state.planNow = current }
        if let board = Self.boundaries(board: store.board, today: store.today, now: now).first(where: { $0.at > now })?.at {
            next = min(board, schedule ?? board)
        }
        guard let next else { return }
        let t = Timer(fire: next.addingTimeInterval(0.5), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.fire() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// A boundary came: say what it brings (once), then set the next.
    private func fire(now: Date = Date()) {
        // A schedule's firing (Labs: Session tools): run, or skipped and said; then the next is set.
        if flags.isOn(.sessionsPro) { Task { await schedules.fireDue(now: now) } }
        if saidDay != store.today { said = []; saidDay = store.today }
        store.clockTurned()
        for b in Self.boundaries(board: store.board, today: store.today, now: now.addingTimeInterval(-90)) where b.at <= now {
            guard !said.contains(b.key) else { continue }
            said.insert(b.key)
            if case .focusStarts(let id) = b.kind {
                if let block = store.board.focusBlocks.first(where: { $0.id == id }) { say.offerFocus(block) }
                continue
            }
            if let nudge = Self.nudge(for: b, board: store.board, now: now) { say.say(nudge) }
        }
        reschedule(now: now)
    }

    /// What the buddy says at a boundary. A timebox ending says nothing: the next one, or quiet.
    nonisolated static func nudge(for b: Boundary, board: Board, now: Date, calendar: Calendar = .current) -> PlanNudge? {
        func task(_ id: UUID) -> BoardTask? { board.tasks.first { $0.id == id } }
        let day = BoardLogic.dayKey(b.at, calendar: calendar)
        // Shut down: the plan's lines stay quiet until the morning. Agents still ask in the notch.
        if board.settings.shutDownOn == day, b.kind != .planning { return nil }
        switch b.kind {
        case .timeboxStarts(let id):
            guard let t = task(id), let start = t.startMinute, let finish = TodayPlan.end(t, snap: board.settings.snapMinutes) else { return nil }
            let end = TodayPlan.date(minute: finish, of: b.at, calendar: calendar)
            // The block before it, still not done: it ran over, or was skipped.
            let still = board.tasks.filter { other in
                other.id != id && TodayPlan.isTimed(other, on: day) && !other.isDone && (other.startMinute.map { $0 < start } ?? false)
            }.max { ($0.startMinute ?? 0) < ($1.startMinute ?? 0) }
            let range = "\(b.at.formatted(date: .omitted, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))"
            return PlanNudge(kind: .timebox, text: "Time for \(t.title).",
                             detail: still.map { "\(range) · \($0.title) is still open" } ?? range, taskId: id, day: day, until: end)
        case .timeboxEnds, .clock, .noon, .focusStarts:
            return nil
        case .due(let id):
            guard let t = task(id) else { return nil }
            return PlanNudge(kind: .due, text: "\(t.title) is due now.", taskId: id, day: day)
        case .planning:
            guard board.settings.plannedOn != day else { return nil }
            return PlanNudge(kind: .planning, text: "Good morning. Shall we plan the day?", detail: "Review yesterday, pick today, check it fits",
                             day: day, until: TodayPlan.date(minute: Rituals.noon, of: b.at, calendar: calendar))
        case .shutdown:
            return PlanNudge(kind: .shutdown, text: "Time to wrap up?", detail: "See what you did and roll the rest to tomorrow", day: day)
        }
    }
}

/// The buddy's lines about the plan, held like GitHub's (`GitHubActivity.say`):
/// never during a focus session, over an approval or a question, or while
/// the island shows something else. Held, and said when that ends, if it
/// still matters then (`matters`); one line is held, the one that matters most.
@MainActor
final class PlanSay {
    static let shared = PlanSay()

    private var held: PlanNudge?
    /// A focus block's offer, held like a line.
    private var heldFocus: BoardFocusBlock?
    private var watching = false

    private let state: IslandState
    private let engine: PomodoroEngine
    private let store: BoardStore
    /// Looked up when a block is offered, never at creation: FocusSession reaches the sessions,
    /// whose store reaches PlanSay, so an eager reference would close a loop of singletons.
    private let focus: @MainActor () -> FocusSession
    private let sound: SoundEngine

    init(state: IslandState = .shared, engine: PomodoroEngine = .shared, store: BoardStore = .shared,
         focus: @escaping @MainActor () -> FocusSession = { .shared }, sound: SoundEngine = .shared) {
        self.state = state
        self.engine = engine
        self.store = store
        self.focus = focus
        self.sound = sound
    }

    var canInterrupt: Bool {
        let focusing = engine.isRunning && engine.phase.isFocus
        let busyElsewhere = state.mode == .expanded && state.view != .plan && state.view != .overview && state.view != .empty
        return !focusing && !state.isPinned && state.pendingApproval == nil && state.pendingQuestion == nil && !busyElsewhere
    }

    /// Whether a held line is still worth saying: not a day that has passed,
    /// not past its time, not after that day is planned or shut down, not
    /// about a card that is done or gone. Budget lines are about money, not
    /// the plan: they are said even after Shut down, and kept until said.
    nonisolated static func matters(_ n: PlanNudge, board: Board, today: String, now: Date) -> Bool {
        if n.kind == .budget { return true }
        if let day = n.day, day != today { return false }
        if let until = n.until, now >= until { return false }
        let s = board.settings
        switch n.kind {
        case .planning: return s.plannedOn != today
        case .shutdown: return s.shutDownOn != today
        case .timebox, .due:
            if s.shutDownOn == today { return false }
            guard let id = n.taskId else { return true }
            return board.tasks.first { $0.id == id }.map { !$0.isDone } ?? false
        case .budget: return true
        }
    }

    /// How much a line matters, held against another: money, then what is due,
    /// a block starting, then a ritual's hour.
    nonisolated static func weight(_ k: PlanNudge.Kind) -> Int {
        switch k {
        case .budget: 3
        case .due: 2
        case .timebox: 1
        case .planning, .shutdown: 0
        }
    }

    /// What to hold when `new` must wait and `held` already does: the newer
    /// line, unless the held one still matters and matters more.
    nonisolated static func hold(_ new: PlanNudge, over held: PlanNudge?, board: Board, today: String, now: Date) -> PlanNudge {
        guard let held, matters(held, board: board, today: today, now: now), weight(held.kind) > weight(new.kind) else { return new }
        return held
    }

    func say(_ nudge: PlanNudge) {
        // A timebox starting is worth saying during focus on the block before:
        // only the island being busy holds it.
        guard canInterrupt || nudge.kind == .timebox && state.pendingApproval == nil && state.pendingQuestion == nil
                && !(state.mode == .expanded && state.view != .plan) else {
            if held == nil { state.digest.note(.held) }
            held = Self.hold(nudge, over: held, board: store.board, today: store.today, now: Date())
            watch()
            return
        }
        state.planNudge = nudge
        sound.play("blip")
        state.buddy.emote(.wink, silent: true)
        NotificationCenter.default.post(name: .hookExpand, object: IslandView.plan)
    }

    /// A kept focus block begins: the notch offers to start focus on its
    /// ticket (the Focus tab, its ticket picked, one click or ↩ starts it;
    /// nothing pairs on its own). Never during focus, over an approval or a
    /// question, or while the island shows another view: held, and offered
    /// then only while the block still runs.
    func offerFocus(_ block: BoardFocusBlock, now: Date = Date()) {
        let busyElsewhere = state.mode == .expanded && state.view != .pomodoro && state.view != .plan
            && state.view != .overview && state.view != .empty
        let focusing = engine.isRunning && engine.phase.isFocus
        guard !focusing, !busyElsewhere, !state.isPinned, state.pendingApproval == nil, state.pendingQuestion == nil else {
            heldFocus = block
            watch()
            return
        }
        focus().offer(block)
        sound.play("blip")
        state.buddy.emote(.wink, silent: true)
        NotificationCenter.default.post(name: .hookExpand, object: IslandView.pomodoro)
    }

    /// Whether a held offer is still worth making: its block not over, the day its own.
    nonisolated static func offerMatters(_ block: BoardFocusBlock, today: String, now: Date, calendar: Calendar = .current) -> Bool {
        guard block.day == today else { return false }
        return now < TodayPlan.date(minute: block.endMinute, of: now, calendar: calendar)
    }

    /// Only while something is held: the first moment it may be said, it is,
    /// if it still matters; a stale one is dropped.
    private func watch() {
        guard !watching else { return }
        watching = true
        withObservationTracking {
            _ = state.pendingApproval; _ = state.pendingQuestion; _ = state.mode; _ = state.view
            _ = engine.isRunning
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let me = self else { return }
                let store = me.store
                me.watching = false
                guard me.held != nil || me.heldFocus != nil else { return }
                guard me.canInterrupt else { me.watch(); return }
                if let block = me.heldFocus {
                    me.heldFocus = nil
                    if PlanSay.offerMatters(block, today: store.today, now: Date()) { me.offerFocus(block) }
                }
                guard let held = me.held else { return }
                me.held = nil
                if PlanSay.matters(held, board: store.board, today: store.today, now: Date()) { me.say(held) }
            }
        }
    }
}

/// Quick capture's shortcut, ⌃⌥Q: a Carbon hotkey (no permission, both builds).
@MainActor
final class PlanHotkeys {
    static let shared = PlanHotkeys()
    static let capture = KeyboardShortcut(keyCode: 12, modifiers: [.control, .option])

    let hotkey = IslandHotkey()

    func start() {
        guard !HookServer.isTestHost else { return }
        hotkey.onFire = {
            NotificationCenter.default.post(name: .hookExpand, object: IslandView.capture)
        }
        hotkey.bind(Self.capture)
    }
}
