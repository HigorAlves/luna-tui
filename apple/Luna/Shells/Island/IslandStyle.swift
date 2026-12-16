import Foundation
import LunaDesign
import BuddyEngine

/// How the state colours are made (docs/design/themes/state-palette.html): one
/// lightness and one chroma for all of them, a hue each, so none shouts over
/// another and each reads at 7.8:1 or more on the island's black. The greys
/// share the lightness with almost no chroma. `StatePaletteTests` checks that
/// `BotState.hex` is what this gives.
enum StatePalette {
    static let lightness = 0.72
    static let chroma = 0.165
    static let greyChroma = 0.012

    /// Each state's hue in degrees, or nil for the greys (hue 255, the
    /// island's cool neutral).
    static func hue(_ state: BotState) -> Double? {
        switch state {
        case .working: 248
        case .thinking: 302
        case .searching: 276
        case .approval: 78
        case .question: 208
        case .error: 24
        case .finished: 158
        case .ratelimit: 52
        case .dizzy: 350
        case .idle, .sleeping: nil
        }
    }

    /// The island's neutrals (ink, wells, cards, text) take the greys' hue
    /// with a whisper of chroma and differ only in lightness.
    static let neutralChroma = 0.008

    static func neutral(_ lightness: Double) -> String {
        OKLCH.hex(L: lightness, C: neutralChroma, h: 255)
    }

    static func derive(_ state: BotState) -> String {
        guard let h = hue(state) else { return OKLCH.hex(L: lightness, C: greyChroma, h: 255) }
        return OKLCH.hex(L: lightness, C: chroma, h: h)
    }
}
