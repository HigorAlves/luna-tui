import Testing
import LunaDesign
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Snapping lights in the buddy's own colour on the island, whichever buddy
/// it is, and the footprint keeps reading on the real screen, light window
/// or dark.
@MainActor
@Suite(.serialized)
struct SnapAccentTests {

    private let ember = BuddyTheme.of(.ember, overrides: [:])
    private let sprout = BuddyTheme.of(.sprout, overrides: [:])

    @Test func theHighlightIsTheBuddysIslandColour() {
        #expect(SnapAccent(ember).hex == ember.island)
        #expect(SnapAccent(sprout).hex == sprout.island)
        #expect(SnapAccent(ember).hex != SnapAccent(sprout).hex, "two buddies, two colours")
    }

    @Test func textOnTheHighlightIsTheThemesOwnOnAccent() {
        #expect(SnapAccent(ember).onHex == ember.dark.onAccent)
        #expect(SnapAccent(sprout).onHex == sprout.dark.onAccent)
    }

    @Test func aRecolouredBuddyRelightsIt() {
        let seed = Buddies.design(.ember).themeSeed.key
        let blue = BuddyTheme.of(.ember, overrides: [seed: "#2F6BFF"])
        #expect(SnapAccent(blue).hex == blue.island)
        #expect(SnapAccent(blue) != SnapAccent(ember))
    }

    /// The island is read in the body, through the state: the chosen buddy's.
    @Test(arguments: [BuddyID.luna, .ember, .sprout])
    func theIslandsSnappingIsTheChosenBuddys(_ id: BuddyID) {
        let state = IslandState.shared, saved = state.buddySettings
        defer { state.buddySettings = saved }
        state.buddySettings.buddy = id
        #expect(SnapAccent.of(state) == SnapAccent(state.theme))
        #expect(SnapAccent.of(state).hex == state.theme.island)
    }

    /// The footprint lies over any window. Its line, the island colour, holds
    /// 3:1 on a dark one; on a white one the island colour alone holds only
    /// 1.8–2.9:1, so a rim of the same hue darkened for a light page outlines
    /// it and holds 3:1 there (and about 3:1, 2.98 at the least, on #F5F5F5).
    @Test(arguments: BuddyID.allCases)
    func theFootprintReadsOnALightWindowAndADarkOne(_ id: BuddyID) {
        let theme = BuddyTheme.of(id, overrides: [:])
        let accent = SnapAccent(theme)
        #expect(OKLCH.contrast(accent.hex, "#1E1E1E") >= 3, "\(id) line on a dark window")
        #expect(OKLCH.contrast(accent.rimHex, "#FFFFFF") >= 3, "\(id) rim on a white window")
        #expect(OKLCH.contrast(accent.rimHex, theme.light.page) >= 3, "\(id) rim on a light page")
        #expect(OKLCH.contrast(accent.rimHex, "#F5F5F5") >= 2.95, "\(id) rim on a light grey window")
    }

    /// Even a buddy the user painted pale yellow keeps a rim that reads on white.
    @Test func aPaleBuddyStillOutlinesItsFootprint() {
        let seed = Buddies.design(.sol).themeSeed.key
        let pale = SnapAccent(BuddyTheme.of(.sol, overrides: [seed: "#FFF59D"]))
        #expect(OKLCH.contrast(pale.rimHex, "#FFFFFF") >= 3)
        #expect(OKLCH.contrast(pale.hex, "#1E1E1E") >= 3)
    }

    @Test func aCoreAnimationColourIsTheHexInSRGB() {
        let c = SnapAccent.cgColor("#FF7A2E", alpha: 0.16)
        #expect(RGB(c).hex == "#FF7A2E")
        #expect(abs(c.alpha - 0.16) < 0.001)
    }
}
