import Testing
import LunaDesign
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// A footprint for every window a Luna Action will move, shown on the real
/// screen while the plan is previewed: grouped by screen, worn in the buddy's
/// island colour, and held only while previewing.
@MainActor
@Suite(.serialized, .tags(.ui))
struct PlanFootprintsTests {

    // Two screens side by side, the primary on the left; y-up frames as AppKit gives them.
    let desktop = DesktopSpace(screens: [
        .init(frame: CGRect(x: 0, y: 0, width: 1440, height: 900), visibleFrame: CGRect(x: 0, y: 0, width: 1440, height: 875)),
        .init(frame: CGRect(x: 1440, y: 0, width: 1920, height: 1080), visibleFrame: CGRect(x: 1440, y: 0, width: 1920, height: 1080)),
    ])

    /// The same two screens far from any real one, so the panels the tests make are never seen.
    let nowhere = DesktopSpace(screens: [
        .init(frame: CGRect(x: 40_000, y: 40_000, width: 1440, height: 900),
              visibleFrame: CGRect(x: 40_000, y: 40_000, width: 1440, height: 875)),
        .init(frame: CGRect(x: 41_440, y: 40_000, width: 1920, height: 1080),
              visibleFrame: CGRect(x: 41_440, y: 40_000, width: 1920, height: 1080)),
    ])
    /// The left half of each, y-down: the primary's top is at 40 900.
    let safari = PlanFootprints.Footprint(rect: CGRect(x: 40_000, y: 25, width: 720, height: 875), label: "Safari")
    let mail = PlanFootprints.Footprint(rect: CGRect(x: 41_440, y: -180, width: 960, height: 1080), label: "Mail")

    private let ember = BuddyTheme.of(.ember, overrides: [:])

    @Test func oneFootprintPerMovingWindowGroupedByScreen() {
        let left = PlanFootprints.Footprint(rect: CGRect(x: 0, y: 25, width: 720, height: 875), label: "Safari")
        let right = PlanFootprints.Footprint(rect: CGRect(x: 720, y: 25, width: 720, height: 875), label: "Xcode")
        let other = PlanFootprints.Footprint(rect: CGRect(x: 1440, y: 0, width: 960, height: 1080), label: "Mail")
        let gone = PlanFootprints.Footprint(rect: CGRect(x: -5000, y: 0, width: 100, height: 100), label: "Lost")
        let p = PlanFootprints.placements(of: [other, left, gone, right], in: desktop)
        #expect(p.count == 2)
        #expect(p.map(\.panel) == desktop.screens.map(\.frame), "in the desktop's screen order")
        #expect(p[0].boxes.map(\.label) == ["Safari", "Xcode"])
        #expect(p[1].boxes.map(\.label) == ["Mail"])
        #expect(p[0].boxes[0].rect == CGRect(x: 0, y: 0, width: 720, height: 875), "y-up inside the panel")
        #expect(p[0].boxes[1].rect == CGRect(x: 720, y: 0, width: 720, height: 875))
        #expect(PlanFootprints.placements(of: [], in: desktop).isEmpty)
    }

    @Test func panelsLiveOnlyWhilePreviewing() throws {
        let accent = SnapAccent(ember)
        let fp = PlanFootprints(reduceMotion: { true }, desktop: { [nowhere] in nowhere }, accent: { accent })
        #expect(fp.panels.isEmpty, "nothing is made before the first show")
        fp.show([safari, mail])
        #expect(fp.panels.count == 2)
        #expect(fp.panels.allSatisfy { $0.isVisible && $0.ignoresMouseEvents && $0.level == .floating })
        #expect(fp.lineColor(at: 0) == SnapAccent.cgColor(accent.hex, alpha: 0.95))
        #expect(fp.washColor(at: 1) == SnapAccent.cgColor(accent.hex, alpha: 0.16))
        #expect(fp.rimColor(at: 1) == SnapAccent.cgColor(accent.rimHex))
        #expect(fp.labels == ["Safari", "Mail"])
        fp.hide()
        #expect(fp.panels.isEmpty, "under Reduce Motion every panel goes at once")
    }

    @Test func aNewPlanKeepsTheTouchedScreensPanels() throws {
        let fp = PlanFootprints(reduceMotion: { true }, desktop: { [nowhere] in nowhere }, accent: { SnapAccent(ember) })
        defer { fp.hide() }
        fp.show([safari, mail])
        let first = try #require(fp.panels.first)
        let right = PlanFootprints.Footprint(rect: CGRect(x: 40_720, y: 25, width: 720, height: 875), label: "Xcode")
        fp.show([safari, right])
        #expect(fp.panels.count == 1, "the screen no longer touched lets its panel go")
        #expect(fp.panels.first === first)
        #expect(fp.boxFrames == [CGRect(x: 0, y: 0, width: 720, height: 875), CGRect(x: 720, y: 0, width: 720, height: 875)])
        fp.show([])
        #expect(fp.panels.isEmpty)
    }

    /// With motion, the footprints fade before the panels go.
    @Test func itFadesOutThenLetsGo() async {
        let sleeper = ManualSleeper()
        let fp = PlanFootprints(reduceMotion: { false }, desktop: { [nowhere] in nowhere }, accent: { SnapAccent(ember) },
                                sleep: { await sleeper.sleep($0) })
        fp.show([safari])
        fp.hide()
        #expect(!fp.panels.isEmpty, "still fading")
        await sleeper.untilWaiting(1)
        sleeper.fire()
        for _ in 0..<200 where !fp.panels.isEmpty { await Task.yield() }
        #expect(fp.panels.isEmpty)
    }
}
