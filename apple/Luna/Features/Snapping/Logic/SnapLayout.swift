import Foundation

// MARK: - A layout of the user's own

/// A named set of grid frames the user drew in Settings → Snapping → Layouts.
///
/// Its zones are plain grid frames: unlike a built-in card, a custom zone is
/// not a catalogue command, so it has no shortcut of its own. The layout's
/// shortcut cycles its zones instead.
struct SnapLayout: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    var name: String
    var zones: [GridFrame]
    var shortcut: KeyboardShortcut?

    /// The layout as saved, or nil when it cannot be drawn or applied: a layout
    /// with no zones would be an empty card, and a zone past the 24 × 12 grid
    /// would be clamped somewhere the user never drew it.
    func validated() -> SnapLayout? {
        guard !zones.isEmpty, zones.allSatisfy(Self.fitsTheGrid) else { return nil }
        return self
    }

    private static func fitsTheGrid(_ f: GridFrame) -> Bool {
        f.col >= 0 && f.row >= 0 && f.cols > 0 && f.rows > 0
            && f.col + f.cols <= WindowGrid.columns && f.row + f.rows <= WindowGrid.rows
    }
}

// MARK: - The built-in cards

/// One zone on a palette card. `id` names the catalogue command it stands for,
/// so its label and footprint match the shortcut list; a custom layout's zones
/// have none.
struct PaletteZone: Equatable, Sendable {
    var id: SnapCommand.ID?
    var frame: GridFrame
}

/// The eight cards Luna ships. Between them they hold every grid size in the
/// catalogue, so anything a shortcut can do, a drag to the notch can too.
enum BuiltinCard: String, Codable, CaseIterable, Sendable {
    case halves, topBottom, quarters, thirds, twoThirdsLeft, twoThirdsRight, sidebars, screen

    var name: String {
        switch self {
        case .halves:         "Left & Right"
        case .topBottom:      "Top & Bottom"
        case .quarters:       "Quarters"
        case .thirds:         "Thirds"
        case .twoThirdsLeft:  "Two Thirds Left"
        case .twoThirdsRight: "Two Thirds Right"
        case .sidebars:       "Center & Sidebars"
        case .screen:         "Screen"
        }
    }

    /// The commands the card offers, in drawing order. On the screen card,
    /// center comes after maximize so it is drawn on top and hit first.
    var commandIDs: [SnapCommand.ID] {
        switch self {
        case .halves:         [.left, .right]
        case .topBottom:      [.top, .bottom]
        case .quarters:       [.topLeft, .topRight, .bottomLeft, .bottomRight]
        case .thirds:         [.leftThird, .centerThird, .rightThird]
        case .twoThirdsLeft:  [.leftTwoThirds, .rightThird]
        case .twoThirdsRight: [.leftThird, .rightTwoThirds]
        case .sidebars:       [.leftSidebar, .wideCenter, .rightSidebar]
        case .screen:         [.maximize, .center]
        }
    }

    /// Each zone's frame is looked up in the catalogue rather than written out
    /// again, so a card and its shortcut cannot disagree about where a size is.
    var zones: [PaletteZone] {
        commandIDs.compactMap { id in
            SnapCommand.defaults.first { $0.id == id }.map { PaletteZone(id: id, frame: $0.target) }
        }
    }
}

// MARK: - The palette's eight slots

/// What a palette slot shows: one of Luna's cards or one of the user's layouts.
enum CardRef: Codable, Equatable, Hashable, Sendable {
    case builtin(BuiltinCard)
    case custom(UUID)
}

/// A card ready to draw: what it is, its name and its zones.
struct PaletteCard: Equatable, Sendable {
    var ref: CardRef
    var name: String
    var zones: [PaletteZone]
}

/// The palette's eight slots, in reading order (two rows of four).
struct PaletteSlots: Codable, Equatable, Sendable {
    static let count = 8

    var slots: [CardRef]

    static let `default` = PaletteSlots(slots: BuiltinCard.allCases.map(CardRef.builtin))

    /// The eight cards to draw. A slot missing from a short saved list shows
    /// the built-in that slot holds by default, and one whose custom layout
    /// is gone is refilled (`refill`), so the palette never has a hole in it,
    /// nor a card twice.
    func resolved(layouts: [SnapLayout]) -> [PaletteCard] {
        let refs = full
        let live = refs.map { ref -> SnapLayout? in
            guard case .custom(let id) = ref else { return nil }
            return layouts.first { $0.id == id }
        }
        var shown = Set(refs.compactMap { ref -> BuiltinCard? in
            if case .builtin(let card) = ref { card } else { nil }
        })
        return refs.indices.map { i in
            switch refs[i] {
            case .builtin(let card):
                return Self.card(card)
            case .custom:
                guard let layout = live[i] else {
                    let card = Self.refill(i, shown: shown)
                    shown.insert(card)
                    return Self.card(card)
                }
                return PaletteCard(ref: refs[i], name: layout.name,
                                   zones: layout.zones.map { PaletteZone(id: nil, frame: $0) })
            }
        }
    }

    /// What slot `index` shows once its card goes: the built-in it holds by
    /// default, unless another slot shows that one — then the first of
    /// Luna's cards no slot shows, so none is on the palette twice.
    private static func refill(_ index: Int, shown: Set<BuiltinCard>) -> BuiltinCard {
        let own = BuiltinCard.allCases[index]
        guard shown.contains(own) else { return own }
        return BuiltinCard.allCases.first { !shown.contains($0) } ?? own
    }

    /// All eight slots, a short saved list filled from the defaults: what
    /// a change in Settings starts from.
    private var full: [CardRef] {
        (0..<Self.count).map { i in i < slots.count ? slots[i] : .builtin(BuiltinCard.allCases[i]) }
    }

    /// The slot showing `ref`, if one does.
    func slot(of ref: CardRef) -> Int? {
        full.firstIndex(of: ref)
    }

    /// The slots with `ref` in slot `index`. A card another slot shows
    /// already changes places with the one there, so no card is on the
    /// palette twice and none Luna ships drops off it by being picked.
    func placing(_ ref: CardRef, at index: Int) -> PaletteSlots {
        guard (0..<Self.count).contains(index) else { return self }
        var next = full
        if let other = next.firstIndex(of: ref) { next[other] = next[index] }
        next[index] = ref
        return PaletteSlots(slots: next)
    }

    /// The slots with `ref` taken off: its slot shows what it holds by
    /// default, or the first card no slot shows (`refill`).
    func removing(_ ref: CardRef) -> PaletteSlots {
        var next = full
        for i in next.indices where next[i] == ref {
            let shown = Set(next.enumerated().compactMap { j, other -> BuiltinCard? in
                guard j != i, case .builtin(let card) = other else { return nil }
                return card
            })
            next[i] = .builtin(Self.refill(i, shown: shown))
        }
        return PaletteSlots(slots: next)
    }

    private static func card(_ card: BuiltinCard) -> PaletteCard {
        PaletteCard(ref: .builtin(card), name: card.name, zones: card.zones)
    }
}
