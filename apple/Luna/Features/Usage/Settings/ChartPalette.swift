import SwiftUI
import LunaDesign
import AppKit

/// Chart colors for the settings window, each stepped separately for light
/// and dark rather than flipped. The categorical slots are a validated
/// colorblind-safe set; they are assigned in this fixed order, never cycled,
/// and are the same for every buddy. The single-hue colours — the accent, a
/// meter's track, the heatmap ramp — are the chosen buddy's (`BuddyTheme`).
@MainActor
enum ChartPalette {
    /// Categorical slots: blue, orange, aqua, yellow.
    static let series: [Color] = [
        dynamic(light: "#2a78d6", dark: "#3987e5"),
        dynamic(light: "#eb6834", dark: "#d95926"),
        dynamic(light: "#1baf7a", dark: "#199e70"),
        dynamic(light: "#eda100", dark: "#c98500"),
    ]
    /// The de-emphasis gray: "Other", context, the rest.
    static let other = dynamic(light: "#b4b2ab", dark: "#5c5a55")
    /// One hue for a single series or a magnitude: the buddy's accent.
    static var accent: Color { dynamic(light: theme.light.accent, dark: theme.dark.accent) }
    /// The unfilled part of a meter: a quiet step of the accent's own hue.
    static var track: Color { dynamic(light: theme.light.track, dark: theme.dark.track) }
    /// A cell with nothing in it.
    static let empty = dynamic(light: "#efeeea", dark: "#33322f")
    /// Sequential in the accent's hue, light to dark (dark mode: dim to bright).
    static var ramp: [Color] { zip(theme.light.ramp, theme.dark.ramp).map { dynamic(light: $0.0, dark: $0.1) } }

    // Status: reserved, never a series color, always shipped with a label.
    static let good     = Color(hex: "#0ca30c")
    static let warning  = Color(hex: "#fab219")
    static let critical = Color(hex: "#d03b3b")

    /// Read inside a view's body, so a new buddy redraws the charts.
    private static var theme: BuddyTheme { LunaThemeSource.current }

    private static func dynamic(light: String, dark: String) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(Color(hex: hex))
        })
    }
}
