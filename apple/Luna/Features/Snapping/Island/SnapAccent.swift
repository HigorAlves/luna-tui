import SwiftUI
import LunaDesign

/// Snapping's one highlight colour, decided here for every surface that
/// lights: the zone under the pointer and the grid's sweep, the focused card,
/// the display chip rested on, the ⇧ Grid pill, Fill the rest's check and
/// hovered chip, the rail's park ring, the notice's tile, and the footprint
/// on the real screen.
///
/// It is the buddy's own colour on the island (`BuddyTheme.island`), so a new
/// buddy, or one the user recolours, relights snapping. Not a meaning: state
/// colours and the question's cyan stay the same for every buddy, and so do a
/// desk thumbnail's eight app hues (`DeskThumbnail`), which are categorical.
/// Each surface keeps its own opacity of it; only the hue follows the buddy.
struct SnapAccent: Equatable, Sendable {
    /// The highlight: the theme's island accent, lightened until it holds
    /// 4.5:1 on the island's black, and so on any dark window.
    var hex: String
    /// Text on the highlight, where it fills a control (the lit Grid pill):
    /// the theme's on-accent for it.
    var onHex: String
    /// The footprint's outer rim on the real screen: the same hue darkened
    /// until it holds 3:1 on a light page (the theme's light accent). On a
    /// white window the island colour alone holds only 1.8–2.9:1, so a thin
    /// rim of this outlines it there; on a dark window the line itself reads.
    var rimHex: String

    nonisolated init(_ theme: BuddyTheme) {
        hex = theme.island
        onHex = theme.dark.onAccent
        rimHex = theme.light.accent
    }

    /// The chosen buddy's: read in a view's body, or when the footprint is
    /// shown, so a new buddy relights snapping.
    @MainActor static func of(_ state: IslandState) -> SnapAccent { SnapAccent(state.theme) }

    var color: Color { Color(hex: hex) }
    var onColor: Color { Color(hex: onHex) }

    /// `hex` as Core Animation draws it, at `alpha`.
    nonisolated static func cgColor(_ hex: String, alpha: CGFloat = 1) -> CGColor {
        let c = RGB(hex: hex)
        return CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: alpha)
    }
}
