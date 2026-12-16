import Testing
import Foundation
import Observation
@testable import Luna
import LunaCore
import LunaDesign

/// `IslandStateMachine` encodes every island open/close rule in SPEC §3 and had
/// no tests at all, despite being the most testable class in the app: pure, no
/// AppKit, and all four delays exposed as `var` for exactly this purpose.
///
/// Scheduled transitions are driven by setting the delays to 0 and letting the
/// main queue drain — never by sleeping for the real 15 / 60 / 0.6 / 10 seconds.
@MainActor
struct IslandStateMachineTests {

    /// All delays 0 so `asyncAfter` work items land on the next main-queue turn.
    private func makeFSM() -> IslandStateMachine {
        let fsm = IslandStateMachine()
        fsm.homeToCompactDelay = 0
        fsm.compactToHiddenDelay = 0
        fsm.greetAutoCollapseDelay = 0
        fsm.greetHoverCollapseDelay = 0
        return fsm
    }

    /// Lets any `DispatchQueue.main.asyncAfter(deadline: .now())` work item run.
    private func drainMainQueue() async {
        try? await Task.sleep(for: .milliseconds(30))
    }

    // MARK: - Initial state

    @Test func startsHidden() {
        #expect(makeFSM().state == .hidden)
    }

    // MARK: - launch()

    @Test func launchGoesStraightToGreeting() {
        let fsm = makeFSM()
        fsm.launch()
        #expect(fsm.state == .greeting)
    }

    @Test func launchReportsTheTransitionWithBothStates() {
        let fsm = makeFSM()
        var seen: [(IslandStateMachine.State, IslandStateMachine.State)] = []
        fsm.onTransition = { seen.append(($0, $1)) }
        fsm.launch()
        #expect(seen.count == 1)
        #expect(seen.first?.0 == .hidden)
        #expect(seen.first?.1 == .greeting)
    }

    @Test func launchingTwiceDoesNotReportASecondTransition() {
        let fsm = makeFSM()
        fsm.launch()
        var extra = 0
        fsm.onTransition = { _, _ in extra += 1 }
        fsm.launch()                       // already .greeting — transition() guards it
        #expect(fsm.state == .greeting)
        #expect(extra == 0)
    }

    /// Absence hides an island with nothing to say. One with a session at
    /// work or an approval waiting stays, however long the pointer is away.
    @Test func aClosedIslandWithSomethingToSayDoesNotHide() async {
        let fsm = makeFSM()
        var busy = true
        fsm.holdsCompact = { busy }
        fsm.mouseEntered()                 // → .compact
        fsm.mouseLeft()                    // schedules compact → hidden
        for _ in 0..<3 { await drainMainQueue() }
        #expect(fsm.state == .compact)
        busy = false
        for _ in 0..<3 { await drainMainQueue() }
        #expect(fsm.state == .hidden)
    }

    // MARK: - mouseEntered()

    @Test func hoveringWhileHiddenOpensTheCompactIsland() {
        let fsm = makeFSM()
        fsm.mouseEntered()
        #expect(fsm.state == .compact)
    }

    @Test func hoveringWhileCompactCancelsThePendingHide() async {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.mouseLeft()                    // schedules compact → hidden
        fsm.mouseEntered()                 // must cancel that
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    @Test func hoveringWhileHomeCancelsThePendingCollapse() async {
        let fsm = makeFSM()
        fsm.mouseEntered()
        fsm.click()                        // → .home
        fsm.mouseLeft()                    // schedules home → compact
        fsm.mouseEntered()                 // must cancel that
        await drainMainQueue()
        #expect(fsm.state == .home)
    }

    @Test func hoveringDuringTheGreetingExtendsItToTheHoverDelay() async {
        let fsm = makeFSM()
        fsm.greetHoverCollapseDelay = 5    // long enough that it must not fire here
        fsm.launch()                       // → .greeting
        fsm.mouseEntered()
        await drainMainQueue()
        #expect(fsm.state == .greeting, "the 5s hover timer must not have fired yet")
    }

    // MARK: - mouseLeft()

    @Test func leavingWhileHiddenDoesNothing() async {
        let fsm = makeFSM()
        fsm.mouseLeft()
        await drainMainQueue()
        #expect(fsm.state == .hidden)
    }

    @Test func leavingWhileCompactEventuallyHides() async {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.mouseLeft()
        await drainMainQueue()
        #expect(fsm.state == .hidden)
    }

    @Test func leavingWhileHomeEventuallyCollapsesToCompact() async {
        let fsm = makeFSM()
        fsm.mouseEntered()
        fsm.click()                        // → .home
        fsm.mouseLeft()
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    @Test func leavingDuringTheGreetingInterruptsItImmediately() {
        let fsm = makeFSM()
        fsm.greetHoverCollapseDelay = 999  // prove the collapse is not the timer firing
        fsm.launch()                       // → .greeting
        fsm.mouseEntered()                 // arms the long hover timer
        fsm.mouseLeft()
        #expect(fsm.state == .compact, "greeting must collapse synchronously, not via the timer")
    }

    // MARK: - click()

    @Test func clickingWhileCompactExpandsToHome() {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.click()
        #expect(fsm.state == .home)
    }

    @Test func clickIsIgnoredWhileHidden() {
        let fsm = makeFSM()
        fsm.click()
        #expect(fsm.state == .hidden)
    }

    @Test func clickIsIgnoredWhileAlreadyHome() {
        let fsm = makeFSM()
        fsm.mouseEntered()
        fsm.click()                        // → .home
        fsm.click()                        // guarded no-op
        #expect(fsm.state == .home)
    }

    @Test func clickIsIgnoredWhileGreeting() {
        let fsm = makeFSM()
        fsm.launch()                       // → .greeting
        fsm.click()
        #expect(fsm.state == .greeting)
    }

    // MARK: - greetComplete()

    @Test func greetCompleteSchedulesTheAutoCollapse() async {
        let fsm = makeFSM()
        fsm.launch()                       // → .greeting
        fsm.greetComplete()
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    @Test func greetCompleteIsIgnoredUnlessGreeting() async {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact, not .greeting
        fsm.greetComplete()
        await drainMainQueue()
        #expect(fsm.state == .compact, "greetComplete must not drive a non-greeting state")
    }

    @Test func greetCompleteDoesNotOverrideARunningHoverTimer() async {
        let fsm = makeFSM()
        fsm.greetHoverCollapseDelay = 5    // armed by mouseEntered, must win
        fsm.greetAutoCollapseDelay = 0     // would fire instantly if it replaced the hover timer
        fsm.launch()                       // → .greeting
        fsm.mouseEntered()                 // arms the 5s hover timer
        fsm.greetComplete()                // must NOT reschedule to 0
        await drainMainQueue()
        #expect(fsm.state == .greeting, "the longer hover timer must survive greetComplete")
    }

    // MARK: - reveal()

    @Test func revealOpensTheCompactIslandFromHidden() {
        let fsm = makeFSM()
        fsm.reveal()
        #expect(fsm.state == .compact)
    }

    @Test func revealAlsoArmsTheHideTimer() async {
        let fsm = makeFSM()
        fsm.reveal()
        await drainMainQueue()
        #expect(fsm.state == .hidden, "reveal() schedules compact → hidden")
    }

    @Test func revealLeavesAnOpenIslandAlone() {
        let fsm = makeFSM()
        fsm.mouseEntered()
        fsm.click()                        // → .home
        fsm.reveal()
        #expect(fsm.state == .home)
    }

    // MARK: - reveal() while compact: a session at work is not absence

    /// Every hook event reveals. Before they came through here, the first one
    /// after a hide set the island compact behind the machine's back, with no
    /// timer: "Hide the buddy after" held only until a session spoke.
    @Test func aRevealedIslandHidesAgainAfterTheAbsenceDelay() async {
        let fsm = makeFSM()
        fsm.reveal()
        #expect(fsm.compactHideDue != nil, "the hide is armed")
        await drainMainQueue()
        #expect(fsm.state == .hidden)
        #expect(fsm.compactHideDue == nil)
    }

    /// Otherwise the island would hide under a working session at the end of
    /// each delay and come back at its next event, blinking.
    @Test func aRevealWhileCompactPushesThePendingHideBack() throws {
        let fsm = makeFSM()
        fsm.compactToHiddenDelay = 60
        fsm.reveal()                       // → .compact, hide armed
        let first = try #require(fsm.compactHideDue)
        fsm.compactToHiddenDelay = 120     // stands in for time passing
        fsm.reveal()
        let second = try #require(fsm.compactHideDue)
        #expect(fsm.state == .compact)
        #expect(second > first)
    }

    @Test func aPushedHideFiresAtItsNewTimeNotTheOldOne() async throws {
        let fsm = makeFSM()
        var hiddenAt: DispatchTime?
        fsm.onTransition = { _, to in if to == .hidden { hiddenAt = .now() } }
        fsm.compactToHiddenDelay = 0.1
        fsm.reveal()                       // armed for 0.1 s from here
        fsm.compactToHiddenDelay = 0.4
        fsm.reveal()                       // pushed to 0.4 s from here
        let due = try #require(fsm.compactHideDue)

        for _ in 0..<500 where fsm.state != .hidden { try? await Task.sleep(for: .milliseconds(10)) }
        let hidden = try #require(hiddenAt, "it still hides once the session goes quiet")
        #expect(hidden >= due, "the time it was first armed for must not hide it")
    }

    /// The pointer resting on the island cancels the hide. A work event must
    /// not arm one again, or the island would leave from under the pointer.
    @Test func aRevealDoesNotArmAHideThePointerCancelled() async {
        let fsm = makeFSM()
        fsm.reveal()                       // → .compact, hide armed
        fsm.mouseEntered()                 // cancelled
        fsm.reveal()
        #expect(fsm.compactHideDue == nil)
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    @Test func aRevealReportsNoTransitionWhileCompact() {
        let fsm = makeFSM()
        fsm.reveal()
        var extra = 0
        fsm.onTransition = { _, _ in extra += 1 }
        fsm.reveal()
        #expect(extra == 0, "no second peek, no sound")
    }

    @Test func theHideIsPendingOnlyWhileThePointerIsAway() {
        let fsm = makeFSM()
        fsm.compactToHiddenDelay = 60
        fsm.mouseEntered()                 // → .compact, the pointer on it
        #expect(fsm.compactHideDue == nil)
        fsm.mouseLeft()
        #expect(fsm.compactHideDue != nil)
        fsm.mouseEntered()
        #expect(fsm.compactHideDue == nil)
    }

    // MARK: - The home collapse's deadline

    /// The countdown bar runs out at this moment. It used to count from when
    /// the island opened, which is not when the collapse starts counting.
    @Test func theCollapseIsDueOnlyWhileThePointerIsAway() throws {
        let fsm = makeFSM()
        fsm.homeToCompactDelay = 15
        fsm.mouseEntered()
        fsm.click()                        // → .home, the pointer on it
        #expect(fsm.homeCollapseDue == nil)
        let before = DispatchTime.now()
        fsm.mouseLeft()
        let due = try #require(fsm.homeCollapseDue)
        #expect(due >= before + 15 && due <= .now() + 15, "the delay, counted from when the pointer left")
        fsm.mouseEntered()
        #expect(fsm.homeCollapseDue == nil, "back on the island: nothing is counting down")
    }

    @Test func theDeadlineIsGoneOnceTheIslandHasClosed() async {
        let fsm = makeFSM()
        fsm.mouseEntered()
        fsm.click()
        fsm.mouseLeft()
        #expect(fsm.homeCollapseDue != nil)
        await drainMainQueue()
        #expect(fsm.state == .compact)
        #expect(fsm.homeCollapseDue == nil)
    }

    @Test func anIslandOpenedElsewhereHasADeadlineUnlessHovered() {
        let fsm = makeFSM()
        fsm.homeToCompactDelay = 15
        fsm.openedElsewhere(hovering: true)
        #expect(fsm.homeCollapseDue == nil)
        fsm.openedElsewhere(hovering: false)
        #expect(fsm.homeCollapseDue != nil)
        fsm.closedElsewhere(hovering: true)
        #expect(fsm.homeCollapseDue == nil, "closed by Escape or a button: nothing left to count")
    }

    @Test func noDeadlineWithAutoCloseOff() {
        let fsm = makeFSM()
        fsm.applySettings(autoClose: 15, absence: 60)
        fsm.openedElsewhere(hovering: false)
        #expect(fsm.homeCollapseDue != nil)
        fsm.applySettings(autoClose: 0, absence: 60)
        #expect(fsm.homeCollapseDue == nil)
        fsm.mouseLeft()
        #expect(fsm.homeCollapseDue == nil, "Off: leaving the island starts no countdown")
    }

    /// Held open — an approval waiting, a pinned view — the island is not on
    /// its way to closing, so there is no deadline for the bar to count down
    /// to; one appears when the hold lets go.
    @Test func aHeldIslandHasNoDeadlineUntilItIsLetGo() async throws {
        let fsm = makeFSM()
        fsm.homeToCompactDelay = 0.05
        var held = true
        fsm.holdsOpen = { held }
        fsm.openedElsewhere(hovering: false)
        #expect(fsm.homeCollapseDue == nil)
        try? await Task.sleep(for: .milliseconds(120))   // the timer came due, and re-armed
        #expect(fsm.homeCollapseDue == nil)
        #expect(fsm.state == .home)
        held = false
        for _ in 0..<100 where fsm.homeCollapseDue == nil && fsm.state == .home { try? await Task.sleep(for: .milliseconds(10)) }
        #expect(fsm.homeCollapseDue != nil || fsm.state == .compact, "let go, it closes like any other")
    }

    /// Only the deadline is observed. The controller applies its settings
    /// from inside an observation of `IslandState`; were `state` tracked too,
    /// every open and close would re-apply them.
    @Test func onlyTheDeadlineIsObserved() {
        /// `onChange` is `@Sendable`: it cannot count in a captured `var`.
        final class Count: @unchecked Sendable { var value = 0 }

        let fsm = makeFSM()
        fsm.homeToCompactDelay = 15
        let others = Count()
        withObservationTracking {
            _ = fsm.state; _ = fsm.compactHideDue; _ = fsm.closesWhenIdle; _ = fsm.homeToCompactDelay
        } onChange: { others.value += 1 }
        fsm.mouseEntered(); fsm.click(); fsm.mouseLeft(); fsm.cancelTimers()
        fsm.applySettings(autoClose: 20, absence: 60)
        #expect(others.value == 0)

        let deadline = Count()
        withObservationTracking { _ = fsm.homeCollapseDue } onChange: { deadline.value += 1 }
        fsm.openedElsewhere(hovering: false)
        #expect(deadline.value == 1)
    }

    // MARK: - cancelTimers()

    @Test func cancelTimersStopsAPendingHide() async {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.mouseLeft()                    // schedules compact → hidden
        fsm.cancelTimers()
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    @Test func cancelTimersStopsAPendingHomeCollapse() async {
        let fsm = makeFSM()
        fsm.mouseEntered()
        fsm.click()                        // → .home
        fsm.mouseLeft()                    // schedules home → compact
        fsm.cancelTimers()
        await drainMainQueue()
        #expect(fsm.state == .home)
    }

    @Test func cancelTimersStopsAPendingGreetCollapse() async {
        let fsm = makeFSM()
        fsm.launch()                       // → .greeting
        fsm.greetComplete()                // schedules greeting → compact
        fsm.cancelTimers()
        await drainMainQueue()
        #expect(fsm.state == .greeting)
    }

    // MARK: - Timer guards

    @Test func aStaleHideTimerDoesNotFireAfterTheStateMovedOn() async {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.mouseLeft()                    // schedules compact → hidden
        fsm.click()                        // → .home; the work item's guard must now fail
        await drainMainQueue()
        #expect(fsm.state == .home, "the compact-hide item must no-op once the state left .compact")
    }

    @Test func everyTransitionIsReportedInOrder() async {
        let fsm = makeFSM()
        var seen: [IslandStateMachine.State] = []
        fsm.onTransition = { _, to in seen.append(to) }
        fsm.mouseEntered()                 // → .compact
        fsm.click()                        // → .home
        fsm.mouseLeft()                    // → .compact (via timer)
        await drainMainQueue()
        #expect(seen == [.compact, .home, .compact])
    }

    // MARK: - Opened or closed by something else

    /// The buddy speaking up (GitHub) and Claude Code alerts open the island
    /// without a click. It must still close after the idle delay — before this
    /// the FSM stayed .compact and the island stayed open for good.
    @Test func anIslandOpenedElsewhereClosesWhenIdle() async {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.mouseLeft()
        var seen: [IslandStateMachine.State] = []
        fsm.onTransition = { _, to in seen.append(to) }
        fsm.openedElsewhere(hovering: false)
        #expect(fsm.state == .home)
        #expect(seen.isEmpty, "the island is already open: reporting .home would reopen it on the default view")
        await drainMainQueue()
        #expect(fsm.state == .compact)
        #expect(seen == [.compact])
    }

    @Test func anIslandOpenedElsewhereDuringTheGreetingClosesWhenIdle() async {
        let fsm = makeFSM()
        fsm.launch()                       // → .greeting
        fsm.openedElsewhere(hovering: false)
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    @Test func anIslandOpenedElsewhereStaysOpenWhileHovered() async {
        let fsm = makeFSM()
        fsm.openedElsewhere(hovering: true)
        await drainMainQueue()
        #expect(fsm.state == .home)
        fsm.mouseLeft()
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    /// A pinned island (an approval, a question, a finished pin) is not idle.
    @Test func theIdleCollapseWaitsWhileTheIslandIsHeldOpen() async {
        let fsm = makeFSM()
        var held = true
        fsm.holdsOpen = { held }
        fsm.openedElsewhere(hovering: false)
        await drainMainQueue()
        #expect(fsm.state == .home)
        held = false
        await drainMainQueue()
        #expect(fsm.state == .compact)
    }

    /// Escape, a button or a finished pin closes the island directly; the FSM
    /// must follow, or a click on the compact island does nothing.
    @Test func anIslandClosedElsewhereCanBeClickedOpenAgain() {
        let fsm = makeFSM()
        fsm.mouseEntered()                 // → .compact
        fsm.click()                        // → .home
        var seen: [IslandStateMachine.State] = []
        fsm.onTransition = { _, to in seen.append(to) }
        fsm.closedElsewhere(hovering: true)
        #expect(fsm.state == .compact)
        #expect(seen.isEmpty)
        fsm.click()
        #expect(fsm.state == .home)
    }

    @Test func anIslandClosedElsewhereHidesWhenTheMouseIsAway() async {
        let fsm = makeFSM()
        fsm.openedElsewhere(hovering: true)
        fsm.closedElsewhere(hovering: false)
        await drainMainQueue()
        #expect(fsm.state == .hidden)
    }
}
