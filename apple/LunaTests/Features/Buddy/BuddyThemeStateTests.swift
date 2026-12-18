import Testing
import LunaDesign
import Observation
import Foundation
@testable import Luna
import LunaCore
@testable import BuddyEngine

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// The theme follows the buddy the user picks and the colours they give it,
/// and a view reading it is told when either changes.
@MainActor
@Suite(.serialized)
struct BuddyThemeStateTests {

    @Test func theThemeIsTheChosenBuddys() {
        var s = BuddySettings()
        #expect(s.theme == BuddyTheme.of(.luna, overrides: [:]))
        s.buddy = .sprout
        #expect(s.theme == BuddyTheme.of(.sprout, overrides: [:]))
    }

    @Test func theThemeTakesTheBuddysOwnOverrides() {
        var s = BuddySettings()
        s.buddy = .ember
        s.setColor("#2F6BFF", for: "outer", of: .ember)
        s.setColor("#00FF00", for: "outer", of: .miso)
        #expect(s.theme == BuddyTheme.of(.ember, overrides: ["outer": "#2F6BFF"]))
    }

    @Test(.tags(.ui)) func switchingBuddyTellsTheThemesReaders() {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        let told = Flag()
        withObservationTracking { _ = state.theme } onChange: { told.set() }
        state.buddySettings.buddy = saved.buddy == .sol ? .hoot : .sol
        #expect(told.isSet)
        #expect(state.theme == state.buddySettings.theme)
    }

    @Test(.tags(.ui)) func recolouringTellsTheThemesReaders() {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        let told = Flag()
        withObservationTracking { _ = state.theme } onChange: { told.set() }
        let id = state.buddySettings.buddy
        state.buddySettings.setColor("#2F6BFF", for: Buddies.design(id).themeSeed.key, of: id)
        #expect(told.isSet)
    }
}
