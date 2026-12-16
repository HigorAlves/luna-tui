import Testing
import Foundation
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The palette is eight cards. The built-in ones are named subsets of the
/// command catalogue, so a zone in the palette lands where its shortcut does;
/// a slot can hold one of the user's own layouts instead.
@Suite
struct SnapLayoutTests {

    // MARK: - The built-in cards

    @Test func thereAreEightBuiltInCards() {
        #expect(BuiltinCard.allCases.count == 8)
    }

    /// Together the cards hold every grid size in the catalogue and nothing
    /// that is not one (restore, the display moves, the desks). A third can sit
    /// on two cards: beside its two thirds, and with the other thirds.
    @Test func theCardsCoverExactlyTheEighteenGridSizes() {
        let ids = BuiltinCard.allCases.flatMap { $0.zones.compactMap(\.id) }
        let sizes: Set<SnapCommand.ID> = [
            .left, .right, .top, .bottom,
            .topLeft, .topRight, .bottomLeft, .bottomRight,
            .leftThird, .centerThird, .rightThird,
            .leftTwoThirds, .rightTwoThirds,
            .wideCenter, .leftSidebar, .rightSidebar,
            .maximize, .center,
        ]
        #expect(sizes.count == 18)
        #expect(Set(ids) == sizes)
    }

    @Test func eachZoneLandsWhereItsShortcutDoes() {
        let catalogue = Dictionary(uniqueKeysWithValues: SnapCommand.defaults.map { ($0.id, $0.target) })
        for card in BuiltinCard.allCases {
            #expect(!card.zones.isEmpty, "\(card.rawValue) has no zones")
            for zone in card.zones {
                #expect(zone.id != nil, "a built-in zone names its command")
                #expect(zone.id.flatMap { catalogue[$0] } == zone.frame, "\(card.rawValue): \(String(describing: zone.id))")
            }
        }
    }

    @Test func theCardsHoldTheZonesTheStudyDraws() {
        #expect(BuiltinCard.halves.zones.map(\.id) == [.left, .right])
        #expect(BuiltinCard.topBottom.zones.map(\.id) == [.top, .bottom])
        #expect(BuiltinCard.quarters.zones.map(\.id) == [.topLeft, .topRight, .bottomLeft, .bottomRight])
        #expect(BuiltinCard.thirds.zones.map(\.id) == [.leftThird, .centerThird, .rightThird])
        #expect(BuiltinCard.twoThirdsLeft.zones.map(\.id) == [.leftTwoThirds, .rightThird])
        #expect(BuiltinCard.twoThirdsRight.zones.map(\.id) == [.leftThird, .rightTwoThirds])
        #expect(BuiltinCard.sidebars.zones.map(\.id) == [.leftSidebar, .wideCenter, .rightSidebar])
    }

    /// Center sits inside maximize: it is listed last so it is drawn on top,
    /// and the hit-test, walking the zones backwards, finds it first.
    @Test func theScreenCardIsMaximizeWithCenterOnTop() {
        let zones = BuiltinCard.screen.zones
        #expect(zones.map(\.id) == [.maximize, .center])
        #expect(zones[0].frame == GridFrame(col: 0, row: 0, cols: 24, rows: 12))
        #expect(zones[1].frame == GridFrame(col: 4, row: 2, cols: 16, rows: 8))
    }

    @Test func everyCardHasAName() {
        #expect(BuiltinCard.allCases.allSatisfy { !$0.name.isEmpty })
        #expect(Set(BuiltinCard.allCases.map(\.name)).count == 8)
    }

    // MARK: - Palette slots

    @Test func theDefaultSlotsAreTheBuiltInsInOrder() {
        #expect(PaletteSlots.default.slots == [
            .builtin(.halves), .builtin(.topBottom), .builtin(.quarters), .builtin(.thirds),
            .builtin(.twoThirdsLeft), .builtin(.twoThirdsRight), .builtin(.sidebars), .builtin(.screen),
        ])
    }

    @Test func slotsRoundTripThroughJSON() throws {
        var slots = PaletteSlots.default
        slots.slots[3] = .custom(UUID())
        let back = try JSONDecoder().decode(PaletteSlots.self, from: JSONEncoder().encode(slots))
        #expect(back == slots)
    }

    @Test func theDefaultSlotsResolveToTheBuiltInCards() {
        let cards = PaletteSlots.default.resolved(layouts: [])
        #expect(cards.count == 8)
        #expect(cards.map(\.ref) == PaletteSlots.default.slots)
        #expect(cards[0].name == BuiltinCard.halves.name)
        #expect(cards[7].zones == BuiltinCard.screen.zones)
    }

    @Test func aSlotHoldingACustomLayoutShowsItsZones() {
        let mine = SnapLayout(name: "Code + Docs",
                              zones: [.init(col: 0, row: 0, cols: 18, rows: 12), .init(col: 18, row: 0, cols: 6, rows: 12)],
                              shortcut: nil)
        var slots = PaletteSlots.default
        slots.slots[2] = .custom(mine.id)
        let cards = slots.resolved(layouts: [mine])
        #expect(cards[2].ref == .custom(mine.id))
        #expect(cards[2].name == "Code + Docs")
        #expect(cards[2].zones == [PaletteZone(id: nil, frame: .init(col: 0, row: 0, cols: 18, rows: 12)),
                                   PaletteZone(id: nil, frame: .init(col: 18, row: 0, cols: 6, rows: 12))])
    }

    /// A slot whose layout was deleted shows what the slot held by default
    /// rather than an empty card.
    @Test func aSlotWhoseLayoutWasDeletedFallsBackToItsDefault() {
        var slots = PaletteSlots.default
        slots.slots[2] = .custom(UUID())
        let cards = slots.resolved(layouts: [])
        #expect(cards[2].ref == .builtin(.quarters))
        #expect(cards[2].zones == BuiltinCard.quarters.zones)
    }

    @Test func aShortSavedListIsFilledFromTheDefaults() {
        let cards = PaletteSlots(slots: [.builtin(.screen)]).resolved(layouts: [])
        #expect(cards.count == 8)
        #expect(cards[0].ref == .builtin(.screen))
        #expect(cards[1].ref == .builtin(.topBottom))
    }

    // MARK: - Choosing what a slot shows

    /// Settings → Snapping → Palette: a card another slot shows changes
    /// places with the one there, so no card is on the palette twice.
    @Test func placingACardAnotherSlotShowsSwapsTheTwo() {
        let slots = PaletteSlots.default.placing(.builtin(.thirds), at: 0)
        #expect(slots.slots == [
            .builtin(.thirds), .builtin(.topBottom), .builtin(.quarters), .builtin(.halves),
            .builtin(.twoThirdsLeft), .builtin(.twoThirdsRight), .builtin(.sidebars), .builtin(.screen),
        ])
    }

    @Test func placingALayoutTakesTheSlotsPlace() {
        let mine = UUID()
        let slots = PaletteSlots.default.placing(.custom(mine), at: 6)
        #expect(slots.slots[6] == .custom(mine))
        #expect(slots.slots.filter { $0 == .builtin(.sidebars) }.isEmpty)
        #expect(slots.slot(of: .custom(mine)) == 6)
        // Moved to another slot, the card there takes the slot it left.
        let moved = slots.placing(.custom(mine), at: 1)
        #expect(moved.slots[1] == .custom(mine))
        #expect(moved.slots[6] == .builtin(.topBottom))
    }

    @Test func aShortListIsFilledBeforeASlotIsChosen() {
        // Slot 0 holds the screen card; the rest are the defaults, halves
        // nowhere among them, so slot 7 simply takes it.
        let slots = PaletteSlots(slots: [.builtin(.screen)]).placing(.builtin(.halves), at: 7)
        #expect(slots.slots.count == 8)
        #expect(slots.slots[0] == .builtin(.screen))
        #expect(slots.slots[1] == .builtin(.topBottom))
        #expect(slots.slots[7] == .builtin(.halves))
    }

    @Test func aSlotPastTheEighthChangesNothing() {
        #expect(PaletteSlots.default.placing(.builtin(.halves), at: 8) == PaletteSlots.default)
        #expect(PaletteSlots.default.placing(.builtin(.halves), at: -1) == PaletteSlots.default)
    }

    /// Taken off the palette, a layout's slot shows what it holds by default.
    @Test func removingALayoutGivesItsSlotBackItsDefault() {
        let mine = UUID()
        let slots = PaletteSlots.default.placing(.custom(mine), at: 2).removing(.custom(mine))
        #expect(slots == PaletteSlots.default)
        #expect(slots.slot(of: .custom(mine)) == nil)
    }

    /// A layout in slot 2 took Quarters' place, and Quarters was then put
    /// in slot 5 instead of Two Thirds Right. Taking the layout off refills
    /// slot 2 with the card no slot shows, not Quarters a second time.
    @Test func removingALayoutRefillsWithACardNotShown() {
        let mine = UUID()
        let slots = PaletteSlots.default.placing(.custom(mine), at: 2).placing(.builtin(.quarters), at: 5)
        #expect(slots.slots[5] == .builtin(.quarters))
        let removed = slots.removing(.custom(mine))
        #expect(removed.slots[2] == .builtin(.twoThirdsRight))
        #expect(Set(removed.slots).count == PaletteSlots.count, "no card twice")
    }

    /// The same, with the layout deleted rather than taken off: the slot
    /// shows the card no slot shows.
    @Test func aDeletedLayoutsSlotShowsACardNotShown() {
        let mine = UUID()
        let slots = PaletteSlots.default.placing(.custom(mine), at: 2).placing(.builtin(.quarters), at: 5)
        let cards = slots.resolved(layouts: [])
        #expect(cards[2].ref == .builtin(.twoThirdsRight))
        #expect(Set(cards.map(\.ref)).count == PaletteSlots.count, "no card twice")
    }

    /// Two layouts gone, two slots refilled: each with a different card.
    @Test func twoDeletedLayoutsRefillWithTwoCards() {
        let a = UUID(), b = UUID()
        let slots = PaletteSlots.default.placing(.custom(a), at: 0).placing(.custom(b), at: 1)
            .placing(.builtin(.halves), at: 6).placing(.builtin(.topBottom), at: 7)
        let cards = slots.resolved(layouts: [])
        #expect(Set(cards.map(\.ref)).count == PaletteSlots.count)
        #expect(cards[0].ref == .builtin(.sidebars) && cards[1].ref == .builtin(.screen))
    }

    // MARK: - Custom layouts

    @Test func aLayoutRoundTripsThroughJSON() throws {
        let layout = SnapLayout(name: "Three Up", zones: [.init(col: 0, row: 0, cols: 8, rows: 12)],
                                shortcut: KeyboardShortcut(keyCode: 0, modifiers: [.control, .option, .command]))
        let back = try JSONDecoder().decode(SnapLayout.self, from: JSONEncoder().encode(layout))
        #expect(back == layout)
    }

    @Test func aLayoutWithNoZonesIsRejected() {
        #expect(SnapLayout(name: "Empty", zones: [], shortcut: nil).validated() == nil)
    }

    @Test func aZoneOutsideTheGridIsRejected() {
        let outside: [GridFrame] = [
            .init(col: 20, row: 0, cols: 6, rows: 12),   // past column 24
            .init(col: 0, row: 8, cols: 12, rows: 6),    // past row 12
            .init(col: -1, row: 0, cols: 4, rows: 4),
            .init(col: 0, row: 0, cols: 0, rows: 4),     // no width
        ]
        for frame in outside {
            #expect(SnapLayout(name: "Bad", zones: [frame], shortcut: nil).validated() == nil, "\(frame)")
        }
    }

    @Test func aLayoutInsideTheGridIsKept() {
        let ok = SnapLayout(name: "Fine", zones: [.init(col: 0, row: 0, cols: 24, rows: 12)], shortcut: nil)
        #expect(ok.validated() == ok)
    }
}
