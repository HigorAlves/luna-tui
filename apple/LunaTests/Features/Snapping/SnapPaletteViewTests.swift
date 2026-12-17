import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// The snapping palette as the island draws it: what its header says, the
/// key hints and the desks it lists.
@MainActor
@Suite
struct SnapPaletteViewTests {

    private let cards = PaletteSlots.default.resolved(layouts: [])
    private let leftTwoThirds = SnapTarget.zone(card: 4, id: .leftTwoThirds, frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12))
    private let builtIn = ["Built-in Display"]

    private func header(_ hovered: SnapTarget?, grid: Bool = false, selection: GridFrame? = nil,
                        size: CGSize? = nil, displays: [String] = ["Built-in Display"], landing: Int? = 0,
                        keyboard: Bool = false, failure: String? = nil) -> SnapIslandView.Header {
        SnapIslandView.header(hovered: hovered, grid: grid, gridSelection: selection, cards: cards, size: size,
                              displayNames: displays, landingDisplay: landing, keyboard: keyboard, failure: failure)
    }

    // MARK: - The header

    /// A 14-inch MacBook Pro below its menu bar is 1512 × 944: two thirds of
    /// it are 1008 wide.
    @Test func theHeaderNamesTheHoveredZoneAndItsSize() {
        let h = header(leftTwoThirds, size: CGSize(width: 1008, height: 944))
        #expect(h.title == "Left Two Thirds")
        #expect(h.detail == "1008 × 944 · Built-in Display")
        #expect(h.failed == false)
    }

    @Test func aSizeIsReadOutInWholePoints() {
        let h = header(.zone(card: 6, id: .leftSidebar, frame: GridFrame(col: 0, row: 0, cols: 5, rows: 12)),
                       size: CGSize(width: 314.6, height: 944.2))
        #expect(h.detail == "315 × 944 · Built-in Display")
    }

    @Test func withNoWindowToSizeTheHeaderNamesOnlyTheDisplay() {
        #expect(header(leftTwoThirds, size: nil).detail == "Built-in Display")
        #expect(header(leftTwoThirds, size: nil, displays: [], landing: nil).detail == "")
    }

    @Test func aZoneOfTheUsersOwnLayoutIsCalledByTheLayout() {
        var custom = cards
        custom[2] = PaletteCard(ref: .custom(UUID()), name: "Writing", zones: [PaletteZone(id: nil, frame: GridFrame(col: 0, row: 0, cols: 24, rows: 4))])
        let h = SnapIslandView.header(hovered: .zone(card: 2, id: nil, frame: GridFrame(col: 0, row: 0, cols: 24, rows: 4)),
                                      grid: false, gridSelection: nil, cards: custom, size: CGSize(width: 1512, height: 315),
                                      displayNames: builtIn, landingDisplay: 0, keyboard: false, failure: nil)
        #expect(h.title == "Writing")
        #expect(h.detail == "1512 × 315 · Built-in Display")
    }

    @Test func withNothingHoveredTheHeaderSaysWhatToDo() {
        #expect(header(nil) == .init(title: "Drop to tile", detail: "Point at a zone · Built-in Display"))
        #expect(header(nil, keyboard: true) == .init(title: "Choose a size", detail: "For the window in front · Built-in Display"))
    }

    @Test func theGridReadsOutTheSelectionOnTheTwentyFourColumnGrid() {
        let h = header(.grid(col: 7, row: 5), grid: true, selection: GridFrame(col: 0, row: 0, cols: 16, rows: 12),
                       size: CGSize(width: 1008, height: 944))
        #expect(h.title == "Your size")
        #expect(h.detail == "16 of 24 columns · 12 of 12 rows · 1008 × 944")
    }

    @Test func theGridBeforeASweepSaysHowToMakeOne() {
        #expect(header(nil, grid: true) == .init(title: "Your size", detail: "Sweep across the cells"))
    }

    @Test func aDisplayChipIsNamedAndSaysWhatRestingDoes() {
        let h = header(.display(1), displays: ["Built-in Display", "Studio Display"])
        #expect(h == .init(title: "Studio Display", detail: "Rest here to snap on this display"))
    }

    @Test func theRailParksTheWindow() {
        #expect(header(.park) == .init(title: "Park in the notch", detail: "Minimized until you put it back"))
    }

    @Test func aFailureShowsUntilSomethingIsHovered() {
        let h = header(nil, failure: "No window to snap")
        #expect(h == .init(title: "Drop to tile", detail: "No window to snap", failed: true))
        #expect(header(leftTwoThirds, size: CGSize(width: 1008, height: 944), failure: "No window to snap").failed == false)
    }

    // MARK: - The keyboard palette

    @Test func theDesksSideNamesTheDisplays() {
        #expect(SnapIslandView.desksHeader(displayNames: ["Built-in Display", "Studio Display"])
                == .init(title: "Desks", detail: "2 displays · Built-in Display and Studio Display"))
        #expect(SnapIslandView.desksHeader(displayNames: ["A", "B", "C"]).detail == "3 displays · A, B and C")
        #expect(SnapIslandView.desksHeader(displayNames: ["Built-in Display"]).detail == "Built-in Display")
    }

    @Test func eachSideHintsAtItsOwnKeys() {
        let hints: [(String, [String])] = [
            ("desks", SnapIslandView.keyHints(side: .desks, grid: false).map(\.keys)),
            ("cards", SnapIslandView.keyHints(side: .sizes, grid: false).map(\.keys)),
            ("grid", SnapIslandView.keyHints(side: .sizes, grid: true).map(\.keys)),
        ]
        let keys = Dictionary(uniqueKeysWithValues: hints)
        #expect(keys["desks"]!.contains("⌘S"), "saving is on the Desks side")
        #expect(!keys["cards"]!.contains("⌘S") && !keys["grid"]!.contains("⌘S"), "and only there")
        #expect(keys["grid"]!.contains("⇧ arrows"), "a sweep is the grid's")
        #expect(!keys["cards"]!.contains("⇧ arrows") && !keys["desks"]!.contains("⇧ arrows"))
        for (side, list) in hints { #expect(list.last == "esc", "\(side) ends with esc") }
    }

    @Test func theDesksListKeepsTheFocusedDeskInView() {
        #expect(SnapIslandView.visibleDesks(count: 2, focus: 0) == 0..<2)
        #expect(SnapIslandView.visibleDesks(count: 5, focus: 0) == 0..<3)
        #expect(SnapIslandView.visibleDesks(count: 5, focus: 3) == 2..<5)
        #expect(SnapIslandView.visibleDesks(count: 5, focus: 4) == 2..<5)
        #expect(SnapIslandView.visibleDesks(count: 0, focus: 0) == 0..<0)
    }

    /// A desk's row: its apps under its name, and its key — the digit that
    /// puts it back — or none.
    @Test func aDeskRowNamesItsAppsAndItsKey() {
        #expect(SnapIslandView.deskApps(["Xcode", "Terminal", "Safari"]) == "Xcode, Terminal, Safari")
        #expect(SnapIslandView.deskApps(["Xcode", "Terminal", "Safari", "Slack", "Notes"])
                == "Xcode, Terminal, Safari and 2 more")
        #expect(SnapIslandView.deskApps([]) == "No windows")
        #expect(SnapIslandView.deskKey(slot: 3) == "3")
        #expect(SnapIslandView.deskKey(slot: 0) == nil)
    }

    /// The thumbnail is the display in small: each window its share of it,
    /// 2 pt in from the edge, half a point off each side so two windows
    /// side by side show a seam.
    @Test func aThumbnailDrawsEachWindowsShareOfItsDisplay() {
        let size = CGSize(width: 52, height: 32)
        #expect(SnapIslandView.thumbnail([CGRect(x: 0, y: 0, width: 0.5, height: 1)], size: size)
                == [CGRect(x: 2.5, y: 2.5, width: 23, height: 27)])
        #expect(SnapIslandView.thumbnail([CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)], size: size)
                == [CGRect(x: 26.5, y: 16.5, width: 23, height: 13)])
    }

    /// Center sits on top of maximize on the screen card, a shade lighter so
    /// it reads as a zone of its own.
    @Test func aZoneInsideAnotherIsDrawnAsTheInnerOne() {
        let screen = cards[7]
        #expect(SnapIslandView.isInner(1, of: screen))
        #expect(!SnapIslandView.isInner(0, of: screen))
        #expect(!cards[0].zones.indices.contains { SnapIslandView.isInner($0, of: cards[0]) })
    }

    @Test func keysWithASymbolAreDrawnAsOne() {
        #expect(KeycapLabel.parts("⌘S") == [.symbol("command"), .text("S")])
        #expect(KeycapLabel.parts("← →") == [.symbol("arrow.left"), .symbol("arrow.right")])
        #expect(KeycapLabel.parts("⇧ arrows") == [.symbol("shift"), .text("arrows")])
        #expect(KeycapLabel.parts("⏎") == [.symbol("return")])
        #expect(KeycapLabel.parts("⇥") == [.symbol("arrow.right.to.line")])
        #expect(KeycapLabel.parts("1–8") == [.text("1–8")])
        #expect(KeycapLabel.parts("esc") == [.text("esc")])
    }

    @Test func theBuiltInScreensChipSaysBuiltIn() {
        #expect(SnapIslandView.chipName("Built-in Retina Display") == "Built-in")
        #expect(SnapIslandView.chipName("Studio Display") == "Studio Display")
    }

    /// A cell of the 12 × 6 grid is two columns and two rows of the 24 × 12 one.
    @Test func aCellIsLitWhenTheSelectionCoversIt() {
        let selection = GridFrame(col: 4, row: 2, cols: 6, rows: 4)
        #expect(SnapIslandView.isSelected(GridCell(col: 2, row: 1), in: selection))
        #expect(SnapIslandView.isSelected(GridCell(col: 4, row: 2), in: selection))
        #expect(!SnapIslandView.isSelected(GridCell(col: 5, row: 2), in: selection))
        #expect(!SnapIslandView.isSelected(GridCell(col: 1, row: 1), in: selection))
        #expect(!SnapIslandView.isSelected(GridCell(col: 2, row: 1), in: nil))
    }

    // MARK: - Drawn where it is hit-tested

    /// The palette's view fills the island under its header, like the
    /// session or the chat, and draws its own header in the tabs' place.
    @Test func thePaletteStartsWhereTheIslandPutsAViewThatFillsIt() {
        #expect(IslandViewStack.fills.contains(.snapping))
        #expect(SnapIslandView.origin == CGPoint(x: IslandContentView.sideInset,
                                                 y: IslandContentView.topInset + IslandContentView.headerHeight))
        #expect(!IslandContentView.showsHeader(.snapping), "the palette's own header takes the tabs' place")
        #expect(IslandContentView.showsHeader(.overview))
        #expect(!IslandContentView.showsHeader(.confused))
    }
}

/// The palette drawn on the island's black and read back pixel by pixel: that
/// what is drawn sits on the constants the hit-test reads (`SnapPaletteGeometry`),
/// and that everything that lights wears the buddy's colour.
@MainActor
@Suite(.tags(.heavy))
struct SnapPaletteColourTests {

    private let cards = PaletteSlots.default.resolved(layouts: [])
    private let leftTwoThirds = SnapTarget.zone(card: 4, id: .leftTwoThirds, frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12))
    private let builtIn = ["Built-in Display"]

    /// The open island drawn as the panel draws it, through the island's own
    /// content view: every zone of every card is where the hit-test looks for
    /// it, and the gaps between the cards are the island's black.
    @Test func theCardsAreDrawnOnTheirHitTestRects() throws {
        // The island draws the saved slots of the running app: a user's own layout in one of them
        // moves its zones. This test is about the default eight, and the test host persists nothing.
        let service = SnapService.shared, saved = service.slots
        service.slots = .default
        defer { service.slots = saved }
        let picture = try pixels(IslandContentView(state: .shared, view: .snapping))
        for (ci, card) in cards.enumerated() {
            for (zi, zone) in card.zones.enumerated() where !SnapIslandView.isInner(zi, of: card) {
                let r = SnapPaletteGeometry.zoneRect(card: ci, frame: zone.frame)
                // Away from the inner zone, which is drawn a shade lighter on top.
                let at = card.zones.count > 1 && zone.id == .maximize ? CGPoint(x: r.minX + 4, y: r.minY + 4)
                                                                        : CGPoint(x: r.midX, y: r.midY)
                #expect(picture.white(at) > 20, "card \(ci) zone \(zi) is drawn at \(at)")
            }
            let card = SnapPaletteGeometry.cardRect(ci)
            if ci % SnapPaletteGeometry.cardsPerRow < SnapPaletteGeometry.cardsPerRow - 1 {
                #expect(picture.white(CGPoint(x: card.maxX + 4, y: card.midY)) < 4, "the gap right of card \(ci)")
            }
        }
    }

    /// A hovered zone lights up in the buddy's island colour, exactly over its rect.
    @Test func theHoveredZoneLightsOverItsRectInTheBuddysColour() throws {
        let id = BuddyID.ember
        let theme = BuddyTheme.of(id, overrides: [:])
        let picture = try pixels(palette(SnapPaletteModel(hovered: leftTwoThirds), SnapAccent(theme)))
        let r = SnapPaletteGeometry.zoneRect(card: 4, frame: GridFrame(col: 0, row: 0, cols: 16, rows: 12))
        let lit = picture.rgb(CGPoint(x: r.midX, y: r.midY))
        // Filled at 0.9 over its own glow at 0.6, on the island's black: 0.9 + 0.1 × 0.6.
        #expect(Self.near(lit, theme.island, alpha: 0.96), "\(id): \(theme.island) at 0.96 at the zone's centre, got \(lit)")
        let other = SnapPaletteGeometry.zoneRect(card: 4, frame: GridFrame(col: 16, row: 0, cols: 8, rows: 12))
        let grey = picture.rgb(CGPoint(x: other.midX, y: other.midY))
        #expect(abs(grey.r - grey.g) < 4 && abs(grey.g - grey.b) < 4, "its neighbour stays grey, got \(grey)")
    }

    /// The grid's sweep and the lit ⇧ Grid pill are the buddy's colour; the
    /// pill's text takes the theme's on-accent.
    @Test func theGridsSweepAndItsPillAreTheBuddysColour() throws {
        let id = BuddyID.ember
        let theme = BuddyTheme.of(id, overrides: [:])
        let sweep = GridFrame(col: 4, row: 2, cols: 10, rows: 6)
        let picture = try pixels(palette(SnapPaletteModel(hovered: .grid(col: 6, row: 3), grid: true, gridSelection: sweep,
                                                          displayNames: builtIn, windowDisplay: 0), SnapAccent(theme)))
        let cell = SnapPaletteGeometry.cellRect(GridCell(col: 4, row: 2))
        #expect(Self.near(picture.rgb(CGPoint(x: cell.midX, y: cell.midY)), theme.island, alpha: 0.85), "\(id) a swept cell")
        let pill = SnapPaletteGeometry.gridPill
        #expect(Self.near(picture.rgb(CGPoint(x: pill.minX + 4, y: pill.midY)), theme.island, alpha: 1), "\(id) the lit pill")
        // Its "Grid" in the theme's on-accent: the darkest pixels inside the pill are it.
        let ink = RGB(hex: theme.dark.onAccent)
        let dark = picture.count(in: pill.insetBy(dx: 8, dy: 4)) { c in
            abs(c.r - Int(ink.r * 255)) <= 24 && abs(c.g - Int(ink.g * 255)) <= 24 && abs(c.b - Int(ink.b * 255)) <= 24
        }
        #expect(dark > 10, "\(id) the pill's text in \(theme.dark.onAccent)")
    }

    /// Everything that lights, for a buddy that is not blue: no pixel of the
    /// old sky blue anywhere, and something in the buddy's own colour.
    @Test func nothingLightsInTheOldBlue() throws {
        let theme = BuddyTheme.of(.ember, overrides: [:])
        var keys = SnapKeys.State()
        keys.focus = SnapKeys.Focus(card: 2, zone: 1)
        let states: [(String, SnapPaletteModel)] = [
            ("a hovered zone", SnapPaletteModel(hovered: leftTwoThirds, displayNames: builtIn, windowDisplay: 0)),
            ("the grid", SnapPaletteModel(hovered: .grid(col: 6, row: 3), grid: true,
                                          gridSelection: GridFrame(col: 4, row: 2, cols: 10, rows: 6),
                                          displayNames: builtIn, windowDisplay: 0)),
            ("a display rested on", SnapPaletteModel(hovered: .display(1), displayNames: ["Built-in Display", "Studio Display"],
                                                     windowDisplay: 0)),
            ("the focused card", SnapPaletteModel(mode: .keyboard, hovered: .zone(card: 2, id: .topRight,
                                                                                  frame: GridFrame(col: 12, row: 0, cols: 12, rows: 6)),
                                                  displayNames: builtIn, keys: keys, windowDisplay: 0)),
            ("the park ring", SnapPaletteModel(hovered: .park, displayNames: builtIn, windowDisplay: 0)),
            ("the permission notice", SnapPaletteModel(mode: .permission)),
        ]
        for (name, model) in states {
            let picture = try pixels(palette(model, SnapAccent(theme)))
            #expect(picture.count { Self.isOldBlue($0) } == 0, "\(name) shows the old blue")
            #expect(picture.count { Self.hasHue($0, of: theme.island) } > 20, "\(name) shows nothing in the buddy's colour")
        }
    }

    // MARK: - Colours

    /// The palette as the island places it, in `accent`.
    private func palette(_ model: SnapPaletteModel, _ accent: SnapAccent) -> some View {
        SnapIslandView(palette: model, accent: accent, failure: nil)
            .frame(width: IslandConst.expandedWidth - 2 * SnapIslandView.origin.x,
                   height: IslandConst.read - IslandContentView.chrome)
            .offset(x: SnapIslandView.origin.x, y: SnapIslandView.origin.y)
    }

    /// Within a few steps of `hex` at `alpha` over black.
    nonisolated static func near(_ c: (r: Int, g: Int, b: Int), _ hex: String, alpha: Double) -> Bool {
        let want = RGB(hex: hex)
        let w = [want.r, want.g, want.b].map { Int((Double($0) * 255 * alpha).rounded()) }
        return abs(c.r - w[0]) <= 8 && abs(c.g - w[1]) <= 8 && abs(c.b - w[2]) <= 8
    }

    /// #38BDF8, lit or washed: blue well above red.
    nonisolated static func isOldBlue(_ c: (r: Int, g: Int, b: Int)) -> Bool {
        c.b > 60 && c.b > c.r * 2 && c.b > c.g + 10
    }

    /// A pixel of `hex`'s hue, at any strength: its channels in the same
    /// order, the strongest well above the weakest.
    nonisolated static func hasHue(_ c: (r: Int, g: Int, b: Int), of hex: String) -> Bool {
        let want = RGB(hex: hex)
        let order = { (x: [Double]) in x.indices.sorted { x[$0] > x[$1] } }
        let got = [Double(c.r), Double(c.g), Double(c.b)]
        return order(got) == order([want.r, want.g, want.b].map(Double.init)) && got.max()! - got.min()! > 24
    }

    // MARK: - Pixels

    /// `view` on the read island's black, at one pixel a point, read
    /// y-down from the top-left like the island's own coordinates.
    private func pixels(_ view: some View) throws -> IslandPicture {
        try IslandPicture(view, height: IslandConst.read)
    }
}
