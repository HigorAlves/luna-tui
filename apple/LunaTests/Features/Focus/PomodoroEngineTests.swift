import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// The engine is deadline-based: `remaining` is always derived from `endsAt`,
/// never decremented. These tests drive an injected clock rather than sleeping,
/// so a 25-minute session is exercised in microseconds — and so the sleep/wake
/// behaviour that a decrementing counter gets wrong is actually covered.
@MainActor
@Suite(.serialized)
struct PomodoroEngineTests {

    /// A clock the test moves by hand.
    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var t: Date
        init(_ start: Date = Date(timeIntervalSince1970: 1_767_225_600)) { t = start }
        var now: Date { lock.lock(); defer { lock.unlock() }; return t }
        func advance(_ seconds: TimeInterval) { lock.lock(); t += seconds; lock.unlock() }
    }

    /// Each engine keeps its history in a store of its own, in memory.
    private func makeEngine(_ config: PomodoroConfig = PomodoroConfig(autoChain: true)) -> (PomodoroEngine, TestClock) {
        let clock = TestClock()
        let store = try! LunaStore(mode: .local(.testHost), inMemory: true)
        let history = FocusHistory(context: ModelContext(store.container), device: "test")
        let engine = PomodoroEngine(config: config, history: history, now: { clock.now })
        return (engine, clock)
    }

    // MARK: - Skip

    /// Skip ends the phase now. A skipped focus is not a completed one, but
    /// the minutes actually worked still count.
    @Test func skippingFocusMovesToABreakWithoutCountingIt() {
        let (e, clock) = makeEngine()
        e.start()
        clock.advance(5 * 60)
        e.skip()
        #expect(e.phase == .shortBreak)
        #expect(e.completedFocus == 0)
        #expect(e.isRunning, "a running timer keeps running")
        #expect(abs((e.store.lastSevenDays(asOf: FocusStore.dayString(from: clock.now)).last?.minutes ?? 0) - 5) < 0.01)
    }

    @Test func skippingABreakGoesBackToFocus() {
        let (e, _) = makeEngine()
        e.start(); e.skip()
        e.skip()
        #expect(e.phase == .focus)
    }

    @Test func skippingWhileIdleMovesOnWithoutStarting() {
        let (e, _) = makeEngine()
        e.skip()
        #expect(e.phase == .shortBreak)
        #expect(!e.isRunning)
        #expect(e.remaining == 5 * 60)
    }

    // MARK: - Idle

    @Test func anIdleEngineIsNotRunningAndShowsTheFullFocusDuration() {
        let (e, _) = makeEngine()
        #expect(e.isRunning == false)
        #expect(e.phase == .focus)
        #expect(e.remaining == 25 * 60)
        #expect(e.progress == 0)
    }

    // MARK: - Deadline arithmetic

    @Test func remainingIsDerivedFromTheDeadlineNotDecremented() {
        let (e, clock) = makeEngine()
        e.start()
        #expect(e.remaining == 25 * 60)

        clock.advance(60)
        #expect(e.remaining == 24 * 60, "one minute of wall clock removes exactly one minute")

        clock.advance(9 * 60)
        #expect(e.remaining == 15 * 60)
    }

    /// The case a decrementing counter gets wrong: the machine slept, no tick
    /// fired, and 10 minutes passed anyway.
    @Test func timePassingWithNoTicksStillCounts() {
        let (e, clock) = makeEngine()
        e.start()
        clock.advance(10 * 60)
        #expect(e.remaining == 15 * 60)
    }

    @Test func progressRunsZeroToOneAndClampsPastTheDeadline() {
        let (e, clock) = makeEngine()
        e.start()
        #expect(e.progress == 0)

        clock.advance(12.5 * 60)
        #expect(abs(e.progress - 0.5) < 0.0001)

        clock.advance(100 * 60)
        #expect(e.progress == 1, "progress never exceeds 1")
        #expect(e.remaining == 0, "remaining never goes negative")
    }

    // MARK: - Pause and resume

    @Test func pausePreservesTheRemainderAndResumeRebuildsTheDeadline() {
        let (e, clock) = makeEngine()
        e.start()
        clock.advance(5 * 60)
        e.pause()
        #expect(e.isRunning == false)
        #expect(e.remaining == 20 * 60)

        // Time passing while paused must not consume the session.
        clock.advance(60 * 60)
        #expect(e.remaining == 20 * 60, "a paused timer does not burn down")

        e.resume()
        #expect(e.isRunning)
        clock.advance(5 * 60)
        #expect(e.remaining == 15 * 60)
    }

    // MARK: - Completion and chaining

    @Test func crossingTheDeadlineCompletesThePhaseAndChains() {
        let (e, clock) = makeEngine()
        e.start()
        #expect(e.phase == .focus)

        clock.advance(25 * 60)
        e.tick()
        #expect(e.phase == .shortBreak, "focus chains into a short break")
        #expect(e.completedFocus == 1)
        #expect(e.remaining == 5 * 60, "the new phase starts at its full duration")
    }

    @Test func aFullCycleReachesTheLongBreak() {
        let (e, clock) = makeEngine(PomodoroConfig(sessionsBeforeLongBreak: 2, autoChain: true))
        e.start()
        clock.advance(25 * 60); e.tick()        // focus 1 -> short
        #expect(e.phase == .shortBreak)
        clock.advance(5 * 60);  e.tick()        // short -> focus 2
        #expect(e.phase == .focus)
        clock.advance(25 * 60); e.tick()        // focus 2 -> LONG
        #expect(e.phase == .longBreak)
        #expect(e.completedFocus == 2)
    }

    @Test func withAutoChainOffCompletionStopsInsteadOfStarting() {
        var config = PomodoroConfig()
        config.autoChain = false
        let (e, clock) = makeEngine(config)
        e.start()
        clock.advance(25 * 60)
        e.tick()
        #expect(e.phase == .shortBreak, "the next phase is queued")
        #expect(e.isRunning == false, "but it waits for the user")
    }

    // MARK: - Recording

    @Test func acompletedFocusSessionIsRecordedButABreakIsNot() {
        let (e, clock) = makeEngine()
        e.start()
        clock.advance(25 * 60); e.tick()
        #expect(e.store.totalMinutes(in: e.store.days) == 25)

        clock.advance(5 * 60); e.tick()         // the break completes
        #expect(e.store.totalMinutes(in: e.store.days) == 25, "breaks are not focused work")
    }

    @Test func stoppingEarlyRecordsOnlyTheTimeActuallyFocused() {
        let (e, clock) = makeEngine()
        e.start()
        clock.advance(10 * 60)
        e.stop()
        #expect(e.isRunning == false)
        #expect(e.store.totalMinutes(in: e.store.days) == 10)
    }

    @Test func abandoningAFocusSessionImmediatelyRecordsNothing() {
        let (e, _) = makeEngine()
        e.start()
        e.stop()
        #expect(e.store.days.isEmpty, "a session with no elapsed time is not history")
    }

    // MARK: - Stopwatch

    @Test func theStopwatchCountsUpAndHasNoDeadline() {
        let (e, clock) = makeEngine()
        e.startStopwatch()
        #expect(e.phase == .stopwatch)
        #expect(e.remaining == 0, "an open-ended run has nothing remaining")
        #expect(e.elapsed == 0)

        clock.advance(90)
        #expect(e.elapsed == 90)
        #expect(e.progress == 0, "there is no proportion of an open-ended run")
    }

    @Test func theStopwatchRecordsOnStopAndDoesNotChain() {
        let (e, clock) = makeEngine()
        e.startStopwatch()
        clock.advance(30 * 60)
        e.tick()
        #expect(e.phase == .stopwatch, "a stopwatch never chains itself away")
        #expect(e.isRunning, "and never ends on its own")

        e.stop()
        #expect(e.store.totalMinutes(in: e.store.days) == 30)
    }

    // MARK: - Observation

    /// The bug this pins was visible on screen: the ring sat at 25:00 while the
    /// engine's own numbers were counting down correctly. `remaining`,
    /// `progress` and `display` are derived from `now()`, which Observation
    /// cannot see, so SwiftUI had nothing to invalidate and never redrew.
    @Test func readingTheDerivedValuesRegistersAnObservationSoTheUIRedraws() {
        for (name, read) in [("remaining", { (e: PomodoroEngine) in _ = e.remaining }),
                             ("progress",  { (e: PomodoroEngine) in _ = e.progress }),
                             ("display",   { (e: PomodoroEngine) in _ = e.display }),
                             ("elapsed",   { (e: PomodoroEngine) in _ = e.elapsed })] {
            let (e, _) = makeEngine()
            e.start()
            let fired = Flag()
            withObservationTracking { read(e) } onChange: { fired.set() }
            e.tick()
            #expect(fired.isSet, "a tick must invalidate a view reading \(name)")
        }
    }

    // MARK: - Reset

    @Test func resetReturnsToAFreshFocusPhaseAndClearsTheCycle() {
        let (e, clock) = makeEngine()
        e.start()
        clock.advance(25 * 60); e.tick()
        #expect(e.completedFocus == 1)

        e.reset()
        #expect(e.phase == .focus)
        #expect(e.isRunning == false)
        #expect(e.completedFocus == 0)
        #expect(e.remaining == 25 * 60)
    }

    // MARK: - Hooks

    /// What the hooks said, in order: focus desk listens to them.
    private func listen(_ e: PomodoroEngine) -> Box<[String]> {
        let heard = Box<[String]>([])
        e.onFocusBegan = { heard.value.append("focus") }
        e.onBreakBegan = { heard.value.append("break") }
        e.onStopped = { heard.value.append("stopped") }
        return heard
    }

    @Test func startingFocusSaysSoAndResumingDoesNot() {
        let (e, clock) = makeEngine()
        let heard = listen(e)
        e.start()
        #expect(heard.value == ["focus"])
        clock.advance(60)
        e.pause()
        e.resume()
        #expect(heard.value == ["focus"], "a resume carries on the same focus")
    }

    /// The island's play button is `toggle()`: from idle it starts the focus
    /// (so the focus desk goes out), on a paused one it carries on.
    @Test func togglingAnIdleEngineStartsTheFocusAndTogglingAPausedOneResumesIt() {
        let (e, clock) = makeEngine()
        let heard = listen(e)
        e.toggle()
        #expect(e.isRunning)
        #expect(heard.value == ["focus"], "Start from the island begins a focus")
        clock.advance(60)
        e.toggle()
        #expect(!e.isRunning)
        e.toggle()
        #expect(e.isRunning)
        #expect(e.remaining == 24 * 60, "a resume carries on from the pause")
        #expect(heard.value == ["focus"], "a resume carries on the same focus")
    }

    /// With auto-chain off a finished break leaves focus waiting; the play
    /// button starts it as a new focus.
    @Test func togglingTheQueuedFocusAfterABreakBeginsIt() {
        var config = PomodoroConfig()
        config.autoChain = false
        let (e, clock) = makeEngine(config)
        let heard = listen(e)
        e.toggle()
        clock.advance(25 * 60); e.tick()
        e.toggle()                              // the break's timer
        clock.advance(5 * 60); e.tick()
        e.toggle()
        #expect(heard.value == ["focus", "break", "focus"])
        #expect(e.remaining == 25 * 60)
    }

    @Test func aFocusChainedInAfterABreakSaysSoAgain() {
        let (e, clock) = makeEngine()
        let heard = listen(e)
        e.start()
        clock.advance(25 * 60); e.tick()        // focus -> short break
        clock.advance(5 * 60);  e.tick()        // short break -> focus
        #expect(heard.value == ["focus", "break", "focus"])
    }

    /// With auto-chain off the break waits for a press, but focus is over
    /// as the deadline passes; the next focus begins when it is started.
    @Test func withAutoChainOffTheBreakBeginsAsFocusEndsAndFocusWaitsForStart() {
        var config = PomodoroConfig()
        config.autoChain = false
        let (e, clock) = makeEngine(config)
        let heard = listen(e)
        e.start()
        clock.advance(25 * 60); e.tick()
        #expect(heard.value == ["focus", "break"])
        e.start()                               // the break's timer
        clock.advance(5 * 60); e.tick()
        #expect(heard.value == ["focus", "break"], "the focus after it is only queued")
        e.start()
        #expect(heard.value == ["focus", "break", "focus"])
    }

    @Test func skippingFocusBeginsTheBreakAndSkippingTheBreakBeginsFocus() {
        let (e, _) = makeEngine()
        let heard = listen(e)
        e.start()
        e.skip()
        e.skip()
        #expect(heard.value == ["focus", "break", "focus"])
    }

    @Test func theStopwatchIsFocusToo() {
        let (e, _) = makeEngine()
        let heard = listen(e)
        e.startStopwatch()
        #expect(heard.value == ["focus"])
    }

    @Test func stopAndResetEndTheRun() {
        let (e, _) = makeEngine()
        let heard = listen(e)
        e.start()
        e.stop()
        e.start()
        e.reset()
        #expect(heard.value == ["focus", "stopped", "focus", "stopped"])
    }

    // MARK: - A one-off focus length

    /// "Focus for 50 minutes": that focus runs 50, Settings' length stays.
    @Test func aOneOffLengthRunsThatFocus() {
        let (e, clock) = makeEngine()
        e.startFocus(minutes: 50)
        #expect(e.remaining == 3000)
        clock.advance(1500)
        #expect(abs(e.progress - 0.5) < 0.001)
        #expect(e.config.focusMinutes == 25)
        e.stop()
        #expect(e.remaining == e.config.duration(of: .focus))
        #expect(e.config.focusMinutes == 25)
    }

    @Test func aFinishedOneOffRecordsItsLengthAndTheNextFocusIsSettings() {
        let (e, clock) = makeEngine(PomodoroConfig(autoChain: false))
        e.startFocus(minutes: 50)
        clock.advance(3000)
        e.tick()
        #expect(e.phase == .shortBreak)
        #expect(abs((e.store.lastSevenDays(asOf: FocusStore.dayString(from: clock.now)).last?.minutes ?? 0) - 50) < 0.01)
        e.skip()
        e.start()
        #expect(e.remaining == 25 * 60)
    }

    @Test func resetAndSkipForgetTheOneOff() {
        let (e, _) = makeEngine()
        e.startFocus(minutes: 50)
        e.reset()
        #expect(e.remaining == 25 * 60)
        e.startFocus(minutes: 50)
        e.skip()
        e.skip()
        #expect(e.phase == .focus)
        #expect(e.remaining == 25 * 60)
    }

    /// No length said, or none that makes sense: Settings' length.
    @Test func noLengthIsSettingsLength() {
        for minutes in [nil, 0, -5] as [Int?] {
            let (e, _) = makeEngine()
            e.startFocus(minutes: minutes)
            #expect(e.isRunning)
            #expect(e.remaining == 25 * 60)
            e.stop()
        }
    }

    /// A pause keeps the one-off's time left; a running focus is not changed.
    @Test func aPauseKeepsTheOneOff() {
        let (e, clock) = makeEngine()
        e.startFocus(minutes: 50)
        clock.advance(600)
        e.startFocus(minutes: 10)
        #expect(e.remaining == 2400, "a running focus keeps its length")
        e.pause()
        e.resume()
        #expect(e.remaining == 2400)
        clock.advance(1200)
        #expect(abs(e.progress - 0.6) < 0.001, "out of the one-off's 50 minutes")
        e.stop()
    }

    // MARK: - One way to focus (`startFocus`)

    /// The break a focus earned waits for its ↩; a Focus or Start focus
    /// pressed then starts a focus, never the break.
    @Test func startFocusFromAWaitingBreakStartsAFocus() {
        let (e, clock) = makeEngine(PomodoroConfig(autoChain: false))
        let heard = listen(e)
        let task = UUID()
        e.startFocus()
        clock.advance(25 * 60); e.tick()
        #expect(e.phase == .shortBreak && e.breakWaits)
        #expect(e.startFocus(minutes: 30, task: task))
        #expect(e.phase == .focus && e.isRunning && e.taskId == task)
        #expect(e.remaining == 30 * 60)
        #expect(heard.value == ["focus", "break", "focus"])
    }

    @Test func startFocusFromARunningBreakEndsTheBreak() {
        let (e, clock) = makeEngine(PomodoroConfig(autoChain: false))
        e.startFocus()
        clock.advance(25 * 60); e.tick()
        e.start()                                // the break's timer
        clock.advance(60)
        #expect(e.startFocus(minutes: 10))
        #expect(e.phase == .focus && e.isRunning && e.remaining == 600)
        #expect(e.completedFocus == 1, "the focus that earned the break still counts")
    }

    /// A paused focus is never thrown away: asked for another, it is recorded
    /// and ended first; asked for nothing else, it carries on.
    @Test func startFocusOverAPausedFocusRecordsItFirst() {
        let (e, clock) = makeEngine()
        var recorded: [(TimeInterval, UUID?)] = []
        e.onFocusRecorded = { recorded.append(($0, $1)) }
        let a = UUID(), b = UUID()
        e.startFocus(task: a)
        clock.advance(600)
        e.pause()
        let first = e.focusID
        #expect(e.startFocus(task: b))
        #expect(recorded.count == 1 && abs(recorded[0].0 - 600) < 0.01 && recorded[0].1 == a)
        #expect(e.lastEnded?.focusID == first && e.lastEnded?.completed == false && e.lastEnded?.taskId == a)
        #expect(e.focusID != first && e.taskId == b && e.isRunning && e.remaining == 25 * 60)
        #expect(abs((e.store.lastSevenDays(asOf: FocusStore.dayString(from: clock.now)).last?.minutes ?? 0) - 10) < 0.01)
    }

    @Test func startFocusOverAPausedFocusAskingNothingElseResumesIt() {
        let (e, clock) = makeEngine()
        let heard = listen(e)
        let a = UUID()
        e.startFocus(task: a)
        clock.advance(600)
        e.pause()
        let first = e.focusID
        #expect(e.startFocus())
        #expect(e.focusID == first && e.isRunning && e.taskId == a && e.remaining == 15 * 60)
        #expect(e.lastEnded == nil && heard.value == ["focus"], "the same focus, carried on")
    }

    @Test func aRunningFocusKeepsItsOwn() {
        let (e, _) = makeEngine()
        let a = UUID()
        e.startFocus(minutes: 50, task: a)
        let id = e.focusID
        #expect(!e.startFocus(minutes: 10, task: UUID()))
        #expect(e.focusID == id && e.taskId == a && e.remaining == 3000)
    }

    /// The stopwatch over a focus under way ends that focus as a stop does:
    /// its minutes are recorded and its end is said (`lastEnded`).
    @Test func theStopwatchOverAFocusEndsItFirst() {
        let (e, clock) = makeEngine()
        e.startFocus()
        clock.advance(300)
        let first = e.focusID
        e.startStopwatch()
        #expect(e.lastEnded?.focusID == first && e.lastEnded?.seconds == 300 && e.lastEnded?.completed == false)
        #expect(abs((e.store.lastSevenDays(asOf: FocusStore.dayString(from: clock.now)).last?.minutes ?? 0) - 5) < 0.01)
        #expect(e.phase == .stopwatch && e.isRunning && e.focusID != first)
    }

    // MARK: - The focus's spans

    /// A pause is not focus: the spans the timelines draw leave it out.
    @Test func pausedTimeIsNotDrawnAsFocus() {
        let (e, clock) = makeEngine()
        let t0 = clock.now
        e.startFocus()
        clock.advance(600)
        #expect(e.focusSpans(now: clock.now) == [.init(start: t0, end: t0 + 600)])
        e.pause()
        clock.advance(300)
        #expect(e.focusSpans(now: clock.now) == [.init(start: t0, end: t0 + 600)], "paused: the span ends at the pause")
        e.resume()
        clock.advance(120)
        #expect(e.focusSpans(now: clock.now) == [.init(start: t0, end: t0 + 600), .init(start: t0 + 900, end: t0 + 1020)])
        e.stop()
        #expect(e.focusSpans(now: clock.now).isEmpty)
    }

    @Test func aBreakHasNoFocusSpans() {
        let (e, clock) = makeEngine(PomodoroConfig(autoChain: false))
        e.startFocus()
        clock.advance(25 * 60); e.tick()
        e.start()
        #expect(e.focusSpans(now: clock.now).isEmpty)
    }

    // MARK: - The minute clock

    /// What shows minutes ("Codex · 6 m") redraws once a minute, not each tick.
    @Test func theMinuteClockMovesOncePerMinute() {
        let (e, clock) = makeEngine()
        e.startFocus()
        let changed = Flag()
        withObservationTracking { _ = e.minuteNow } onChange: { changed.set() }
        clock.advance(10); e.tick()
        #expect(!changed.isSet, "a second is not a minute")
        clock.advance(55); e.tick()
        #expect(changed.isSet)
        #expect(e.minuteNow == clock.now)
        e.stop()
    }
}

/// Carries a flag out of the `@Sendable` onChange closure.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}
