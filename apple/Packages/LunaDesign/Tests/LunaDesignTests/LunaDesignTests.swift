import SwiftUI
import Testing
@testable import LunaDesign

@Suite struct RGBTests {
    @Test func hexRoundTripsWithAndWithoutTheHash() {
        #expect(RGB(hex: "#FF8000").hex == "#FF8000")
        #expect(RGB(hex: "336699").hex == "#336699")
    }

    @Test func anythingElseIsMidGrey() {
        #expect(RGB(hex: "nope") == RGB(0.5, 0.5, 0.5))
        #expect(RGB(hex: "#FFF") == RGB(0.5, 0.5, 0.5))
    }

    @Test func mixingGoesFromOneEndToTheOther() {
        #expect(RGB.black.mix(.white, 0) == .black)
        #expect(RGB.black.mix(.white, 1) == .white)
        #expect(RGB.black.mix(.white, 0.5) == RGB(0.5, 0.5, 0.5))
    }
}

@Suite struct OKLCHTests {
    @Test func whiteAndBlackSitAtTheEndsOfLightness() {
        #expect(abs(OKLCH.oklch(hex: "#FFFFFF").L - 1) < 0.01)
        #expect(OKLCH.oklch(hex: "#000000").L < 0.01)
        #expect(OKLCH.oklch(hex: "#808080").C < 0.01)
    }

    @Test func aHexSurvivesTheRoundTripThroughOKLCH() {
        for hex in ["#3366CC", "#CC3344", "#22AA66", "#F0C020"] {
            let lch = OKLCH.oklch(hex: hex)
            let back = RGB(hex: OKLCH.hex(L: lch.L, C: lch.C, h: lch.h))
            let was = RGB(hex: hex)
            #expect(abs(back.r - was.r) < 0.01 && abs(back.g - was.g) < 0.01 && abs(back.b - was.b) < 0.01)
        }
    }

    @Test func anOutOfGamutChromaIsGivenUpNotTheHueOrLightness() {
        let hex = OKLCH.hex(L: 0.6, C: 0.5, h: 150)
        let lch = OKLCH.oklch(hex: hex)
        #expect(abs(lch.L - 0.6) < 0.02)
        #expect(lch.C < 0.5)
    }

    @Test func contrastIsTheWCAGRatio() {
        #expect(abs(OKLCH.contrast("#000000", "#FFFFFF") - 21) < 0.001)
        #expect(abs(OKLCH.contrast("#FFFFFF", "#FFFFFF") - 1) < 0.001)
        #expect(OKLCH.contrast("#123456", "#ABCDEF") == OKLCH.contrast("#ABCDEF", "#123456"))
    }
}

@Suite struct BuddyThemeMakeTests {
    private let seeds = ["#7C5CFF", "#FF6B35", "#2EC4B6", "#F7C948", "#9AA0A6", "#E63946"]

    @Test func theLightAccentHoldsThreeToOneOnItsPage() {
        for seed in seeds {
            let theme = BuddyTheme.make(seed: seed, floor: 0.08)
            #expect(OKLCH.contrast(theme.light.accent, theme.light.page) >= 2.95, "\(seed)")
        }
    }

    @Test func theDarkAccentReadsAsTextOnItsPageAndTheIsland() {
        for seed in seeds {
            let theme = BuddyTheme.make(seed: seed, floor: 0.08)
            #expect(OKLCH.contrast(theme.dark.accent, theme.dark.page) >= 4.4, "\(seed)")
            #expect(OKLCH.contrast(theme.island, BuddyTheme.islandSurface) >= 4.4, "\(seed)")
        }
    }

    @Test func textOnTheAccentIsWhicheverReadsBetter() {
        for seed in seeds {
            let theme = BuddyTheme.make(seed: seed, floor: 0.08)
            for tokens in [theme.light, theme.dark] {
                let other = tokens.onAccent == "#FFFFFF" ? "#111111" : "#FFFFFF"
                #expect(OKLCH.contrast(tokens.onAccent, tokens.accent) >= OKLCH.contrast(other, tokens.accent))
            }
        }
    }

    @Test func theRampHasFiveSteps() {
        let theme = BuddyTheme.make(seed: "#7C5CFF", floor: 0.08)
        #expect(theme.light.ramp.count == 5)
        #expect(theme.dark.ramp.count == 5)
    }

    @Test func aGreySeedIsLiftedToAHue() {
        let theme = BuddyTheme.make(seed: "#808080", floor: 0.08)
        #expect(OKLCH.oklch(hex: theme.light.accent).C > 0.02)
    }

    @Test func theSameSeedMakesTheSameTheme() {
        #expect(BuddyTheme.make(seed: "#7C5CFF", floor: 0.08) == BuddyTheme.make(seed: "#7C5CFF", floor: 0.08))
    }
}

@Suite struct MotionTests {
    private let small = CGSize(width: 100, height: 50), large = CGSize(width: 200, height: 100)

    @Test func reduceMotionIsTheSameShortEaseEverywhere() {
        let reduced = Motion.reduced
        #expect(Motion.open(true) == reduced)
        #expect(Motion.close(true) == reduced)
        #expect(Motion.contentOut(true) == reduced)
        #expect(Motion.contentIn(true) == reduced)
        #expect(Motion.contentIn(true, waits: false) == reduced)
        #expect(Motion.select(true) == reduced)
        #expect(Motion.pop(true) == reduced)
        #expect(Motion.fade(true) == reduced)
        #expect(Motion.press(true) == reduced)
        #expect(Motion.tick(true) == reduced)
        #expect(Motion.follow(true) == reduced)
    }

    @Test func withMotionOnTheTokensAreNotTheReducedEase() {
        #expect(Motion.open(false) != Motion.reduced)
        #expect(Motion.close(false) != Motion.reduced)
        #expect(Motion.open(false) != Motion.close(false))
    }

    @Test func aShrinkIsWhenNothingGrowsAndSomethingChanges() {
        #expect(Motion.shrinks(from: large, to: small))
        #expect(!Motion.shrinks(from: small, to: large))
        #expect(!Motion.shrinks(from: small, to: small))
        #expect(!Motion.shrinks(from: CGSize(width: 100, height: 100), to: CGSize(width: 50, height: 200)))
    }

    @Test func theMorphPicksCloseForAShrinkAndOpenOtherwise() {
        #expect(Motion.morph(from: large, to: small, false) == Motion.close(false))
        #expect(Motion.morph(from: small, to: large, false) == Motion.open(false))
        #expect(Motion.morph(from: large, to: small, true) == Motion.reduced)
    }

    @Test func reduceMotionTakesTheScaleAndTheFootprintGlideOut() {
        #expect(Motion.scale(0.9, true) == 1)
        #expect(Motion.scale(0.9, false) == 0.9)
        #expect(Motion.footprint(true) == 0)
        #expect(Motion.footprint(false) > 0)
    }

    @Test func aViewWaitsOutALeaveOnlyWithMotionOn() {
        #expect(Motion.contentLeave(false) > 0)
        #expect(Motion.contentIn(false) != Motion.contentIn(false, waits: false))
        #expect(Motion.contentIn(true) == Motion.contentIn(true, waits: false), "with Reduce Motion nothing waits")
    }
}
