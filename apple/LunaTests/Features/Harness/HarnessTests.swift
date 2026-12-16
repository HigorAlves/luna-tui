import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Sanity check that the test target is wired to the app target.
struct HarnessTests {
    @Test func everyBotStateHasAConfig() {
        // BotEngine force-unwraps BotStates[state], so a missing entry is a crash.
        for state in BotState.allCases {
            #expect(BotStates[state] != nil, "no config for \(state)")
        }
        #expect(BotStates.count == BotState.allCases.count)
    }
}
