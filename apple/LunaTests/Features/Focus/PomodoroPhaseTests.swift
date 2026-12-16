import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The chaining rule is the whole point of a Pomodoro timer and the easiest
/// thing to get subtly wrong: the long break lands after the Nth *focus*
/// session, not after the Nth phase of any kind.
@Suite
struct PomodoroPhaseTests {

    private let classic = PomodoroConfig()

    @Test func theClassicCycleIsFourFocusSessionsThenALongBreak() {
        var phase = PomodoroPhase.focus
        var completedFocus = 0
        var seen: [PomodoroPhase] = [phase]

        for _ in 0..<7 {
            if phase == .focus { completedFocus += 1 }
            phase = PomodoroPhase.next(after: phase, completedFocus: completedFocus, config: classic)
            seen.append(phase)
        }

        #expect(seen == [.focus, .shortBreak, .focus, .shortBreak,
                         .focus, .shortBreak, .focus, .longBreak])
    }

    @Test func aBreakAlwaysReturnsToFocus() {
        #expect(PomodoroPhase.next(after: .shortBreak, completedFocus: 1, config: classic) == .focus)
        #expect(PomodoroPhase.next(after: .longBreak, completedFocus: 4, config: classic) == .focus)
    }

    @Test func theLongBreakHonoursAShorterCycle() {
        let short = PomodoroConfig(sessionsBeforeLongBreak: 2)
        #expect(PomodoroPhase.next(after: .focus, completedFocus: 1, config: short) == .shortBreak)
        #expect(PomodoroPhase.next(after: .focus, completedFocus: 2, config: short) == .longBreak)
        // The counter keeps climbing; what matters is the multiple.
        #expect(PomodoroPhase.next(after: .focus, completedFocus: 4, config: short) == .longBreak)
        #expect(PomodoroPhase.next(after: .focus, completedFocus: 3, config: short) == .shortBreak)
    }

    @Test func theStopwatchNeverChains() {
        #expect(PomodoroPhase.next(after: .stopwatch, completedFocus: 9, config: classic) == .stopwatch)
    }

    /// Durations are unwrapped with `#require` rather than compared as
    /// optionals: `#expect(someOptionalDouble == 25 * 60)` evaluates false even
    /// when the value is 1500.0, because the bare integer literal does not
    /// infer to `TimeInterval?` inside the macro. Unwrapping first keeps both
    /// sides the same type.
    @Test func durationsComeFromTheConfigAndDefaultToTheClassicLadder() throws {
        #expect(try #require(classic.duration(of: .focus))      == TimeInterval(25 * 60))
        #expect(try #require(classic.duration(of: .shortBreak)) == TimeInterval(5 * 60))
        #expect(try #require(classic.duration(of: .longBreak))  == TimeInterval(15 * 60))
        // A stopwatch has no deadline.
        #expect(classic.duration(of: .stopwatch) == nil)

        let custom = PomodoroConfig(focusMinutes: 50, shortBreakMinutes: 10, longBreakMinutes: 30)
        #expect(try #require(custom.duration(of: .focus))      == TimeInterval(50 * 60))
        #expect(try #require(custom.duration(of: .shortBreak)) == TimeInterval(10 * 60))
        #expect(try #require(custom.duration(of: .longBreak))  == TimeInterval(30 * 60))
    }

    @Test func aZeroOrNegativeDurationIsClampedSoAPhaseCannotEndInstantly() throws {
        let silly = PomodoroConfig(focusMinutes: 0, shortBreakMinutes: -5, longBreakMinutes: 0)
        #expect(try #require(silly.duration(of: .focus))      == 60)
        #expect(try #require(silly.duration(of: .shortBreak)) == 60)
    }

    @Test func onlyFocusCountsTowardTheStreakAndTheChart() {
        #expect(PomodoroPhase.focus.isFocus)
        #expect(PomodoroPhase.stopwatch.isFocus, "a stopwatch run is focused work too")
        #expect(!PomodoroPhase.shortBreak.isFocus)
        #expect(!PomodoroPhase.longBreak.isFocus)
    }
}
