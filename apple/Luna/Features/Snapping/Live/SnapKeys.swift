import AppKit

/// The keyboard palette (⌃⌥S), as a reducer: a key and the palette's state
/// in, the next state and what to do out.
///
/// Pure, so every key is tested without an event or a window: the island's
/// key monitor hands in the key code and modifier flags, `SnapService`
/// performs the action through the one apply path.
///
/// Two sides. Sizes walks the eight cards' zones (or, after G, a 12 × 6 grid
/// swept with ⇧); Desks walks the saved desks, and a digit puts back the
/// desk on that key — the number on a desk is the key that puts it back,
/// here as with ⌃⌥. ⇥ switches between them.
enum SnapKeys {

    enum Side: Equatable, Sendable { case sizes, desks }

    /// A zone on a card: the card's slot and the zone's place in its list.
    struct Focus: Equatable, Sendable {
        var card: Int
        var zone: Int
    }

    struct State: Equatable, Sendable {
        var side: Side = .sizes
        /// The zone ⏎ applies; nil until an arrow or a digit picks one.
        var focus: Focus?
        /// The 12 × 6 grid instead of the cards.
        var grid = false
        /// The grid's cell, and the cell a ⇧ sweep started from.
        var cell = Self.firstCell
        var anchor: GridCell?
        /// The desk ⏎ puts back on the Desks side, by place in the list.
        var desk = 0

        /// Where the grid's cell starts: left of centre, so ⇧→ has room to sweep.
        static let firstCell = GridCell(col: 4, row: 2)

        /// The zone in focus, as the header names it and the footprint shows it.
        func hovered(cards: [PaletteCard]) -> SnapTarget? {
            guard side == .sizes, !grid, let focus, let zone = SnapKeys.zone(focus, in: cards) else { return nil }
            return .zone(card: focus.card, id: zone.id, frame: zone.frame)
        }

        /// The grid's selection, on the 24 × 12 grid; nil off the grid.
        var gridSelection: GridFrame? {
            grid ? SnapPaletteGeometry.gridFrame(anchor: anchor ?? cell, to: cell) : nil
        }
    }

    enum Action: Equatable, Sendable {
        /// A zone of a card.
        case apply(SnapTarget)
        /// The grid's selection.
        case applyGrid(GridFrame)
        case close
        /// The window goes to the notch.
        case park
        /// The desk at this place in the Desks side's list.
        case putDeskBack(Int)
        /// The windows as they are, saved as a new desk.
        case saveDesk
    }

    /// The keys the palette answers, as `NSEvent.keyCode` gives them.
    enum Key {
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
        static let `return`: UInt16 = 36, keypadEnter: UInt16 = 76
        static let escape: UInt16 = 53, tab: UInt16 = 48
        static let g: UInt16 = 5, p: UInt16 = 35, s: UInt16 = 1
        /// 1…9 on the number row; the codes follow the keyboard, not the digits.
        static let digits: [UInt16] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    }

    /// Cards on a row: ↑ and ↓ move by this many.
    static let row = 4

    /// `desks` is each listed desk's key, in the Desks side's order: 1–9, or
    /// 0 for a desk with none.
    static func reduce(_ state: State, keyCode: UInt16, modifiers: NSEvent.ModifierFlags,
                       cards: [PaletteCard], desks: [Int]) -> (state: State, action: Action?) {
        // An arrow carries the numeric-pad and function flags: only these four
        // are the user's modifiers.
        let held = modifiers.intersection([.command, .control, .option, .shift])
        let shortcut = !held.isDisjoint(with: [.command, .control, .option])
        if shortcut {
            let save = state.side == .desks && keyCode == Key.s && held == .command
            return (state, save ? .saveDesk : nil)
        }

        switch keyCode {
        case Key.escape: return (state, .close)
        case Key.tab:
            var next = state
            next.side = state.side == .sizes ? .desks : .sizes
            return (next, nil)
        default: break
        }

        switch state.side {
        case .desks: return desksKey(state, keyCode, desks: desks)
        case .sizes where state.grid: return gridKey(state, keyCode, sweeping: held.contains(.shift))
        case .sizes: return cardsKey(state, keyCode, cards: cards)
        }
    }

    // MARK: - The cards

    private static func cardsKey(_ state: State, _ key: UInt16, cards: [PaletteCard]) -> (state: State, action: Action?) {
        var next = state
        switch key {
        case Key.right, Key.left:
            let zones = readingOrder(cards)
            guard !zones.isEmpty else { return (state, nil) }
            guard let focus = state.focus, let at = zones.firstIndex(of: focus) else {
                next.focus = zones[0]
                return (next, nil)
            }
            next.focus = zones[key == Key.right ? min(at + 1, zones.count - 1) : max(at - 1, 0)]
        case Key.down, Key.up:
            let card: Int
            if let focus = state.focus {
                card = focus.card + (key == Key.down ? row : -row)
            } else {
                // Nothing picked yet: the row the arrow points at.
                card = key == Key.down ? row : 0
            }
            // Past the first or second row, the focus stays where it is.
            guard firstZone(of: card, in: cards) else { return (state, nil) }
            next.focus = Focus(card: card, zone: 0)
        case Key.g:
            next.grid = true
            next.anchor = nil
        case Key.p:
            return (state, .park)
        case Key.return, Key.keypadEnter:
            return (state, state.hovered(cards: cards).map(Action.apply))
        default:
            guard let n = Key.digits.firstIndex(of: key), n < PaletteSlots.count,
                  firstZone(of: n, in: cards) else { return (state, nil) }
            next.focus = Focus(card: n, zone: 0)
        }
        return (next, nil)
    }

    /// Every zone of every card, card by card: what ← and → walk.
    private static func readingOrder(_ cards: [PaletteCard]) -> [Focus] {
        cards.enumerated().flatMap { ci, card in card.zones.indices.map { Focus(card: ci, zone: $0) } }
    }

    private static func firstZone(of card: Int, in cards: [PaletteCard]) -> Bool {
        cards.indices.contains(card) && !cards[card].zones.isEmpty
    }

    fileprivate static func zone(_ focus: Focus, in cards: [PaletteCard]) -> PaletteZone? {
        guard cards.indices.contains(focus.card), cards[focus.card].zones.indices.contains(focus.zone) else { return nil }
        return cards[focus.card].zones[focus.zone]
    }

    // MARK: - The grid

    private static func gridKey(_ state: State, _ key: UInt16, sweeping: Bool) -> (state: State, action: Action?) {
        var next = state
        let step: (dc: Int, dr: Int)?
        switch key {
        case Key.left: step = (-1, 0)
        case Key.right: step = (1, 0)
        case Key.up: step = (0, -1)
        case Key.down: step = (0, 1)
        case Key.g:
            next.grid = false
            next.anchor = nil
            return (next, nil)
        case Key.p: return (state, .park)
        case Key.return, Key.keypadEnter: return (state, state.gridSelection.map(Action.applyGrid))
        default: return (state, nil)
        }
        guard let step else { return (state, nil) }
        // ⇧ holds the corner the sweep started from; a plain arrow lets it go.
        next.anchor = sweeping ? (state.anchor ?? state.cell) : nil
        next.cell = GridCell(col: min(max(state.cell.col + step.dc, 0), SnapPaletteGeometry.gridColumns - 1),
                             row: min(max(state.cell.row + step.dr, 0), SnapPaletteGeometry.gridRows - 1))
        return (next, nil)
    }

    // MARK: - Desks

    private static func desksKey(_ state: State, _ key: UInt16, desks: [Int]) -> (state: State, action: Action?) {
        var next = state
        let count = desks.count
        switch key {
        case Key.down, Key.up:
            guard count > 0 else { return (state, nil) }
            next.desk = min(max(state.desk + (key == Key.down ? 1 : -1), 0), count - 1)
            return (next, nil)
        case Key.return, Key.keypadEnter:
            guard count > 0 else { return (state, nil) }
            return (state, .putDeskBack(min(state.desk, count - 1)))
        default:
            // Digit N is the desk on key N, not the N-th row.
            guard let n = Key.digits.firstIndex(of: key), let listed = desks.firstIndex(of: n + 1) else { return (state, nil) }
            next.desk = listed
            return (next, .putDeskBack(listed))
        }
    }
}
