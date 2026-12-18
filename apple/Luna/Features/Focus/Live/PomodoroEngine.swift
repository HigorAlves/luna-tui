import Foundation
import BuddyEngine

/// The focus timer.
///
/// **Deadline-based, never countdown-based.** The engine stores `endsAt` and
/// derives `remaining` from it on every read. A decremented counter drifts,
/// loses the whole interval across sleep/wake, and silently under-counts when a
/// tick is dropped under load. The tick exists only to notice the deadline has
/// passed and to drive a redraw — the numbers are correct without it.
///
/// `now` is injected so a 25-minute session can be tested in microseconds, and
/// so the sleep/wake case is actually covered rather than assumed.
@Observable
@MainActor
final class PomodoroEngine {

    /// Keeps its history in `LunaStore.shared` — in memory under the test
    /// host, which never opens the user's store.
    static let shared = PomodoroEngine(history: FocusHistory(context: LunaStore.shared.mainContext))

    // MARK: - Configuration

    var config: PomodoroConfig {
        didSet {
            guard !isRunning else { return }
            // Idle: adopt the new duration immediately so Settings feels live.
            remainder = length(of: phase) ?? 0
        }
    }

    // MARK: - Observable state

    private(set) var phase: PomodoroPhase = .focus
    private(set) var isRunning = false
    /// Focus sessions finished in the current cycle; drives the long break and
    /// the session pips.
    private(set) var completedFocus = 0
    /// Focus history by day: the saved one, or this engine's own when it has none.
    var store: FocusStore { history?.store ?? unsaved }

    /// Which focus this is: a new number as each focus begins, nil once it
    /// is stopped, finished or skipped; a pause keeps it. What tells a focus
    /// Luna Actions began from one the user began after it (`ActionRunner`).
    private(set) var focusID: Int?
    private var focusesBegun = 0
    /// The board task this focus is on, when it was started from one: its
    /// focused minutes go to the task's actual time (`onFocusRecorded`), and
    /// the island names it. Kept through a break; Stop and Reset let it go.
    private(set) var taskId: UUID?

    /// A focus has begun and not ended: running, or paused with its minutes
    /// banked. What a Luna Action asked to focus must not start over.
    var focusInProgress: Bool { focusID != nil }

    /// How a focus ended: at its deadline or Done early (`completed`), or
    /// stopped or skipped. Set as it ends; the Focus tab's recap reads it.
    struct FocusEnd: Equatable, Sendable {
        let focusID: Int
        let seconds: TimeInterval
        let taskId: UUID?
        let completed: Bool
        let endedAt: Date
    }
    private(set) var lastEnded: FocusEnd?
    /// When the focus under way began, a pause kept; nil with none. Stored,
    /// so a timeline reading it redraws when a focus begins or ends, never per tick.
    private(set) var focusBeganAt: Date?
    /// The focus under way's runs that a pause ended; the one running now
    /// is `startedAt` on. Stored, so a timeline redraws as a pause begins
    /// or ends, never per tick.
    private var focusRuns: [FocusBlocks.Span] = []

    /// The focus under way on the clock, a pause a gap: each run from its
    /// start to its pause, the one running to `now`. Empty with no focus
    /// under way, and during a break. What the timelines draw (`FocusBlocks.items`).
    func focusSpans(now: Date) -> [FocusBlocks.Span] {
        guard phase.isFocus, focusInProgress else { return [] }
        if isRunning, let startedAt { return focusRuns + [.init(start: startedAt, end: max(startedAt, now))] }
        return focusRuns
    }

    /// The minute on the clock, bumped by the tick only as it turns:
    /// what shows minutes ("Codex · 6 m") reads `minuteNow` and redraws
    /// once a minute, never per second.
    private(set) var minuteCount = 0
    /// Now, for what shows whole minutes: read, it redraws as the minute turns.
    var minuteNow: Date {
        _ = minuteCount
        return now()
    }

    /// Bumped every tick. Every derived value below reads it, which is the
    /// whole mechanism by which the countdown redraws — see `observationAnchor`.
    private(set) var tickCount = 0

    /// Touch this at the top of any property derived from `now()`.
    ///
    /// Observation tracks *stored property reads*. `remaining`, `progress`,
    /// `display` and `elapsed` are all derived from the clock, which Observation
    /// cannot see, so a view reading them registers no dependency and is never
    /// invalidated — the ring sits frozen at 25:00 while the engine counts down
    /// correctly underneath. Reading `tickCount` here registers the dependency
    /// without making the values themselves stale between ticks.
    private var observationAnchor: Int { tickCount }

    // MARK: - Private timing

    /// When the running phase ends. Nil while idle, paused, or in stopwatch.
    private var endsAt: Date?
    /// When the running phase started — the stopwatch's origin, and what
    /// `stop()` uses to record partial work.
    private var startedAt: Date?
    /// Seconds left when paused, or the full duration while idle.
    private var remainder: TimeInterval
    /// Focused seconds banked across pauses within the current session.
    private var bankedFocus: TimeInterval = 0
    /// A length said for this one focus ("focus for 50 minutes"), over
    /// Settings'; forgotten once that focus ends, stops or is skipped.
    private var oneOff: TimeInterval?

    private let now: () -> Date
    /// Where finished focus sessions are kept; nil keeps them in `unsaved`.
    let history: FocusHistory?
    private var unsaved = FocusStore()
    private var timer: Timer?

    // MARK: - Init

    init(config: PomodoroConfig = PomodoroConfig(),
         history: FocusHistory?,
         now: @escaping () -> Date = { Date() }) {
        self.config = config
        self.history = history
        self.now = now
        self.remainder = config.duration(of: .focus) ?? 0
        self.minuteCount = Self.minute(of: now())
    }

    private nonisolated static func minute(of date: Date) -> Int {
        Int((date.timeIntervalSince1970 / 60).rounded(.down))
    }

    // MARK: - Derived values

    /// Seconds left in the current phase, clamped at zero. Always 0 for the
    /// stopwatch, which has nothing to count down.
    var remaining: TimeInterval {
        _ = observationAnchor
        guard phase != .stopwatch else { return 0 }
        guard isRunning, let endsAt else { return max(0, remainder) }
        return max(0, endsAt.timeIntervalSince(now()))
    }

    /// Seconds spent in the current phase so far.
    var elapsed: TimeInterval {
        _ = observationAnchor
        guard let startedAt, isRunning else { return bankedFocus }
        return bankedFocus + now().timeIntervalSince(startedAt)
    }

    /// 0 at the start of the phase, 1 at its deadline. Always 0 for the
    /// stopwatch: an open-ended run has no proportion to show.
    var progress: Double {
        _ = observationAnchor
        guard phase != .stopwatch, let total = length(of: phase), total > 0 else { return 0 }
        return min(1, max(0, (total - remaining) / total))
    }

    /// `25:00`, or `1:05:30` once an hour is passed. Used by every surface.
    var display: String {
        Self.clock(phase == .stopwatch ? elapsed : remaining)
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s)
                     : String(format: "%02d:%02d", m, s)
    }

    /// Which pip in the cycle is lit, for the session chain display.
    var pipsInCycle: Int { max(1, config.sessionsBeforeLongBreak) }
    var pipIndex: Int { completedFocus % pipsInCycle }

    // MARK: - Transport

    /// Starts the phase that waits: a focus, or the break a focus earned
    /// (its ↩). Every "Focus" and "Start focus" goes through `startFocus`,
    /// which never starts a break.
    func start() {
        guard !isRunning else { return }
        if phase == .stopwatch { phase = .focus }
        beginPhase(resuming: false)
    }

    /// Focus now: the one way every Focus and Start focus begins one (the
    /// Focus tab, Today, Home's Up next, the board, `/luna focus start`, a
    /// Luna Action), whatever the engine waits in. A break, waiting for its
    /// ↩ or running, ends without starting; a focus paused carries on when
    /// this asks for nothing else (no length, no other task), and is
    /// otherwise recorded and ended first, never thrown away. `minutes`
    /// over Settings' length for this one focus, Settings' left as it is;
    /// `task`, the board task its minutes go to. A focus running keeps its
    /// own: false, nothing changed.
    @discardableResult
    func startFocus(minutes: Int? = nil, task: UUID? = nil) -> Bool {
        if isRunning, phase.isFocus { return false }
        if focusInProgress, phase.isFocus {
            if phase == .focus, minutes == nil, task == nil || task == taskId {
                resume()
                return true
            }
            endFocusInProgress()
        }
        if !phase.isFocus { leaveBreak() }
        phase = .focus
        taskId = task
        oneOff = minutes.flatMap { $0 > 0 ? TimeInterval($0) * 60 : nil }
        beginPhase(resuming: false)
        return true
    }

    /// The count-up timer, on a board task.
    func startStopwatch(task: UUID?) {
        guard !isRunning || phase != .stopwatch else { return }
        startStopwatch()
        taskId = task
    }

    /// The count-up timer. A focus under way is ended first, as Stop ends
    /// one: its minutes recorded, its end said (`lastEnded`).
    func startStopwatch() {
        guard !isRunning || phase != .stopwatch else { return }
        if focusInProgress, phase.isFocus { endFocusInProgress() }
        if !phase.isFocus { leaveBreak() }
        stopTimer()
        oneOff = nil
        phase = .stopwatch
        bankedFocus = 0
        remainder = 0
        beginPhase(resuming: false)
    }

    func pause() {
        guard isRunning else { return }
        remainder = remaining
        if let startedAt {
            bankedFocus += now().timeIntervalSince(startedAt)
            if phase.isFocus { focusRuns.append(.init(start: startedAt, end: now())) }
        }
        startedAt = nil
        endsAt = nil
        isRunning = false
        stopTimer()
    }

    func resume() {
        guard !isRunning else { return }
        beginPhase(resuming: true)
    }

    /// Ends the session early, banking whatever was actually focused.
    func stop() {
        let worked = elapsed
        recordIfFocus(seconds: worked)
        noteEnd(seconds: worked, completed: false)
        stopTimer()
        isRunning = false
        startedAt = nil
        endsAt = nil
        bankedFocus = 0
        oneOff = nil
        focusID = nil
        focusBeganAt = nil
        focusRuns = []
        taskId = nil
        if phase == .stopwatch { phase = .focus }
        remainder = config.duration(of: phase) ?? 0
        onStopped?()
    }

    /// Back to a fresh cycle: idle, focus, no completed sessions.
    func reset() {
        stopTimer()
        isRunning = false
        phase = .focus
        completedFocus = 0
        bankedFocus = 0
        oneOff = nil
        focusID = nil
        focusBeganAt = nil
        focusRuns = []
        taskId = nil
        startedAt = nil
        endsAt = nil
        remainder = config.duration(of: .focus) ?? 0
        onStopped?()
    }

    /// Ends the phase now and moves to the next. A skipped focus is not a
    /// completed one, though the minutes actually worked still count; the
    /// break that follows is the one a finished focus would have earned.
    func skip() {
        guard phase != .stopwatch else { return }
        let wasRunning = isRunning
        let worked = elapsed
        recordIfFocus(seconds: worked)
        noteEnd(seconds: worked, completed: false)
        let finished = phase
        let next = PomodoroPhase.next(after: phase, completedFocus: completedFocus + (phase.isFocus ? 1 : 0), config: config)
        stopTimer()
        phase = next
        bankedFocus = 0
        oneOff = nil
        focusID = nil
        focusBeganAt = nil
        focusRuns = []
        startedAt = nil
        endsAt = nil
        remainder = config.duration(of: next) ?? 0
        isRunning = false
        if finished.isFocus, !next.isFocus { onBreakBegan?() }
        if wasRunning { beginPhase(resuming: false) }
    }

    /// Done early: the focus counts as finished with the minutes worked, and
    /// its break waits for the user's ↩ like a focus run to its end.
    func finishEarly() {
        guard phase == .focus, focusInProgress else { return }
        let worked = elapsed
        recordIfFocus(seconds: worked)
        noteEnd(seconds: worked, completed: true)
        completedFocus += 1
        let next = PomodoroPhase.next(after: .focus, completedFocus: completedFocus, config: config)
        stopTimer()
        phase = next
        bankedFocus = 0
        oneOff = nil
        focusID = nil
        focusBeganAt = nil
        focusRuns = []
        startedAt = nil
        endsAt = nil
        remainder = config.duration(of: next) ?? 0
        isRunning = false
        onBreakBegan?()
    }

    /// "+10 m, I'm in the flow": the break a focus just earned moves later.
    /// From the break waiting for its ↩ only: the same task, a focus of
    /// `minutes`, and the cycle's count as it was, so the focus is counted
    /// once when this one ends.
    func extend(minutes: Int) {
        guard !isRunning, !phase.isFocus, minutes > 0, !isPaused, completedFocus > 0 else { return }
        completedFocus -= 1
        phase = .focus
        oneOff = TimeInterval(minutes) * 60
        beginPhase(resuming: false)
    }

    /// A break waiting for the user's ↩: the phase after a focus, not begun.
    var breakWaits: Bool { !isRunning && !phase.isFocus && !isPaused }

    /// The island's play button. A phase that has not begun — nothing banked
    /// by a pause — starts, so a focus begun here says so (`onFocusBegan`)
    /// like Start does; a paused one carries on.
    func toggle() {
        if isRunning {
            pause()
        } else if isPaused {
            resume()
        } else if phase == .stopwatch {
            startStopwatch()
        } else {
            start()
        }
    }

    /// Stopped part way through: time banked by a pause, no clock running.
    private var isPaused: Bool { !isRunning && startedAt == nil && bankedFocus > 0 }

    // MARK: - The tick

    /// Called once a second while running. Notices the deadline and chains.
    ///
    /// Everything it reads is already correct without it — the tick only exists
    /// so the UI redraws and so completion happens near the deadline rather
    /// than the next time someone looks.
    func tick() {
        tickCount &+= 1
        let minute = Self.minute(of: now())
        if minute != minuteCount { minuteCount = minute }
        guard isRunning, phase != .stopwatch, let endsAt else { return }
        guard now() >= endsAt else { return }
        complete()
    }

    /// The running phase reached its deadline.
    private func complete() {
        let finished = phase
        let worked = length(of: finished) ?? elapsed
        recordIfFocus(seconds: worked)
        noteEnd(seconds: worked, completed: true)
        if finished.isFocus { completedFocus += 1 }
        oneOff = nil
        focusID = nil
        focusBeganAt = nil
        focusRuns = []

        let next = PomodoroPhase.next(after: finished, completedFocus: completedFocus, config: config)
        onPhaseEnded?(finished, next)

        stopTimer()
        phase = next
        bankedFocus = 0
        startedAt = nil
        endsAt = nil
        remainder = config.duration(of: next) ?? 0
        isRunning = false
        if finished.isFocus, !next.isFocus { onBreakBegan?() }

        if config.autoChain { beginPhase(resuming: false) }
    }

    /// Fired as one phase hands over to the next, so the island can play a
    /// sound and command the buddy. The buddy is reached through BuddyController by the
    /// subscriber — never from here, and never by notification.
    var onPhaseEnded: ((PomodoroPhase, PomodoroPhase) -> Void)?

    /// Fired as a focus begins — Start, a chain or a skip into focus, the
    /// stopwatch — and never on Resume, which carries on the same one. Focus
    /// desk puts its desk out and hides the apps chosen in Settings → Focus.
    var onFocusBegan: (() -> Void)?
    /// Fired as a focus hands over to a break, finished or skipped: focus is
    /// over then, whether the break's timer starts at once or waits for a
    /// press with auto-chain off.
    var onBreakBegan: (() -> Void)?
    /// Fired by Stop and Reset: the run is over.
    var onStopped: (() -> Void)?
    /// Fired each time focused time is banked, with the board task it was on:
    /// the board adds it to the task's actual time.
    var onFocusRecorded: ((TimeInterval, UUID?) -> Void)?

    // MARK: - Internals

    /// How long a phase runs: a focus's one-off length, else Settings'.
    private func length(of phase: PomodoroPhase) -> TimeInterval? {
        phase == .focus ? (oneOff ?? config.duration(of: phase)) : config.duration(of: phase)
    }

    private func beginPhase(resuming: Bool) {
        let seconds = resuming ? remainder : (length(of: phase) ?? 0)
        if !resuming { bankedFocus = 0 }
        if !resuming, phase.isFocus {
            focusesBegun += 1
            focusID = focusesBegun
            focusBeganAt = now()
            focusRuns = []
        }
        startedAt = now()
        endsAt = phase == .stopwatch ? nil : now().addingTimeInterval(seconds)
        remainder = seconds
        isRunning = true
        startTimer()
        if !resuming, phase.isFocus { onFocusBegan?() }
    }

    /// A focus under way, running or paused, ended as Stop ends one so a
    /// new one can begin: its minutes recorded and its end said, its task
    /// kept for whatever comes next to set. No `onStopped`: the run goes on.
    private func endFocusInProgress() {
        let worked = elapsed
        recordIfFocus(seconds: worked)
        noteEnd(seconds: worked, completed: false)
        stopTimer()
        isRunning = false
        startedAt = nil
        endsAt = nil
        bankedFocus = 0
        oneOff = nil
        focusID = nil
        focusBeganAt = nil
        focusRuns = []
    }

    /// Out of a break, waiting or running, into a focus not begun. Nothing
    /// to record: a break is not focus, and the focus that earned it is
    /// already counted.
    private func leaveBreak() {
        stopTimer()
        isRunning = false
        startedAt = nil
        endsAt = nil
        bankedFocus = 0
        phase = .focus
        remainder = length(of: .focus) ?? 0
    }

    /// A focus ending, whichever way: what the recap reads.
    private func noteEnd(seconds: TimeInterval, completed: Bool) {
        guard phase.isFocus, let focusID else { return }
        lastEnded = FocusEnd(focusID: focusID, seconds: seconds, taskId: taskId, completed: completed, endedAt: now())
    }

    private func recordIfFocus(seconds: TimeInterval) {
        guard phase.isFocus, seconds >= 1 else { return }
        // On the engine's own clock, so a given clock decides the day the minutes land on.
        let day = FocusStore.dayString(from: now())
        if let history { history.record(minutes: seconds / 60, on: day, at: now()) } else { unsaved.record(minutes: seconds / 60, on: day) }
        onFocusRecorded?(seconds, taskId)
    }

    /// 1 Hz, deliberately. The countdown's finest visible unit is a second, and
    /// the notch progress line advances roughly one point every eight seconds —
    /// a per-frame timer would buy nothing and cost the idle budget.
    private func startTimer() {
        stopTimer()
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        // A tenth of a second of slack lets the system fire it with other
        // wake-ups; the countdown is derived from the deadline, so it cannot drift.
        t.tolerance = 0.1
        timer = t
        RunLoop.main.add(t, forMode: .common)
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }
}
