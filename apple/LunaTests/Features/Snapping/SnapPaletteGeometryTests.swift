import Testing
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// Where everything on the palette sits, island-local and y-down: the cards,
/// their zones, the ⇧ grid, the header's chips and the rail. The drawing and
/// the hit-test both read these; `SnapPaletteColourTests` checks the drawing
/// lands on them.
@Suite
struct SnapPaletteGeometryTests {

    // MARK: - The eight cards

    private let cards = PaletteSlots.default.resolved(layouts: [])

    /// Two rows of four on the read island, clear of the rail.
    @Test func theCardsSitInTwoRowsOfFour() {
        #expect(SnapPaletteGeometry.cardRect(0) == CGRect(x: 106, y: 58, width: 125, height: 78))
        #expect(SnapPaletteGeometry.cardRect(1) == CGRect(x: 239, y: 58, width: 125, height: 78))
        #expect(SnapPaletteGeometry.cardRect(3) == CGRect(x: 505, y: 58, width: 125, height: 78))
        #expect(SnapPaletteGeometry.cardRect(4) == CGRect(x: 106, y: 146, width: 125, height: 78))
        #expect(SnapPaletteGeometry.cardRect(7) == CGRect(x: 505, y: 146, width: 125, height: 78))
        #expect(SnapPaletteGeometry.cardRect(7).maxY <= IslandConst.read)
        #expect(SnapPaletteGeometry.cardRect(0).minX == IslandConst.contentLeading)
    }

    /// Inset 5 inside the card, and 3 pt between two zones: each zone gives up
    /// 1.5 pt on every side.
    @Test func theHalvesSitInsideTheirCardWithAGapBetween() {
        let left = SnapPaletteGeometry.zoneRect(card: 0, frame: GridFrame(col: 0, row: 0, cols: 12, rows: 12))
        let right = SnapPaletteGeometry.zoneRect(card: 0, frame: GridFrame(col: 12, row: 0, cols: 12, rows: 12))
        #expect(left == CGRect(x: 112.5, y: 64.5, width: 54.5, height: 65))
        #expect(right == CGRect(x: 170, y: 64.5, width: 54.5, height: 65))
        #expect(right.minX - left.maxX == 3)
    }

    /// Settings draws a card in small from the same rule: the island's card
    /// scaled, its inset and gap with it.
    @Test func aCardDrawnSmallIsTheIslandsCardScaled() {
        let left = GridFrame(col: 0, row: 0, cols: 12, rows: 12)
        #expect(SnapPaletteGeometry.zoneRect(left, in: SnapPaletteGeometry.cardRect(0)) ==
                SnapPaletteGeometry.zoneRect(card: 0, frame: left))
        let small = CGRect(x: 0, y: 0, width: 62.5, height: 39)
        // Inset 2.5, gap 1.5: half of 5 and 3.
        #expect(SnapPaletteGeometry.zoneRect(left, in: small, scale: 0.5) ==
                CGRect(x: 3.25, y: 3.25, width: 27.25, height: 32.5))
    }

    @Test func everyZoneCentreHitsItsZone() {
        for (ci, card) in cards.enumerated() {
            for z in card.zones where z.id != .maximize {
                let r = SnapPaletteGeometry.zoneRect(card: ci, frame: z.frame)
                #expect(SnapPaletteGeometry.target(at: CGPoint(x: r.midX, y: r.midY), cards: cards, mode: .cards, displays: 1)
                        == .zone(card: ci, id: z.id, frame: z.frame), "\(card.name): \(String(describing: z.id))")
            }
        }
    }

    /// Center is drawn over maximize, so it is hit first; maximize is the ring around it.
    @Test func centerWinsOverMaximize() {
        let maximize = GridFrame(col: 0, row: 0, cols: 24, rows: 12)
        let center = GridFrame(col: 4, row: 2, cols: 16, rows: 8)
        let screen = SnapPaletteGeometry.cardRect(7)
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: screen.midX, y: screen.midY), cards: cards, mode: .cards, displays: 1)
                == .zone(card: 7, id: .center, frame: center))
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: 515, y: 156), cards: cards, mode: .cards, displays: 1)
                == .zone(card: 7, id: .maximize, frame: maximize))
    }

    @Test func aGapIsNoTarget() {
        let at = { (x: CGFloat, y: CGFloat) in
            SnapPaletteGeometry.target(at: CGPoint(x: x, y: y), cards: self.cards, mode: .cards, displays: 1)
        }
        #expect(at(168.5, 100) == nil, "between the two halves")
        #expect(at(235, 100) == nil, "between two cards")
        #expect(at(108, 60) == nil, "the card's own margin")
        #expect(at(300, 30) == nil, "the header, with one display")
        #expect(at(320, 240) == nil, "below the cards")
    }

    /// A custom layout's zones carry no command, only their frame.
    @Test func aCustomLayoutsZoneIsHitByItsFrame() {
        let review = SnapLayout(name: "Review", zones: [GridFrame(col: 0, row: 0, cols: 6, rows: 12),
                                                         GridFrame(col: 6, row: 0, cols: 18, rows: 12)])
        let slots = PaletteSlots(slots: [.custom(review.id)] + PaletteSlots.default.slots.dropFirst())
        let custom = slots.resolved(layouts: [review])
        let r = SnapPaletteGeometry.zoneRect(card: 0, frame: review.zones[1])
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: r.midX, y: r.midY), cards: custom, mode: .cards, displays: 1)
                == .zone(card: 0, id: nil, frame: review.zones[1]))
    }

    // MARK: - The grid

    /// 12 × 6 cells over the cards' area, each two of the 24 × 12 grid's columns and rows.
    @Test func theGridCoversTheCards() {
        #expect(SnapPaletteGeometry.gridRect == CGRect(x: 106, y: 58, width: 524, height: 166))
        let at = { (x: CGFloat, y: CGFloat) in
            SnapPaletteGeometry.target(at: CGPoint(x: x, y: y), cards: self.cards, mode: .grid, displays: 1)
        }
        #expect(at(107, 59) == .grid(col: 0, row: 0))
        #expect(at(629, 223) == .grid(col: 11, row: 5))
        // The fifth column runs 280.7…324.3, the third row 113.3…141.
        #expect(at(302, 127) == .grid(col: 4, row: 2))
        #expect(at(300, 240) == nil, "below the grid")
    }

    @Test func twoCellsMakeAFrameOnTheFullGrid() {
        let cell = { (c: Int, r: Int) in GridCell(col: c, row: r) }
        #expect(SnapPaletteGeometry.gridFrame(anchor: cell(4, 2), to: cell(4, 2)) == GridFrame(col: 8, row: 4, cols: 2, rows: 2))
        #expect(SnapPaletteGeometry.gridFrame(anchor: cell(6, 0), to: cell(11, 5)) == GridFrame(col: 12, row: 0, cols: 12, rows: 12))
        #expect(SnapPaletteGeometry.gridFrame(anchor: cell(11, 5), to: cell(6, 0)) == GridFrame(col: 12, row: 0, cols: 12, rows: 12),
                "swept up and to the left")
        #expect(SnapPaletteGeometry.gridFrame(anchor: cell(0, 0), to: cell(11, 5)) == GridFrame(col: 0, row: 0, cols: 24, rows: 12))
        #expect(SnapPaletteGeometry.gridFrame(anchor: cell(2, 1), to: cell(5, 1)) == GridFrame(col: 4, row: 2, cols: 8, rows: 2))
    }

    // MARK: - The header and the rail

    /// With a second display, each display is a chip at the header's right,
    /// left of the ⇧ Grid pill; with one there are none.
    @Test func displayChipsSitInTheHeadersRightPart() throws {
        #expect(SnapPaletteGeometry.gridPill == CGRect(x: 698, y: 19, width: 64, height: 24))
        #expect(SnapPaletteGeometry.displayChip(0, of: 1) == nil)
        #expect(SnapPaletteGeometry.displayChip(0, of: 2) == CGRect(x: 494, y: 18, width: 96, height: 26))
        #expect(SnapPaletteGeometry.displayChip(1, of: 2) == CGRect(x: 590, y: 18, width: 96, height: 26))
        #expect(SnapPaletteGeometry.displayChip(2, of: 2) == nil)
        for count in 2...5 {
            for i in 0..<count {
                let chip = try #require(SnapPaletteGeometry.displayChip(i, of: count))
                #expect(chip.minX >= 390 && chip.maxX <= SnapPaletteGeometry.gridPill.minX, "\(i) of \(count)")
                #expect(SnapPaletteGeometry.target(at: CGPoint(x: chip.midX, y: chip.midY), cards: cards, mode: .cards,
                                                   displays: count) == .display(i))
            }
        }
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: 540, y: 31), cards: cards, mode: .cards, displays: 1) == nil)
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: 540, y: 31), cards: cards, mode: .grid, displays: 2) == .display(0))
    }

    @Test func railIsThePark() {
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: 56, y: 140), cards: [], mode: .cards, displays: 1) == .park)
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: 80, y: 140), cards: cards, mode: .grid, displays: 1) == .park,
                "the rail's edge, in the grid too")
        #expect(SnapPaletteGeometry.target(at: CGPoint(x: 56, y: 165), cards: cards, mode: .cards, displays: 1) == nil)
    }
}
