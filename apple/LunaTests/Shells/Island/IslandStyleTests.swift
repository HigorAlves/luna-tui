import Testing
import LunaDesign
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// One meter scale for the whole island, in the states' own colours.
@Suite
struct IslandStyleTests {
    @Test(arguments: [(0, BotState.finished), (59, .finished), (60, .approval), (84, .approval), (85, .error), (100, .error)])
    func theMeterScale(_ percent: Int, _ state: BotState) {
        #expect(IslandStyle.meterHex(percent) == state.hex)
    }
}

/// Each state's colour, shared by glyphs, chips and the buddy's glow.
@Suite
struct StateColourTests {
    @Test(arguments: [(BotState.working, "#50ABFB"), (.thinking, "#B888FA"), (.searching, "#8D9BFF"),
                      (.approval, "#D69715"), (.question, "#15B9CC"), (.error, "#FB7570"),
                      (.finished, "#14C37C"), (.ratelimit, "#F38230"), (.dizzy, "#EE74B3"), (.idle, "#A0A5AC")])
    func eachStateHasItsColour(_ state: BotState, _ hex: String) {
        #expect(state.hex == hex)
    }

    /// The written-out values are the palette's rule, not a hand pick.
    @Test(arguments: BotState.allCases)
    func everyColourComesFromThePalette(_ state: BotState) {
        #expect(state.hex == StatePalette.derive(state))
    }

    /// Bright enough on the island's black, and dark ink reads on top of it.
    @Test(arguments: BotState.allCases)
    func everyColourReadsOnBlackAndUnderInk(_ state: BotState) {
        #expect(OKLCH.contrast(state.hex, "#000000") >= 7)
        #expect(OKLCH.contrast(state.hex, "#090B0F") >= 7)
    }

    /// The buddy wears the same colour as the glyph.
    @Test(arguments: BotState.allCases)
    func theEngineWearsTheStateColour(_ state: BotState) throws {
        let cfg = try #require(BotStates[state])
        #expect(RGB(cfg.color) == RGB(hex: state.hex))
    }
}

/// The island's neutrals, each a lightness on one grey.
@Suite
struct NeutralRampTests {
    @Test(arguments: [(0.15, "#090B0F"), (0.17, "#0D1013"), (0.20, "#14161A"), (0.55, "#6E7276"), (0.76, "#AEB1B6"),
                      (0.78, "#B4B8BC"), (0.84, "#C7CBD0"), (0.88, "#D4D8DD"), (0.94, "#E8EBF1"), (0.975, "#F3F7FC")])
    func eachNeutralIsALightness(_ lightness: Double, _ hex: String) {
        #expect(StatePalette.neutral(lightness) == hex)
    }
}
