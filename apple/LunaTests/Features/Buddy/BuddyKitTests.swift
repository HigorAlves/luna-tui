import Testing
import LunaDesign
import SwiftUI
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The pieces every buddy painter shares, ported from
/// docs/design/animations/buddies.js.
struct BuddyKitTests {

    @Test func hexColoursParseWithOrWithoutTheHash() {
        #expect(RGB(hex: "#FF8000") == RGB(1, 128.0 / 255, 0))
        #expect(RGB(hex: "FF8000") == RGB(hex: "#FF8000"))
        #expect(RGB(hex: "nonsense") == RGB(0.5, 0.5, 0.5))
        #expect(RGB.black.mix(.white, 0.5) == RGB(0.5, 0.5, 0.5))
        #expect(RGB(hex: "#FFFFFF").luminance > 0.99 && RGB.black.luminance < 0.01)
    }

    @Test func theMailboxMorphLeavesAShapeAloneAtZeroAndLandsOnTheMailboxAtOne() {
        let R: CGFloat = 40
        let blob = BuddyShape.superellipse(halfWidth: R, halfHeight: R * 0.9, degree: 2.4, segments: 64)
        #expect(BuddyShape.morph(blob, morph: 0, R: R) == blob)
        for p in BuddyShape.morph(blob, morph: 1, R: R) {
            #expect(abs(p.x) <= R * 1.0 + 0.01 && abs(p.y) <= R * 0.94 + 0.01)
            let onEdge = abs(abs(p.x) - R) < 0.05 || abs(abs(p.y) - R * 0.94) < 0.05
            let onCorner = hypot(abs(p.x) - (R - R * 0.42), abs(p.y) - (R * 0.94 - R * 0.42)) > R * 0.42 - 0.05
            #expect(onEdge || onCorner)
        }
    }

    @Test func easedValuesStartAtTheTargetThenFollowIt() {
        let mem = BuddyMemory()
        #expect(mem.eased("ear", 1) == 1)
        let next = mem.eased("ear", 0, rate: 0.25)
        #expect(abs(next - 0.75) < 1e-9)
    }

    @Test func attachmentsFadeAtTinySizesAndInTheMailbox() {
        #expect(BuddyKit.hardware(R: 4, morph: 0) == 0)
        #expect(BuddyKit.hardware(R: 40, morph: 0) == 1)
        #expect(BuddyKit.hardware(R: 40, morph: 1) == 0)
    }

    @Test func aWaveOnlyWagsWhileItRuns() {
        #expect(BuddyKit.wag(nil, 0.5) == 0)
        #expect(BuddyKit.lift(nil) == 0)
        let w = Wave(w: 0.1, k: 1)
        #expect(abs(BuddyKit.wag(w, 0.5) - sin(13 * 0.1) * 0.5) < 1e-9)
        #expect(BuddyKit.lift(w) == 1)
    }

    @Test func anEnvelopeRisesHoldsAndFalls() {
        #expect(BuddyKit.env(0) == 0)
        #expect(BuddyKit.env(0.5) == 1)
        #expect(BuddyKit.env(1) == 0)
    }
}

/// Buddies drawn through the real engine.
@MainActor
struct BuddyEngineTests {

    @Test func lunaDrawsAMoonSizedBody() throws {
        let img = try #require(BuddyRendering.image(.luna))
        let c = BuddyRendering.coverage(img)
        #expect(c > 0.18 && c < 0.45, "a disc about 0.6 of the canvas wide, got \(c)")
    }

    @Test func aColourOverrideRepaintsTheBuddy() throws {
        let plain = try #require(BuddyRendering.image(.luna))
        let red = try #require(BuddyRendering.image(.luna) { $0.paletteOverrides = ["top": "#FF0000", "bottom": "#FF0000"] })
        let p = BuddyRendering.centre(plain), r = BuddyRendering.centre(red)
        #expect(r.r - r.g > 0.3, "the overridden body is red, got \(r)")
        #expect(p.r - p.g < 0.15, "the default moon is not, got \(p)")
    }

    @Test func theGlowCueDrawsTheCoronaAndTheOthersDoNot() throws {
        let glow = try #require(BuddyRendering.image(.luna, state: .working, cue: .glow))
        let none = try #require(BuddyRendering.image(.luna, state: .working, cue: .none))
        #expect(BuddyRendering.coverage(glow, alpha: 12) > BuddyRendering.coverage(none, alpha: 12) + 0.05)
    }

    @Test func theMainBotDrawsNothingMissingMidMorph() throws {
        let img = try #require(BuddyRendering.image(.luna) { $0.morph = 0.6 })
        #expect(BuddyRendering.coverage(img) > 0.15)
    }
}
