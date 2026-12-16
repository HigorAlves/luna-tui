import Testing
import LunaDesign
import CoreGraphics
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Each buddy's theme, derived from one colour of its own body. The values
/// are docs/design/themes/buddy-themes.html's; change both together.
@MainActor
struct BuddyThemeTests {

    /// Light accent, dark accent, and the button text on each, as the study draws them.
    private static let study: [(BuddyID, String, String, String, String)] = [
        (.luna,   "#5F6BDA", "#8495FA", "#FFFFFF", "#111111"),
        (.chip,   "#6A8DD8", "#799DE9", "#111111", "#111111"),
        (.wisp,   "#768CCD", "#A3BBFF", "#111111", "#111111"),
        (.miso,   "#CD7A26", "#F29C4E", "#111111", "#111111"),
        (.sol,    "#C47D0F", "#FFA51F", "#111111", "#111111"),
        (.hoot,   "#82542F", "#C4926C", "#FFFFFF", "#111111"),
        (.ember,  "#C45403", "#FF7A2E", "#FFFFFF", "#111111"),
        (.sprout, "#3F9C59", "#5AB571", "#111111", "#111111"),
        (.pixel,  "#14A360", "#55DB91", "#111111", "#111111"),
        (.kai,    "#B6825B", "#D29C74", "#111111", "#111111"),
        (.memo,   "#E4553A", "#FB6A4E", "#111111", "#111111"),
        (.bruk,   "#5E9E4A", "#71B25D", "#111111", "#111111"),
    ]

    /// Within one step per channel: the study rounds in JavaScript.
    private func near(_ a: String, _ b: String) -> Bool {
        let x = OKLCH.rgb(hex: a), y = OKLCH.rgb(hex: b)
        return zip([x.r, x.g, x.b], [y.r, y.g, y.b]).allSatisfy { abs($0 - $1) * 255 <= 1.01 }
    }

    @Test func theAccentsMatchTheStudy() {
        for (id, light, dark, onLight, onDark) in Self.study {
            let t = BuddyTheme.of(id, overrides: [:])
            #expect(near(t.light.accent, light), "\(id) light \(t.light.accent) ≠ \(light)")
            #expect(near(t.dark.accent, dark), "\(id) dark \(t.dark.accent) ≠ \(dark)")
            #expect(t.light.onAccent == onLight, "\(id)")
            #expect(t.dark.onAccent == onDark, "\(id)")
        }
    }

    @Test func lunasSurfacesMatchTheStudy() {
        let t = BuddyTheme.of(.luna, overrides: [:])
        let light: [String] = [t.light.page, t.light.sidebarTop, t.light.sidebarBottom, t.light.track] + t.light.ramp
        let dark: [String] = [t.dark.page, t.dark.sidebarTop, t.dark.sidebarBottom, t.dark.track] + t.dark.ramp
        let studyLight = ["#F4F5FA", "#EBEEFE", "#F5F7FF", "#D4DCFE", "#D4DCFE", "#ABB9FD", "#7D8DF9", "#5965CC", "#3A4197"]
        let studyDark = ["#19191C", "#272A3A", "#20222C", "#2E345C", "#2C3180", "#4851AF", "#6673E1", "#8FA0FC", "#BFCBFE"]
        #expect(zip(light, studyLight).allSatisfy(near), "\(light)")
        #expect(zip(dark, studyDark).allSatisfy(near), "\(dark)")
    }

    @Test(arguments: BuddyID.allCases)
    func everyThemeIsReadable(_ id: BuddyID) {
        let t = BuddyTheme.of(id, overrides: [:])
        #expect(OKLCH.contrast(t.light.accent, t.light.page) >= 3)
        #expect(OKLCH.contrast(t.dark.accent, t.dark.page) >= 4.5)
        #expect(OKLCH.contrast(t.island, BuddyTheme.islandSurface) >= 4.5)
        #expect(OKLCH.contrast(t.light.onAccent, t.light.accent) >= 4.5)
        #expect(OKLCH.contrast(t.dark.onAccent, t.dark.accent) >= 4.5)
    }

    @Test(arguments: BuddyID.allCases)
    func theSeedIsOneOfTheBuddysOwnColours(_ id: BuddyID) {
        let design = Buddies.design(id)
        #expect(design.palette.contains { $0.key == design.themeSeed.key })
    }

    @Test func recolouringTheSeedRecoloursTheTheme() {
        let seed = Buddies.design(.ember).themeSeed.key
        let plain = BuddyTheme.of(.ember, overrides: [:])
        let blue = BuddyTheme.of(.ember, overrides: [seed: "#2F6BFF"])
        #expect(blue != plain)
        #expect(OKLCH.oklch(hex: blue.light.accent).h > 240)
        #expect(OKLCH.oklch(hex: blue.light.accent).h < 290)
    }

    @Test func recolouringAnotherPartLeavesTheThemeAlone() {
        let plain = BuddyTheme.of(.ember, overrides: [:])
        #expect(BuddyTheme.of(.ember, overrides: ["ink": "#FF00FF"]) == plain)
    }

    @Test func embersSidebarAndTrackAreCalm() {
        let t = BuddyTheme.of(.ember, overrides: [:])
        let got = [t.light.sidebarTop, t.light.track, t.dark.sidebarTop, t.dark.track]
        #expect(zip(got, ["#FBEBE4", "#F0D8CE", "#322925", "#473229"]).allSatisfy(near), "\(got)")
    }

    /// Luna's theme has a colour of its own, until the user paints the maria.
    @Test func recolouringLunasMariaRecoloursTheTheme() {
        let red = BuddyTheme.of(.luna, overrides: ["mare": "#C0392B"])
        #expect(OKLCH.oklch(hex: red.dark.accent).h < 60)
    }

    @Test(arguments: [BuddyID.luna, .ember])
    func aRecolouredBuddyKeepsWhiteTextOnItsLightAccent(_ id: BuddyID) {
        let yellow = BuddyTheme.of(id, overrides: [Buddies.design(id).themeSeed.key: "#FFE14A"])
        #expect(yellow.light.onAccent == "#FFFFFF")
        #expect(OKLCH.contrast("#FFFFFF", yellow.light.accent) >= 4.5)
    }

    @Test func aGreyBodyStillGivesAColour() {
        let t = BuddyTheme.make(seed: "#808080", floor: 0.08)
        #expect(OKLCH.oklch(hex: t.light.accent).C > 0.05)
    }

    @Test func oklchRoundTrips() {
        for hex in ["#FF6B0F", "#2F6BFF", "#7CFFB2", "#241C16", "#FFFFFF"] {
            let c = OKLCH.oklch(hex: hex)
            #expect(near(OKLCH.hex(L: c.L, C: c.C, h: c.h), hex), "\(hex)")
        }
    }
}

/// Settings → Buddy says where the theme comes from.
@MainActor
struct BuddyThemeCaptionTests {
    @Test func theCaptionNamesTheSeedColour() {
        #expect(BuddyTheme.caption(for: .ember, overrides: [:]) == "Taken from Ember's flame. Settings, the Usage charts and Ember's messages wear it.")
        #expect(BuddyTheme.caption(for: .luna, overrides: ["mare": "#C0392B"]) == "Taken from Luna's maria. Settings, the Usage charts and Luna's messages wear it.")
    }

    @Test func lunasOwnColourIsSaidSo() {
        #expect(BuddyTheme.caption(for: .luna, overrides: [:]) == "Luna's own, until you recolour the maria. Settings, the Usage charts and Luna's messages wear it.")
    }
}
