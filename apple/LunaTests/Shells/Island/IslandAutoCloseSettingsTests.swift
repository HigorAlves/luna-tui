import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// "Close the island after N seconds idle" and "Hide the buddy after N minutes away"
/// both had a Settings field, a `UserDefaults` round-trip and an in-island
/// stepper — and nothing read them. `IslandStateMachine` used its hard-coded
/// 15s / 60s instead, so turning either dial changed nothing at all.
@MainActor
@Suite
struct IslandAutoCloseSettingsTests {
    private let ring = AlarmRing()

    @Test func settingsDriveBothDelays() {
        let fsm = IslandStateMachine()
        fsm.applySettings(autoClose: 42, absence: 300)
        #expect(fsm.homeToCompactDelay == 42)
        #expect(fsm.compactToHiddenDelay == 300)
    }

    @Test func theDefaultSettingsReproduceTheShippedDelays() {
        // autoCloseInterval defaults to 15s and matches the old homeToCompactDelay.
        // absenceInterval defaults to 3 minutes, which is what the Settings copy
        // promises — the old hard-coded compactToHiddenDelay of 60s did not.
        let fsm = IslandStateMachine()
        fsm.applySettings(autoClose: 15, absence: 3 * 60)
        #expect(fsm.homeToCompactDelay == 15)
        #expect(fsm.compactToHiddenDelay == 180)
    }

    @Test func nonPositiveValuesAreClampedSoTheIslandNeverClosesInstantly() {
        let fsm = IslandStateMachine()
        fsm.applySettings(autoClose: 0, absence: -5)
        #expect(fsm.homeToCompactDelay >= 1)
        #expect(fsm.compactToHiddenDelay >= 1)
    }

    /// The delays are not just stored — they are what the scheduled transition
    /// actually waits for.
    @Test func theConfiguredDelayIsWhatHomeToCompactWaitsFor() {
        let fsm = IslandStateMachine()
        fsm.schedule = ring.schedule
        fsm.applySettings(autoClose: 10, absence: 10)    // long enough not to fire
        fsm.launch()                                      // -> greeting
        fsm.mouseLeft()                                   // greeting -> compact
        fsm.click()                                       // compact -> home
        #expect(fsm.state == .home)

        let before = DispatchTime.now()
        fsm.mouseLeft()
        ring.fire(upTo: before + 9)
        #expect(fsm.state == .home, "a 10s collapse delay must not have elapsed yet")
        #expect(ring.live.contains { $0 >= before + 10 }, "the alarm waits the configured 10 s")

        fsm.applySettings(autoClose: 1, absence: 1)
        #expect(fsm.homeToCompactDelay == 1, "a later settings change reaches the FSM")
    }

    /// Off: the island stays open until you leave it closed yourself.
    @Test func offNeverClosesWhenIdle() {
        let fsm = IslandStateMachine()
        fsm.schedule = ring.schedule
        fsm.applySettings(autoClose: 0, absence: 10)
        #expect(!fsm.closesWhenIdle)
        fsm.homeToCompactDelay = 0.01
        fsm.launch(); fsm.mouseLeft(); fsm.click()
        fsm.mouseLeft()
        ring.fire(upTo: .now() + 1)
        #expect(fsm.state == .home, "Off must not collapse the island")
        fsm.applySettings(autoClose: 15, absence: 10)
        #expect(fsm.closesWhenIdle)
    }
}
