import Foundation

/// What a point on the palette, or the keyboard's focus, resolves to.
///
/// One answer for the pointer and the keys, so a drop and a ⏎ on the same
/// zone do the same thing: `SnapPaletteGeometry.target(at:…)` gives it for a
/// point, `SnapKeys` for a key.
enum SnapTarget: Equatable, Sendable {
    /// A zone on one of the eight cards: the card's slot, the catalogue
    /// command it stands for (nil for a zone of the user's own layout), and
    /// its frame on the 24 × 12 grid.
    case zone(card: Int, id: SnapCommand.ID?, frame: GridFrame)
    /// A cell of the ⇧ grid, 12 × 6, each cell two of the 24 × 12 grid's
    /// columns and rows. A selection is two cells: `SnapPaletteGeometry.gridFrame`.
    case grid(col: Int, row: Int)
    /// A display chip in the header, by index in `DisplayOrder`.
    case display(Int)
    /// The buddy on the rail: the window is parked in the notch.
    case park
}

/// A cell of the palette's 12 × 6 grid.
struct GridCell: Equatable, Hashable, Sendable {
    var col: Int
    var row: Int
}
