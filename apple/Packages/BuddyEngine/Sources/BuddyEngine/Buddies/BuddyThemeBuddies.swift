import Foundation
import LunaDesign

extension BuddyTheme {
    /// `id`'s theme, with the user's colour `overrides` for it applied.
    @MainActor
    public static func of(_ id: BuddyID, overrides: [String: String]) -> BuddyTheme {
        let design = Buddies.design(id), seed = design.themeSeed
        let hex = overrides[seed.key] ?? seed.color ?? design.defaultPalette[seed.key] ?? "#808080"
        let key = "\(hex.uppercased())/\(seed.floor)/\(seed.whiteText)/\(seed.surface)"
        if let theme = made[key] { return theme }
        let theme = make(seed: hex, floor: seed.floor, whiteText: seed.whiteText, surface: seed.surface)
        if made.count >= 64 { made.removeAll() }   // a colour picker being dragged
        made[key] = theme
        return theme
    }

    /// Themes already derived, by seed and what the buddy asks of it: views read the theme once per colour
    /// they draw (the heatmap, once per cell), and the derivation is pure.
    @MainActor private static var made: [String: BuddyTheme] = [:]

    /// Where `id`'s theme comes from, for Settings → Buddy.
    @MainActor
    public static func caption(for id: BuddyID, overrides: [String: String]) -> String {
        let design = Buddies.design(id), seed = design.themeSeed
        let label = design.palette.first { $0.key == seed.key }?.label.lowercased() ?? "colours"
        let source = seed.color != nil && overrides[seed.key] == nil
            ? "\(id.displayName)'s own, until you recolour the \(label)."
            : "Taken from \(id.displayName)'s \(label)."
        return "\(source) Settings, the Usage charts and \(id.displayName)'s messages wear it."
    }
}
