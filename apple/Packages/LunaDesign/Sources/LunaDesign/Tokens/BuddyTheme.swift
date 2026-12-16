import Foundation

/// The palette colour a buddy's theme grows from, and how much colour a
/// grey body is lifted to so it still reads as a hue.
public struct ThemeSeed: Sendable {
    public let key: String
    public var floor: Double = 0.08
    /// The theme's own colour, used until the user recolours `key`.
    public var color: String?
    /// The light accent is darkened until white text reads on it.
    public var whiteText = false
    /// How much of the hue the sidebar and the meter track take.
    public var surface: Double = 1
    public init(key: String, floor: Double = 0.08, color: String? = nil, whiteText: Bool = false, surface: Double = 1) {
        self.key = key; self.floor = floor; self.color = color; self.whiteText = whiteText; self.surface = surface
    }
}

/// The chosen buddy's theme: the colours of the Settings window, the Usage
/// charts and the island's accents, each for a light and a dark window.
///
/// Derived, never stored: one colour of the buddy's body (the user's
/// override when they have one) sets the hue, so a recoloured buddy brings a
/// recoloured theme. Ported from docs/design/themes/buddy-themes.html — change
/// both together; `BuddyThemeTests` pins the study's values.
public struct BuddyTheme: Equatable, Sendable {
    public struct Tokens: Equatable, Sendable {
        /// Toggles, selection, the prominent button, a chart's one series.
        public var accent: String
        /// Text on `accent`, whichever of white and near-black reads better.
        public var onAccent: String
        public var page: String
        public var sidebarTop: String
        public var sidebarBottom: String
        /// The unfilled part of a meter.
        public var track: String
        /// Five steps of the accent's hue, least to most emphasis.
        public var ramp: [String]
    }

    public var light: Tokens
    public var dark: Tokens
    /// The accent on the island, which is always dark.
    public var island: String { dark.accent }

    /// The island's card surface; its accent must read on it.
    public static let islandSurface = "#14161A"

    public static func make(seed: String, floor: Double, whiteText: Bool = false, surface: Double = 1) -> BuddyTheme {
        let s = OKLCH.oklch(hex: seed)
        let C = min(0.19, max(s.C, floor)), h = s.h
        func ok(_ L: Double, _ c: Double) -> String { OKLCH.hex(L: L, C: c, h: h) }

        let pageLight = ok(0.972, min(C * 0.06, 0.006))
        let pageDark = ok(0.215, min(C * 0.06, 0.006))

        // Light: darkened until it holds 3:1 on the page, as a control must,
        // and, where the buddy wants white on it, 4.5:1 under white.
        var lL = min(s.L, 0.66), light = ok(lL, C)
        while (OKLCH.contrast(light, pageLight) < 3 || (whiteText && OKLCH.contrast("#FFFFFF", light) < 4.5)) && lL > 0.25 {
            lL -= 0.005; light = ok(lL, C)
        }
        // Dark: lightened until it holds 4.5:1 on the page and the island, where it is also text.
        var dL = min(max(s.L, 0.70), 0.80), dark = ok(dL, C)
        while (OKLCH.contrast(dark, pageDark) < 4.5 || OKLCH.contrast(dark, islandSurface) < 4.5) && dL < 0.97 {
            dL += 0.005; dark = ok(dL, C)
        }

        func on(_ a: String) -> String { OKLCH.contrast("#FFFFFF", a) >= OKLCH.contrast("#111111", a) ? "#FFFFFF" : "#111111" }
        func ramp(_ Ls: [Double]) -> [String] { Ls.map { ok($0, C * (0.45 + 0.55 * (1 - abs($0 - 0.62) * 1.6))) } }

        return BuddyTheme(
            light: Tokens(accent: light, onAccent: on(light), page: pageLight,
                          sidebarTop: ok(0.952, min(C * 0.3, 0.04) * surface), sidebarBottom: ok(0.976, min(C * 0.15, 0.02) * surface),
                          track: ok(0.90, min(C * 0.4, 0.06) * surface), ramp: ramp([0.90, 0.80, 0.68, 0.55, 0.42])),
            dark: Tokens(accent: dark, onAccent: on(dark), page: pageDark,
                         sidebarTop: ok(0.29, min(C * 0.25, 0.03) * surface), sidebarBottom: ok(0.255, min(C * 0.15, 0.018) * surface),
                         track: ok(0.34, min(C * 0.5, 0.07) * surface), ramp: ramp([0.36, 0.48, 0.60, 0.73, 0.85])))
    }
}
