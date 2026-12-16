import Testing
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// ⌃⌥S's palette, driven by key codes alone: no events, no window.
///
/// The eight default cards, zones in reading order:
/// 0 halves (left, right) · 1 top & bottom · 2 quarters (TL, TR, BL, BR) ·
/// 3 thirds · 4 ⅔|⅓ · 5 ⅓|⅔ · 6 sidebars (left, wide center, right) ·
/// 7 screen (maximize, center).
@Suite
struct SnapKeysTests {

    private let cards = PaletteSlots.default.resolved(layouts: [])

    // Key codes, as macOS sends them.
    private let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    private let enter: UInt16 = 36, keypadEnter: UInt16 = 76, esc: UInt16 = 53, tab: UInt16 = 48
    private let g: UInt16 = 5, p: UInt16 = 35, s: UInt16 = 1
    /// 1…9 on the number row.
    private let digit: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]

    private func press(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags = [], from state: SnapKeys.State,
                       desks: [Int] = []) -> (state: SnapKeys.State, action: SnapKeys.Action?) {
        SnapKeys.reduce(state, keyCode: code, modifiers: modifiers, cards: cards, desks: desks)
    }

    /// Several keys in a row; the last one's action.
    private func keys(_ codes: [UInt16], _ modifiers: NSEvent.ModifierFlags = [], from state: SnapKeys.State = .init(),
                      desks: [Int] = []) -> (state: SnapKeys.State, action: SnapKeys.Action?) {
        var out: (state: SnapKeys.State, action: SnapKeys.Action?) = (state, nil)
        for code in codes { out = press(code, modifiers, from: out.state, desks: desks) }
        return out
    }

    private func at(_ card: Int, _ zone: Int) -> SnapKeys.State {
        var state = SnapKeys.State()
        state.focus = .init(card: card, zone: zone)
        return state
    }

    // MARK: - Sizes

    @Test func itOpensOnTheSizesWithNothingPicked() {
        let state = SnapKeys.State()
        #expect(state.side == .sizes)
        #expect(state.focus == nil)
        #expect(!state.grid)
        #expect(state.hovered(cards: cards) == nil)
        #expect(press(enter, from: state).action == nil, "⏎ with nothing picked does nothing")
    }

    @Test func rightAndLeftStepThroughTheZonesInReadingOrder() {
        #expect(keys([right]).state.focus == .init(card: 0, zone: 0), "the first press lands on Left Half")
        #expect(keys([right, right]).state.focus == .init(card: 0, zone: 1))
        #expect(keys([right, right, right]).state.focus == .init(card: 1, zone: 0), "on to the next card")
        #expect(keys([left], from: at(1, 0)).state.focus == .init(card: 0, zone: 1), "back to Right Half")
        #expect(keys([left], from: at(0, 0)).state.focus == .init(card: 0, zone: 0), "nothing before the first")
        #expect(keys([right], from: at(7, 1)).state.focus == .init(card: 7, zone: 1), "nothing after the last")
    }

    @Test func returnAppliesTheZoneInFocus() {
        #expect(keys([right, right, right, enter]).action
                == .apply(.zone(card: 1, id: .top, frame: GridFrame(col: 0, row: 0, cols: 24, rows: 6))))
        #expect(press(keypadEnter, from: at(0, 1)).action
                == .apply(.zone(card: 0, id: .right, frame: GridFrame(col: 12, row: 0, cols: 12, rows: 12))))
        #expect(at(7, 1).hovered(cards: cards) == .zone(card: 7, id: .center, frame: GridFrame(col: 4, row: 2, cols: 16, rows: 8)))
    }

    @Test func upAndDownMoveARowLandingOnItsFirstZone() {
        #expect(press(down, from: at(2, 3)).state.focus == .init(card: 6, zone: 0), "Bottom Right to Left Sidebar")
        #expect(press(up, from: at(6, 2)).state.focus == .init(card: 2, zone: 0), "Right Sidebar to Top Left")
        #expect(press(down, from: at(5, 1)).state.focus == .init(card: 5, zone: 1), "nothing below the second row")
        #expect(press(up, from: at(1, 1)).state.focus == .init(card: 1, zone: 1), "nothing above the first")
        #expect(press(down, from: .init()).state.focus == .init(card: 4, zone: 0))
        #expect(press(up, from: .init()).state.focus == .init(card: 0, zone: 0))
    }

    @Test func oneToEightJumpToACard() {
        #expect(press(digit[2], from: .init()).state.focus == .init(card: 2, zone: 0), "3: quarters")
        #expect(press(digit[7], from: at(0, 1)).state.focus == .init(card: 7, zone: 0), "8: the screen")
        #expect(press(digit[8], from: at(0, 1)).state.focus == .init(card: 0, zone: 1), "there is no ninth card")
    }

    @Test func escClosesPParksTabSwitchesSides() {
        #expect(press(esc, from: at(3, 1)).action == .close)
        #expect(press(p, from: at(3, 1)).action == .park)
        let desks = press(tab, from: at(3, 1))
        #expect(desks.state.side == .desks)
        #expect(desks.action == nil)
        #expect(press(tab, from: desks.state).state == at(3, 1), "and back, where it was")
    }

    /// Arrow keys arrive with the numeric-pad and function flags set.
    @Test func anArrowsOwnFlagsAreNotModifiers() {
        #expect(press(right, [.numericPad, .function], from: .init()).state.focus == .init(card: 0, zone: 0))
    }

    @Test func aKeyHeldWithCommandControlOrOptionIsNotThePalettes() {
        for modifier: NSEvent.ModifierFlags in [.command, .control, .option] {
            let out = press(right, modifier, from: at(0, 0))
            #expect(out.state == at(0, 0))
            #expect(out.action == nil)
        }
        #expect(press(s, .command, from: at(0, 0)).action == nil, "⌘S saves on the Desks side")
    }

    // MARK: - The grid

    @Test func gTogglesTheGrid() {
        let on = press(g, from: at(0, 0)).state
        #expect(on.grid)
        #expect(on.hovered(cards: cards) == nil)
        #expect(on.gridSelection == GridFrame(col: 8, row: 4, cols: 2, rows: 2), "one cell, 2 × 2 of the full grid")
        #expect(!press(g, from: on).state.grid)
        #expect(at(0, 0).gridSelection == nil)
    }

    @Test func arrowsMoveTheCellAndReturnAppliesIt() {
        let moved = keys([g, right, right, up])
        #expect(moved.state.cell == GridCell(col: 6, row: 1))
        #expect(press(enter, from: moved.state).action == .applyGrid(GridFrame(col: 12, row: 2, cols: 2, rows: 2)))
    }

    @Test func shiftArrowsSweepFromWhereTheyStarted() {
        let grid = press(g, from: .init()).state
        let swept = keys([right, right, down], .shift, from: grid)
        #expect(swept.state.anchor == GridCell(col: 4, row: 2))
        #expect(swept.state.cell == GridCell(col: 6, row: 3))
        #expect(press(enter, from: swept.state).action == .applyGrid(GridFrame(col: 8, row: 4, cols: 6, rows: 4)))

        let back = keys([left, left, left, left, left, left, up, up, up], .shift, from: grid)
        #expect(press(enter, from: back.state).action == .applyGrid(GridFrame(col: 0, row: 0, cols: 10, rows: 6)),
                "swept up and to the left, and stopped at the grid's edge")

        let plain = press(right, from: swept.state).state
        #expect(plain.anchor == nil, "an arrow without ⇧ starts again from one cell")
        #expect(plain.gridSelection == GridFrame(col: 14, row: 6, cols: 2, rows: 2))
    }

    @Test func theCellStaysOnTheGrid() {
        var corner = press(g, from: .init()).state
        corner.cell = GridCell(col: 11, row: 5)
        #expect(keys([right, down], from: corner).state.cell == GridCell(col: 11, row: 5))
        corner.cell = GridCell(col: 0, row: 0)
        #expect(keys([left, up], from: corner).state.cell == GridCell(col: 0, row: 0))
    }

    @Test func theGridStillClosesParksAndSwitchesSides() {
        let grid = press(g, from: .init()).state
        #expect(press(esc, from: grid).action == .close)
        #expect(press(p, from: grid).action == .park)
        #expect(press(tab, from: grid).state.side == .desks)
        #expect(press(digit[0], from: grid).state == grid, "cards are not picked under the grid")
    }

    // MARK: - Desks

    private var desksSide: SnapKeys.State {
        var state = SnapKeys.State()
        state.side = .desks
        return state
    }

    @Test func upAndDownWalkTheDesksAndReturnPutsOneBack() {
        let third = keys([down, down, down], from: desksSide, desks: [1, 2, 3])
        #expect(third.state.desk == 2, "three desks: the last is the third")
        #expect(press(enter, from: third.state, desks: [1, 2, 3]).action == .putDeskBack(2))
        #expect(press(up, from: third.state, desks: [1, 2, 3]).state.desk == 1)
        #expect(press(up, from: desksSide, desks: [1, 2, 3]).state.desk == 0)
    }

    /// The number on a desk is the key that puts it back, here as with ⌃⌥:
    /// digit N is the desk on key N, wherever the list has it.
    @Test func aDigitPutsBackTheDeskOnThatKey() {
        #expect(press(digit[0], from: desksSide, desks: [1, 2, 3]).action == .putDeskBack(0))
        #expect(press(digit[2], from: desksSide, desks: [1, 2, 3]).action == .putDeskBack(2))
        #expect(press(digit[3], from: desksSide, desks: [1, 2, 3]).action == nil, "no desk on key 4")
        #expect(press(digit[8], from: desksSide, desks: [9]).action == .putDeskBack(0), "9 is a desk's key")
        // Keys 2 and 5, then a desk with none: 5 is the second listed, 3 is nobody's.
        let keyed = [2, 5, 0]
        #expect(press(digit[4], from: desksSide, desks: keyed).action == .putDeskBack(1))
        #expect(press(digit[4], from: desksSide, desks: keyed).state.desk == 1, "the focus follows")
        #expect(press(digit[0], from: desksSide, desks: keyed).action == nil, "the first listed is on key 2")
        #expect(press(digit[2], from: desksSide, desks: keyed).action == nil)
    }

    @Test func commandSSavesTheWindowsAsADesk() {
        #expect(press(s, .command, from: desksSide, desks: []).action == .saveDesk)
        #expect(press(s, from: desksSide, desks: [1, 2]).action == nil, "S alone is not a save")
    }

    @Test func withNoDesksThereIsNothingToPutBack() {
        #expect(press(enter, from: desksSide, desks: []).action == nil)
        #expect(press(down, from: desksSide, desks: []).state.desk == 0)
    }

    @Test func theDesksSideClosesAndGoesBackToSizes() {
        #expect(press(esc, from: desksSide, desks: [1, 2]).action == .close)
        #expect(press(tab, from: desksSide, desks: [1, 2]).state.side == .sizes)
        #expect(press(p, from: desksSide, desks: [1, 2]).action == nil, "parking is the window's, on the Sizes side")
        #expect(press(g, from: desksSide, desks: [1, 2]).state == desksSide, "no grid of desks")
    }
}
