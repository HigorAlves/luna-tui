import Testing
import CoreGraphics
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Settings → Snapping → Layouts' editor: the 24 × 12 grid at a fixed size,
/// 13 pt a cell, hit-tested from that constant. A drag adds a zone snapped to
/// whole cells, never over another; a click selects one; ⌫ removes it.
@Suite
struct LayoutEditorTests {

    private let a = GridFrame(col: 0, row: 0, cols: 6, rows: 12)
    private let b = GridFrame(col: 6, row: 0, cols: 18, rows: 12)

    // MARK: - Cells

    @Test func theEditorIsTheGridAtThirteenPointsACell() {
        #expect(LayoutEditing.canvas == CGSize(width: 312, height: 156))
        #expect(LayoutEditing.rect(of: b) == CGRect(x: 78, y: 0, width: 234, height: 156))
    }

    @Test func aPointSnapsToTheCellUnderIt() {
        #expect(LayoutEditing.cell(at: CGPoint(x: 0, y: 0)) == GridCell(col: 0, row: 0))
        #expect(LayoutEditing.cell(at: CGPoint(x: 12.9, y: 13)) == GridCell(col: 0, row: 1))
        #expect(LayoutEditing.cell(at: CGPoint(x: 311, y: 155)) == GridCell(col: 23, row: 11))
        // A drag may leave the canvas: past an edge is the edge's cell.
        #expect(LayoutEditing.cell(at: CGPoint(x: -20, y: 400)) == GridCell(col: 0, row: 11))
    }

    /// The cells (2, 1) to (7, 4), whichever end the drag started from.
    @Test func aDragSweepsTheCellsBetweenItsEnds() {
        let drag = LayoutEditing.Drag(start: CGPoint(x: 30, y: 20), end: CGPoint(x: 100, y: 60))
        let swept = GridFrame(col: 2, row: 1, cols: 6, rows: 4)
        #expect(LayoutEditing.frame(of: drag) == swept)
        #expect(LayoutEditing.frame(of: .init(start: drag.end, end: drag.start)) == swept)
    }

    // MARK: - Adding

    @Test func aDragAddsAZone() {
        let zones = LayoutEditing.add(drag: .init(start: CGPoint(x: 1, y: 1), end: CGPoint(x: 77, y: 155)), to: [])
        #expect(zones == [a])
    }

    @Test func aZoneNeverOverlapsAnother() {
        // From inside A, column 5, to column 10: refused, nothing changes.
        #expect(LayoutEditing.add(drag: .init(start: CGPoint(x: 70, y: 2), end: CGPoint(x: 135, y: 70)), to: [a]) == [a])
        // From column 6, right beside A: added after it.
        #expect(LayoutEditing.add(drag: .init(start: CGPoint(x: 80, y: 2), end: CGPoint(x: 135, y: 70)), to: [a])
                == [a, GridFrame(col: 6, row: 0, cols: 5, rows: 6)])
    }

    @Test func twoZonesOverlapWhenTheyShareACell() {
        #expect(LayoutEditing.overlaps(a, GridFrame(col: 5, row: 3, cols: 2, rows: 2)))
        #expect(LayoutEditing.overlaps(a, a))
        // Sharing an edge is not sharing a cell.
        #expect(!LayoutEditing.overlaps(a, b))
        #expect(!LayoutEditing.overlaps(GridFrame(col: 0, row: 0, cols: 24, rows: 6), GridFrame(col: 0, row: 6, cols: 24, rows: 6)))
    }

    // MARK: - Releasing

    /// What letting go does: a click selects the zone under it, or none; a
    /// drag adds a zone, unless it would overlap one.
    @Test func lettingGoSelectsOrAdds() {
        let zones = [a]
        #expect(LayoutEditing.release(.init(start: CGPoint(x: 40, y: 50), end: CGPoint(x: 41, y: 51)), zones: zones) == .select(0))
        #expect(LayoutEditing.release(.init(start: CGPoint(x: 200, y: 50), end: CGPoint(x: 200, y: 50)), zones: zones) == .select(nil))
        #expect(LayoutEditing.release(.init(start: CGPoint(x: 80, y: 2), end: CGPoint(x: 135, y: 70)), zones: zones)
                == .add(GridFrame(col: 6, row: 0, cols: 5, rows: 6)))
        #expect(LayoutEditing.release(.init(start: CGPoint(x: 70, y: 2), end: CGPoint(x: 135, y: 70)), zones: zones)
                == .refused(GridFrame(col: 5, row: 0, cols: 6, rows: 6)))
    }

    @Test func theZoneUnderAPointIsFound() {
        #expect(LayoutEditing.zone(at: CGPoint(x: 100, y: 100), in: [a, b]) == 1)
        #expect(LayoutEditing.zone(at: CGPoint(x: 10, y: 100), in: [a, b]) == 0)
        #expect(LayoutEditing.zone(at: CGPoint(x: 100, y: 100), in: [a]) == nil)
    }

    // MARK: - Removing

    @Test func removingAZoneKeepsTheOthersInOrder() {
        let c = GridFrame(col: 0, row: 0, cols: 1, rows: 1)
        #expect(LayoutEditing.remove(1, from: [a, b, c]) == [a, c])
        #expect(LayoutEditing.remove(3, from: [a, b, c]) == [a, b, c])
    }

    /// A layout with no zones would be an empty card, and is not kept.
    @Test func aLayoutKeepsOneZoneAtLeast() {
        #expect(LayoutEditing.remove(0, from: [a]) == [a])
    }

    // MARK: - The Layouts tab

    @Test func theShortcutCyclesTheZonesByLetter() {
        #expect(LayoutsTab.cycleLine(count: 4) == "cycles A → B → C → D")
        #expect(LayoutsTab.cycleLine(count: 2) == "cycles A → B")
        #expect(LayoutsTab.cycleLine(count: 1) == "puts the window on A")
    }

    /// A new layout is two halves, named after the layouts there are: ready
    /// to draw on, and never an empty card.
    @Test func aNewLayoutIsTwoHalvesWithAFreshName() {
        let first = LayoutsTab.newLayout(existing: [])
        #expect(first.name == "Layout 1")
        #expect(first.zones == [GridFrame(col: 0, row: 0, cols: 12, rows: 12), GridFrame(col: 12, row: 0, cols: 12, rows: 12)])
        #expect(first.validated() == first)
        #expect(first.shortcut == nil)
        #expect(LayoutsTab.newLayout(existing: [first]).name == "Layout 2")
        var renamed = first
        renamed.name = "Layout 2"
        #expect(LayoutsTab.newLayout(existing: [renamed]).name == "Layout 1")
    }

    /// "In the palette: takes the place of" names each slot by the card Luna
    /// would show there without the layout.
    @Test func eachSlotIsNamedByTheCardItWouldShow() {
        let mine = SnapLayout(name: "Review", zones: [a, b], shortcut: nil)
        let cards = PaletteSlots.default.placing(.custom(mine.id), at: 6).resolved(layouts: [mine])
        let names = LayoutsTab.slotNames(cards: cards, layout: mine.id)
        #expect(names.count == 8)
        #expect(names[0] == "Left & Right, slot 1")
        #expect(names[6] == "Center & Sidebars, slot 7")
    }
}
