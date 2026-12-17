import Testing
import Observation
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// `withObservationTracking`'s `onChange` is `@Sendable`; this carries its
/// flag out.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// The week's chart and Home's "Focus today" read the focus history. Built
/// in the same body as the countdown, they were redone on every 1 Hz tick:
/// seven days of calendar arithmetic for a picture that had not changed.
@MainActor
@Suite(.serialized)
struct FocusWeekTests {

    final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var t = Date(timeIntervalSince1970: 1_767_225_600)
        var now: Date { lock.lock(); defer { lock.unlock() }; return t }
        func advance(_ seconds: TimeInterval) { lock.lock(); t += seconds; lock.unlock() }
    }

    private func makeEngine() -> (PomodoroEngine, TestClock) {
        let clock = TestClock()
        return (PomodoroEngine(config: PomodoroConfig(), history: nil, now: { clock.now }), clock)
    }

    @Test func aTickDoesNotInvalidateTheWeeksCard() {
        let (engine, clock) = makeEngine()
        engine.start()
        defer { engine.stop() }
        let invalidated = Flag()
        withObservationTracking {
            _ = FocusWeekCard.week(of: engine)
        } onChange: { invalidated.set() }

        clock.advance(1)
        engine.tick()
        #expect(!invalidated.isSet, "the chart reads the history, which a tick does not write")
    }

    @Test func aTickDoesNotInvalidateHomesFocusToday() {
        let (engine, clock) = makeEngine()
        engine.start()
        defer { engine.stop() }
        let invalidated = Flag()
        withObservationTracking {
            _ = HomeView.focusTodayMinutes(engine)
        } onChange: { invalidated.set() }

        clock.advance(1)
        engine.tick()
        #expect(!invalidated.isSet)
    }

    /// The control: the countdown beside them is invalidated by the same
    /// tick, so the two tests above can fail.
    @Test func theSameTickDoesInvalidateTheCountdown() {
        let (engine, clock) = makeEngine()
        engine.start()
        defer { engine.stop() }
        let invalidated = Flag()
        withObservationTracking {
            _ = engine.progress
        } onChange: { invalidated.set() }

        clock.advance(1)
        engine.tick()
        #expect(invalidated.isSet)
    }

    /// Reading only the store must not freeze the chart: time banked is a
    /// write to it.
    @Test func bankedFocusStillInvalidatesTheWeeksCard() {
        let (engine, clock) = makeEngine()
        engine.start()
        let invalidated = Flag()
        withObservationTracking {
            _ = FocusWeekCard.week(of: engine)
        } onChange: { invalidated.set() }

        clock.advance(5 * 60)
        engine.stop()
        #expect(invalidated.isSet)
        #expect(abs((FocusWeekCard.week(of: engine).days.last?.minutes ?? 0) - 5) < 0.01)
    }

    /// The Pomodoro surfaces use no `TimelineView` (CLAUDE.md), the new card
    /// included.
    @Test func theFocusTabStillHasNoTimeline() throws {
        let folder = LunaSources.root.appendingPathComponent("Features/Focus/Island").path
        for file in try FileManager.default.contentsOfDirectory(atPath: folder) where file.hasSuffix(".swift") {
            let source = try String(contentsOfFile: "\(folder)/\(file)", encoding: .utf8)
            #expect(!source.contains("TimelineView("), "\(file)")
        }
        let tab = try String(contentsOfFile: "\(folder)/PomodoroView.swift", encoding: .utf8)
        #expect(tab.contains("FocusWeekCard(engine: engine"))
    }

    private var repoRoot: String {
        // LunaTests/Views/FocusWeekTests.swift -> apple/, the Xcode project root
        LunaSources.appRoot
            .path
    }
}
