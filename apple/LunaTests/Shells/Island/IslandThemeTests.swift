import Testing
import LunaDesign
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// On the island only the buddy's own voice takes its theme: the buddy's GitHub
/// message, said at the top of the Inbox. State colours — the question's cyan, approval's amber — are
/// meanings, and stay what they are for every buddy.
@MainActor
@Suite(.serialized)
struct IslandThemeTests {

    @Test(arguments: [BuddyID.luna, .ember, .sprout])
    func theBuddySpeaksInItsOwnColour(_ id: BuddyID) {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        state.buddySettings.buddy = id
        #expect(InboxIslandView.voiceHex(state) == state.theme.island)
    }
}
