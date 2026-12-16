import Foundation
import LunaDesign

/// The buddies a user can pick for the island, in the order the roster
/// study shows them. The raw value is what is stored, so it never changes.
public enum BuddyID: String, CaseIterable, Codable, Sendable {
    case luna, chip, wisp, miso, sol, hoot, ember, sprout, pixel, kai, memo, bruk

    /// A stored value, including the robot's name before it was Chip.
    public init?(stored: String) {
        self.init(rawValue: stored == "buddy" ? "chip" : stored)
    }

    public var displayName: String {
        switch self {
        case .luna:   "Luna"
        case .chip:   "Chip"
        case .wisp:   "Wisp"
        case .miso:   "Miso"
        case .sol:    "Sol"
        case .hoot:   "Hoot"
        case .ember:  "Ember"
        case .sprout: "Sprout"
        case .pixel:  "Pixel"
        case .kai:    "Kai"
        case .memo:   "Memo"
        case .bruk:   "Bruk"
        }
    }

    public var kind: String {
        switch self {
        case .luna:   "Moon"
        case .chip:   "Robot"
        case .wisp:   "Ghost"
        case .miso:   "Cat"
        case .sol:    "Sun"
        case .hoot:   "Owl"
        case .ember:  "Flame"
        case .sprout: "Cactus"
        case .pixel:  "Terminal"
        case .kai:    "Guy"
        case .memo:   "Paperclip"
        case .bruk:   "Orc"
        }
    }
}

/// What shows a Claude Code session's state besides the buddy's own face
/// and motion.
public enum StateCue: String, CaseIterable, Codable, Sendable {
    /// The state colour as a soft corona behind the buddy (the original look).
    case glow
    /// A thin ring that follows the buddy's silhouette; its motion carries the state.
    case ring
    /// A small dot at the lower right with a symbol for the state.
    case pip
    /// Ring and pip together. The default.
    case ringPip
    /// The face and motion only.
    case none

    public var label: String {
        switch self {
        case .glow:    "Glow"
        case .ring:    "Ring"
        case .pip:     "Pip"
        case .ringPip: "Ring + pip"
        case .none:    "Face only"
        }
    }

    public var showsRing: Bool { self == .ring || self == .ringPip }
    public var showsPip: Bool  { self == .pip || self == .ringPip }
    public var showsGlow: Bool { self == .glow }
}

/// What the buddy shows: the focused session's state, or Luna's own.
public enum BotState: String, CaseIterable, Sendable {
    case idle
    /// Claude Code at work.
    case working, thinking, searching
    /// Claude Code waiting on the user.
    case approval, question
    /// A turn's end.
    case error, finished
    /// The plan's usage limit is reached.
    case ratelimit
    case sleeping
    case dizzy
}

// MARK: - Emotes

public enum BotEmote: String, CaseIterable, Sendable {
    // Shared: every buddy has these.
    case love, surprised, proud
    case wink, yawn, happy, annoyed
    case laugh, sad, confused, dance
    // Signature: each belongs to one buddy (see `BuddyDesign.signatureEmotes`).
    case spin, shine                 // Luna (Sol shines too)
    case beep, reboot                // Chip
    case boo, vanish                 // Wisp
    case purr, hiss                  // Miso
    case sunset                      // Sol
    case headturn, ruffle            // Hoot
    case flare, sputter              // Ember
    case bloom, grow                 // Sprout
    case type, crash                 // Pixel
    case glasses, wigflip            // Kai
    case tap, reshape                // Memo
    case flex                        // Bruk

    /// The emotes every buddy has.
    /// The emotes every buddy plays (an alias for `shared`).
    public static var everyBuddy: [BotEmote] { shared }
    public static let shared: [BotEmote] = [.love, .surprised, .proud, .wink, .yawn, .happy, .annoyed, .laugh, .sad, .confused, .dance]
    public var isShared: Bool { Self.shared.contains(self) }

    public var label: String {
        switch self {
        case .headturn: "head turn"
        case .wigflip:  "wig flip"
        case .glasses:  "fix glasses"
        case .reshape:  "bend into a ?"
        case .tap:      "tap the screen"
        case .flare:    "flare up"
        default:        rawValue
        }
    }
}

extension BotState {
    /// The state's own colour: glyphs, chips and the buddy's glow. The same
    /// for every buddy; the theme never replaces it. Written out so drawing
    /// never works it out; `StatePalette` is where the values come from.
    public var hex: String {
        switch self {
        case .working: StateInk.working
        case .thinking: StateInk.thinking
        case .searching: StateInk.searching
        case .approval: StateInk.approval
        case .question: StateInk.question
        case .error: StateInk.error
        case .finished: StateInk.finished
        case .ratelimit: StateInk.ratelimit
        case .dizzy: StateInk.dizzy
        case .idle, .sleeping: StateInk.idle
        }
    }
}
