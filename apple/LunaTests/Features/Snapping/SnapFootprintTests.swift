import Testing
import LunaDesign
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Where the window will land, shown on the real screen while the palette
/// is open: what the panel shows for a target, and that it exists only
/// while there is something to show.
@MainActor
@Suite(.serialized, .tags(.ui))
struct SnapFootprintTests {

    /// A 14-inch MacBook Pro, its menu bar 38 pt, and a 1920 × 1080 display
    /// above it, y-up as AppKit lists them.
    private let laptop = DesktopSpace.Screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                             visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 944))
    private let above = DesktopSpace.Screen(frame: CGRect(x: -204, y: 982, width: 1920, height: 1080),
                                            visibleFrame: CGRect(x: -204, y: 982, width: 1920, height: 1055))
    private var desktop: DesktopSpace { DesktopSpace(screens: [laptop, above]) }

    // MARK: - What it shows

    /// The laptop's left half, y-down as snapping has it: below the menu bar.
    @Test func aFootprintIsShownOnTheScreenItLandsOnFlippedIntoAppKit() {
        let placement = SnapFootprint.placement(of: CGRect(x: 0, y: 38, width: 756, height: 944), enabled: true, in: desktop)
        #expect(placement == .init(panel: laptop.frame, box: CGRect(x: 0, y: 0, width: 756, height: 944)))
    }

    /// The upper display's left half, y-down: above the primary screen's top.
    @Test func aFootprintOnTheDisplayAboveIsShownThere() {
        let placement = SnapFootprint.placement(of: CGRect(x: -204, y: -1055, width: 960, height: 1055), enabled: true, in: desktop)
        #expect(placement == .init(panel: above.frame, box: CGRect(x: 0, y: 0, width: 960, height: 1055)))
    }

    @Test func nothingIsShownWithoutAFootprintOrWithItOff() {
        #expect(SnapFootprint.placement(of: nil, enabled: true, in: desktop) == nil)
        #expect(SnapFootprint.placement(of: CGRect(x: 0, y: 38, width: 756, height: 944), enabled: false, in: desktop) == nil)
        #expect(SnapFootprint.placement(of: CGRect(x: 9000, y: 9000, width: 100, height: 100), enabled: true, in: desktop) == nil,
                "off every screen")
        #expect(SnapFootprint.placement(of: CGRect(x: 0, y: 38, width: 0, height: 944), enabled: true, in: desktop) == nil)
    }

    // MARK: - The panel

    /// A screen far from any real one, so the panel the tests make is never seen.
    private var nowhere: DesktopSpace {
        DesktopSpace(screens: [.init(frame: CGRect(x: 40_000, y: 40_000, width: 1512, height: 982),
                                     visibleFrame: CGRect(x: 40_000, y: 40_000, width: 1512, height: 944))])
    }
    /// Its left half, y-down: the primary's top is at 40 982.
    private let leftHalf = CGRect(x: 40_000, y: 38, width: 756, height: 944)

    @Test func thePanelIsMadeOnFirstShowAndLetGoOnHide() throws {
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true }, desktop: { [nowhere] in nowhere })
        #expect(footprint.panel == nil, "nothing is made until there is something to show")

        footprint.show(leftHalf)
        let panel = try #require(footprint.panel)
        #expect(panel.frame == CGRect(x: 40_000, y: 40_000, width: 1512, height: 982))
        #expect(footprint.boxFrame == CGRect(x: 0, y: 0, width: 756, height: 944))
        #expect(panel.isVisible)

        footprint.show(nil)
        #expect(footprint.panel == nil, "an idle footprint holds no panel")
    }

    @Test func thePanelLetsClicksThroughAndSitsBelowTheIsland() throws {
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true }, desktop: { [nowhere] in nowhere })
        defer { footprint.show(nil) }
        footprint.show(leftHalf)
        let panel = try #require(footprint.panel)
        #expect(panel.ignoresMouseEvents)
        #expect(panel.level == .floating)
        // The test host is Luna.app: its island is up.
        let island = try #require(NSApp.windows.compactMap { $0 as? IslandPanel }.first)
        #expect(panel.level < island.level, "the island stays above where the window lands")
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.collectionBehavior.contains(.canJoinAllSpaces))
        #expect(panel.collectionBehavior.contains(.fullScreenAuxiliary))
        #expect(!panel.canBecomeKey)
    }

    @Test func aNewTargetMovesTheBoxInTheSamePanel() throws {
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true }, desktop: { [nowhere] in nowhere })
        defer { footprint.show(nil) }
        footprint.show(leftHalf)
        let panel = try #require(footprint.panel)
        footprint.show(CGRect(x: 40_756, y: 38, width: 756, height: 944))
        #expect(footprint.panel === panel)
        #expect(footprint.boxFrame == CGRect(x: 756, y: 0, width: 756, height: 944))
    }

    @Test func turnedOffItShowsNothing() {
        let footprint = SnapFootprint(enabled: { false }, reduceMotion: { true }, desktop: { [nowhere] in nowhere })
        footprint.show(leftHalf)
        #expect(footprint.panel == nil)
    }

    /// With motion, it fades out before the panel goes.
    @Test func itFadesOutThenLetsGo() async {
        let sleeper = ManualSleeper()
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { false }, desktop: { [nowhere] in nowhere },
                                      sleep: { await sleeper.sleep($0) })
        footprint.show(leftHalf)
        #expect(footprint.panel != nil)
        footprint.show(nil)
        #expect(footprint.panel != nil, "still fading")
        await sleeper.untilWaiting(1)
        sleeper.fire()
        for _ in 0..<200 where footprint.panel != nil { await Task.yield() }
        #expect(footprint.panel == nil)
    }

    // MARK: - Its colour

    /// What the footprint is asked to wear, changed between shows.
    @MainActor private final class Pick {
        var theme: BuddyTheme
        var accent: SnapAccent { SnapAccent(theme) }
        init(_ id: BuddyID) { theme = BuddyTheme.of(id, overrides: [:]) }
    }

    /// `color` as `#RRGGBB` and its alpha.
    private func read(_ color: CGColor?) -> (hex: String, alpha: CGFloat)? {
        color.map { (RGB($0).hex, $0.alpha) }
    }

    /// The line and its wash in the buddy's island colour, at the opacities
    /// the footprint always had; the rim, the same hue darkened for a light window.
    @Test func itIsDrawnInTheBuddysColour() throws {
        let id = BuddyID.ember
        let pick = Pick(id)
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true }, desktop: { [nowhere] in nowhere },
                                      accent: { pick.accent })
        defer { footprint.show(nil) }
        footprint.show(leftHalf)
        let line = try #require(read(footprint.lineColor)), wash = try #require(read(footprint.washColor))
        let rim = try #require(read(footprint.rimColor))
        #expect(line.hex == pick.theme.island && abs(line.alpha - 0.95) < 0.001, "\(id) line \(line)")
        #expect(wash.hex == pick.theme.island && abs(wash.alpha - 0.16) < 0.001, "\(id) wash \(wash)")
        #expect(rim.hex == pick.accent.rimHex && rim.alpha == 1, "\(id) rim \(rim)")
        #expect(rim.hex != line.hex, "\(id): the rim is the darker tone, not the line again")
    }

    /// The panel lives outside SwiftUI: it reads the buddy when it is shown,
    /// so a buddy chosen since is worn the next time.
    @Test func aNewBuddyIsWornOnTheNextShow() throws {
        let pick = Pick(.ember)
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true }, desktop: { [nowhere] in nowhere },
                                      accent: { pick.accent })
        defer { footprint.show(nil) }
        footprint.show(leftHalf)
        #expect(read(footprint.lineColor)?.hex == BuddyTheme.of(.ember, overrides: [:]).island)
        footprint.show(nil)
        pick.theme = BuddyTheme.of(.sprout, overrides: [:])
        footprint.show(leftHalf)
        #expect(read(footprint.lineColor)?.hex == pick.theme.island)
        #expect(read(footprint.rimColor)?.hex == pick.accent.rimHex)
    }

    /// The rim lies just outside the line, all the way round, and moves with the box.
    @Test func theRimHugsTheLineFromOutside() throws {
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { true }, desktop: { [nowhere] in nowhere },
                                      accent: { SnapAccent(BuddyTheme.of(.luna, overrides: [:])) })
        defer { footprint.show(nil) }
        footprint.show(leftHalf)
        let box = try #require(footprint.boxFrame)
        #expect(footprint.rimFrame == box.insetBy(dx: -1, dy: -1).offsetBy(dx: -box.minX, dy: -box.minY))
        footprint.show(CGRect(x: 40_756, y: 38, width: 500, height: 944))
        #expect(footprint.rimFrame == CGRect(x: -1, y: -1, width: 502, height: 946))
    }

    @Test func showingAgainWhileItFadesKeepsIt() async {
        let sleeper = ManualSleeper()
        let footprint = SnapFootprint(enabled: { true }, reduceMotion: { false }, desktop: { [nowhere] in nowhere },
                                      sleep: { await sleeper.sleep($0) })
        defer { footprint.show(nil) }
        footprint.show(leftHalf)
        footprint.show(nil)
        footprint.show(leftHalf)
        await sleeper.untilWaiting(1)
        sleeper.fire()
        // The overtaken fade has run to its end by now.
        for _ in 0..<50 { await Task.yield() }
        #expect(footprint.panel != nil, "a fade that was overtaken does not take the panel with it")
        #expect(footprint.boxFrame == CGRect(x: 0, y: 0, width: 756, height: 944))
    }
}
