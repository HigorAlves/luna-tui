import SwiftUI
import LunaDesign

/// The island's inks on its black (docs/design/island/island-redesign.html,
/// "Components"): text at 100, 75 and 55 % white, the state colours kept for
/// their meaning and lightened for text, the buddy's theme for the chosen tab,
/// the primary button and the buddy's own voice only.
public enum NotchInk {
    /// The island's white, its 75 % and its 55 %.
    public static let primary = Color(hex: "#F3F7FC")
    public static let secondary = Color.white.opacity(0.75)
    public static let tertiary = Color.white.opacity(0.55)
    /// A quiet fill on black: a chip at rest, a secondary capsule.
    public static let fill = Color.white.opacity(0.10)
    public static let faintFill = Color.white.opacity(0.06)

    /// A state colour lightened to read as text on black, as the window's
    /// `StatusPill` does on a dark page: "#D69715" → amber text.
    public nonisolated static func textHex(_ hex: String) -> String {
        RGB(hex: hex).mix(.white, 0.35).hex
    }

    public static func text(_ hex: String) -> Color { Color(hex: textHex(hex)) }

    /// The buddy's island colour. Read inside a body, so a new buddy redraws.
    @MainActor public static var theme: Color { Color(hex: LunaThemeSource.current.island) }
    /// Text on the theme colour: near-black on every buddy's island accent.
    public static let onTheme = Color(hex: "#111111")

    // The meanings, as the boards draw them.
    public static let needsYou = StateInk.approval
    public static let working = StateInk.working
    public static let done = StateInk.finished
    public static let alarm = StateInk.error
    /// Focus is the island's red: work.
    public static let focus = StateInk.error
    /// Blue means calendar.
    public static let calendar = "#3B82F6"
}
