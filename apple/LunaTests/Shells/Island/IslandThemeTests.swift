import Testing
import LunaDesign
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// On the island only the buddy's own voice takes its theme: the buddy's GitHub
/// message, said at the top of the Inbox. State colours — the question's cyan, approval's amber — are
/// meanings, and stay what they are for every buddy.
@MainActor
@Suite(.serialized, .tags(.ui))
struct IslandThemeTests {

    @Test func theBuddySpeaksInItsOwnColour() {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        for id in [BuddyID.luna, .ember, .sprout] {
            state.buddySettings.buddy = id
            #expect(InboxIslandView.voiceHex(state) == state.theme.island, "\(id)")
        }
    }
}
