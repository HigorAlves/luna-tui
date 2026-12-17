import Testing
import Foundation
import QuartzCore
@testable import BuddyEngine

/// Delayed engine actions used to be `DispatchQueue.main.asyncAfter`, which is
/// uncancellable — hence the hand-rolled `greetToken` guard in every closure —
/// and which fired even while the engine was paused. They are now a queue
/// drained by `update(dt:)`.
@MainActor
struct SchedulerTests {
    private let clock = ManualClock()

    /// The engine's clock is the test's own, so no test waits for real time.
    private func makeEngine() -> BotEngine {
        let engine = BotEngine()
        engine.clock = { [clock] in clock.now }
        return engine
    }

    private func step(_ engine: BotEngine, afterMs ms: UInt64) {
        clock.advance(by: Double(ms) / 1000)
        engine.update(dt: Double(ms) / 1000)
    }

    @Test func actionRunsOnceItsDelayHasElapsed() {
        let engine = makeEngine()
        let calls = Counter()
        engine.after(0.04) { _ in calls.bump() }

        engine.update(dt: 0.001)
        #expect(calls.value == 0, "must not run early")

        step(engine, afterMs: 60)
        #expect(calls.value == 1)

        step(engine, afterMs: 20)
        #expect(calls.value == 1, "must not repeat")
    }

    @Test func actionsRunInDueOrder() {
        let engine = makeEngine()
        var order: [Int] = []
        engine.after(0.03) { _ in order.append(2) }
        engine.after(0.01) { _ in order.append(1) }

        step(engine, afterMs: 60)
        #expect(order == [1, 2])
    }

    @Test func cancellingAGroupDropsItsPendingActions() {
        let engine = makeEngine()
        let greet = Counter(), other = Counter()
        engine.after(0.03, group: .greet) { _ in greet.bump() }
        engine.after(0.03) { _ in other.bump() }

        engine.cancel(.greet)
        step(engine, afterMs: 60)

        #expect(greet.value == 0, "cancelled")
        #expect(other.value == 1, "ungrouped action is untouched")
    }

    /// The engine is paused while the island is hidden, so a pending action can
    /// become badly overdue. Firing a 10-minute-late animation step looks worse
    /// than skipping it, so stale actions are dropped.
    @Test func staleActionsAreDroppedRatherThanFiredLate() {
        let engine = makeEngine()
        let calls = Counter()
        engine.after(0.01) { _ in calls.bump() }

        // Simulate the engine being paused well past the grace window.
        clock.advance(by: BotEngine.staleActionGrace + 0.1)
        engine.update(dt: 0.016)

        #expect(calls.value == 0, "overdue beyond the grace window → dropped")
    }

    @Test func anActionMayScheduleAnother() {
        let engine = makeEngine()
        let second = Counter()
        engine.after(0.01) { e in
            e.after(0.01) { _ in second.bump() }
        }

        step(engine, afterMs: 30)
        #expect(second.value == 0, "the nested action is not run in the same pass")

        step(engine, afterMs: 30)
        #expect(second.value == 1)
    }

    // MARK: - Greeting cancellation

    @Test func interruptingAGreetingCancelsItsRemainingSteps() {
        let engine = makeEngine()
        engine.greet()
        #expect(engine.pendingActionCount > 0, "greeting queues its later steps")

        engine.interruptGreet()
        #expect(engine.pendingActionCount == 0, "interrupting clears them")
    }

    @Test func restartingAGreetingReplacesTheFirst() {
        let engine = makeEngine()
        engine.greet()
        let first = engine.pendingActionCount
        engine.greet()
        #expect(engine.pendingActionCount == first,
                "a second greeting must not stack a second choreography")
    }

    @Test func greetingSchedulesItsWholeChoreography() {
        let engine = makeEngine()
        engine.greet()
        // 0.225 hands+squash, 0.495 blink, 1.35 blink, 1.395 retract, 1.575 happy eyes
        #expect(engine.pendingActionCount == 5)
    }
}
