import SwiftUI
import LunaDesign

/// One colour a buddy can be repainted with in Settings.
public struct PaletteEntry: Sendable {
    public let key: String
    public let label: String
    public let hex: String
}

/// Where the eyes sit and how big they are, in the engine's units.
struct EyeMetrics: Sendable {
    public var width: CGFloat = 0.25
    var height: CGFloat = 0.28
    var spacing: CGFloat = 0.35
    var pitch: CGFloat = 0
}

/// A buddy's own take on an emote: a different eye, a different length,
/// and motion added to — or instead of — the shared motion.
struct EmoteTake {
    /// `.some(nil)` keeps the state's eyes; `nil` uses the shared emote's.
    var eye: EyeShape?? = nil
    var duration: Double? = nil
    var replacesShared = false
    var motion: (@MainActor (BotEngine, Double) -> Void)? = nil
}

/// A buddy: how its body is shaped, how it is painted, and how it emotes.
/// The study (docs/design/animations/buddies.js) is the source of truth for
/// every value here.
@MainActor
protocol BuddyDesign {
    var id: BuddyID { get }
    /// Its colours, in the order Settings shows them; `ink` is the eyes.
    var palette: [PaletteEntry] { get }
    /// The palette colour its theme is derived from (`BuddyTheme`). No
    /// default: each buddy picks the colour that is most itself.
    var themeSeed: ThemeSeed { get }
    var eyes: EyeMetrics { get }
    /// Vertical offset of the body in the canvas, a fraction of R.
    var centerOffsetY: CGFloat { get }
    /// How much of a frame the buddy fills: the greeting sizes R as
    /// half-height / fit, so a wide or tall buddy sits in the same box.
    var fit: CGFloat { get }
    /// Only Luna has hands for the greeting.
    var drawsHands: Bool { get }
    /// Signature emotes: only this buddy does them.
    var signatureEmotes: [BotEmote] { get }

    /// A gentle float for buddies that hover (Wisp), a fraction of R.
    func bob(time: CGFloat) -> CGFloat
    /// Frames a second the buddy's own idle motion needs at radius `R` — the
    /// hem that never stops, a flame — and 0 for a buddy that holds still when
    /// nothing is asked of it. `BotEngine` rests or slows its frames by this,
    /// so a painter that reads `time` outside an emote must answer here.
    func restRate(R: CGFloat, tint: CGFloat) -> Double
    /// The body outline, morphed towards the mailbox by `morph`.
    func shape(R: CGFloat, morph: CGFloat, time: CGFloat, yaw: CGFloat, wave: Wave?, emote: EmoteProgress?, memory: BuddyMemory) -> BuddyGeometry
    func paint(_ ctx: GraphicsContext, _ f: BuddyFrame)
    /// Everything the state ring goes around — the body and its parts.
    func silhouette(_ f: BuddyFrame) -> Path
    /// This buddy's take on `emote`, if it has one.
    func take(_ emote: BotEmote) -> EmoteTake?
}

extension BuddyDesign {
    var centerOffsetY: CGFloat { 0 }
    var fit: CGFloat { 1 }
    var drawsHands: Bool { false }
    var signatureEmotes: [BotEmote] { [] }
    func bob(time: CGFloat) -> CGFloat { 0 }
    func restRate(R: CGFloat, tint: CGFloat) -> Double { 0 }
    func silhouette(_ f: BuddyFrame) -> Path { f.path }
    func take(_ emote: BotEmote) -> EmoteTake? { nil }

    var defaultPalette: [String: String] { Dictionary(uniqueKeysWithValues: palette.map { ($0.key, $0.hex) }) }

    /// A superellipse disc, the shape most buddies are built on.
    func disc(R: CGFloat, morph: CGFloat, hw: CGFloat, hh: CGFloat, degree: CGFloat) -> BuddyGeometry {
        let pts = BuddyShape.superellipse(halfWidth: R * hw, halfHeight: R * hh, degree: degree, segments: 96)
        return BuddyGeometry(points: BuddyShape.morph(pts, morph: morph, R: R), rx: R * hw, ry: R * hh)
    }
}

/// Every buddy, by id.
@MainActor
public enum Buddies: Sendable {
    static func design(_ id: BuddyID) -> any BuddyDesign {
        designOf(id)
    }
    /// A buddy's colours, in the order Settings shows them.
    public static func palette(_ id: BuddyID) -> [PaletteEntry] { design(id).palette }
    /// The emotes only this buddy has.
    public static func signatureEmotes(_ id: BuddyID) -> [BotEmote] { Array(design(id).signatureEmotes) }
    private static func designOf(_ id: BuddyID) -> any BuddyDesign {
        switch id {
        case .luna:   LunaBuddy()
        case .chip:  ChipBuddy()
        case .wisp:   WispBuddy()
        case .miso:   MisoBuddy()
        case .sol:    SolBuddy()
        case .hoot:   HootBuddy()
        case .ember:  EmberBuddy()
        case .sprout: SproutBuddy()
        case .pixel:  PixelBuddy()
        case .kai:    KaiBuddy()
        case .memo:   MemoBuddy()
        case .bruk:   BrukBuddy()
        }
    }
}
