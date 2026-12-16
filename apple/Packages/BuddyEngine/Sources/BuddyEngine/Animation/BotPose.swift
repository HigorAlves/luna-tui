import CoreGraphics
import LunaDesign
import Foundation

// MARK: - Pose

/// The buddy's entire visible pose — every scalar the renderer reads. A value type
/// so `BotProp` can address its fields by key path, and so a pose can be handed
/// to a renderer without handing over the whole engine.
public struct BotPose: Equatable, Sendable {
    /// Where the eyes look on the sphere, and the roll of a spin.
    var yaw: CGFloat = 0, pitch: CGFloat = 0, roll: CGFloat = 0
    /// The body's lean, in radians.
    public var tilt: CGFloat = 0
    /// How open the eyes are: 1 open, 0 shut.
    var open: CGFloat = 1
    /// Squash and stretch, and the offsets of a hop or a shake, in body radii.
    var sx: CGFloat = 1, sy: CGFloat = 1, oy: CGFloat = 0, ox: CGFloat = 0
    /// How much of the state's colour the body takes.
    var tint: CGFloat = 0
    /// 0 the buddy itself, 1 the mailbox a dropped file goes into.
    public var morph: CGFloat = 0
    /// How far the hands are out, for a wave.
    var hands: CGFloat = 0
    var blush: CGFloat = 0
    /// The eyes' size, wider under a pointer.
    var es: CGFloat = 1
    /// The badge's size as it pops in and out.
    var badgeS: CGFloat = 0
}

// MARK: - Animatable property

/// Every scalar the tween system can drive. The `keyPath` switch is exhaustive
/// with no `default`, so adding a case fails to compile until it is wired up —
/// which is the point: these used to be raw strings, where a typo was a silent
/// no-op.
public enum BotProp: CaseIterable, Sendable {
    case yaw, pitch, roll, tilt, open, sx, sy, oy, ox
    case tint, morph, hands, blush, es, badgeS

    var keyPath: WritableKeyPath<BotPose, CGFloat> {
        switch self {
        case .yaw:    \.yaw
        case .pitch:  \.pitch
        case .roll:   \.roll
        case .tilt:   \.tilt
        case .open:   \.open
        case .sx:     \.sx
        case .sy:     \.sy
        case .oy:     \.oy
        case .ox:     \.ox
        case .tint:   \.tint
        case .morph:  \.morph
        case .hands:  \.hands
        case .blush:  \.blush
        case .es:     \.es
        case .badgeS: \.badgeS
        }
    }
}

// MARK: - Tweens

/// One leg of a tween: to `target`, over `duration` milliseconds, on `ease`.
public struct TweenKey {
    let target: CGFloat
    let duration: CGFloat
    let ease: (CGFloat) -> CGFloat

    public init(target: CGFloat, duration: CGFloat, ease: @escaping (CGFloat) -> CGFloat) {
        self.target = target
        self.duration = duration
        self.ease = ease
    }
}

/// A property on its way through its legs. While it runs, the property is
/// locked: nothing else eases it.
public struct Tween {
    let property: BotProp
    var keys: [TweenKey]
    /// The leg running, where it started from, and when (`CACurrentMediaTime()`, ms).
    var keyIndex: Int = 0
    var from: CGFloat
    var startTime: Double
    var onComplete: (() -> Void)? = nil
}

// MARK: - Scheduled actions

/// A cancellation group for delayed engine actions. Cancelling a group drops
/// every pending action tagged with it, which replaces the `greetToken`-style
/// guard that each `asyncAfter` closure used to carry.
public enum ActionGroup: Sendable {
    case greet
    case gulp
    case badge
    /// A preview's next glance (`BuddyPreviewView`).
    case glance
}

// MARK: - Particle

/// Something the buddy gives off — a heart, a star, a drop of sweat, a "z" —
/// in body units (×1.3 R) from its centre, on its way and fading.
public struct Particle: Sendable {
    public enum ParticleType: CaseIterable, Sendable {
        case heart, star, spark, sweat, z
        // badges and tags: "!", "?", a little speech tag, a note
        case bang, q, txt, note
        case tear, vein, smoke, petal, ember, feather, zap
    }
    var type: ParticleType
    var x, y, vx, vy: CGFloat
    /// Seconds since it appeared; below zero it has not yet.
    var age: Double
    var life: Double
    var rot: CGFloat
    public var size: CGFloat
    /// Pulls the particle down over its life (a falling tear, a feather).
    var grav: CGFloat = 0
    /// What a `.txt` tag says.
    var text: String? = nil
}

// MARK: - The eyes and the badge

public enum EyeShape: String, Sendable {
    case pill, wide, dot, line, flat, happy, closed, spiral, heart, star, tired, wink, cup
    /// A contented upward arc, thicker than closed — the file drop's chewing look.
    case content
}

/// The small mark beside the buddy, in its state's colour: the Glow cue's.
enum BadgeType {
    /// Three dots: working on it.
    case dots(CGColor)
    /// Waiting on the user: an approval, a question.
    case bang(CGColor)
    case question(CGColor)
    /// A finished turn, an error, a limit.
    case dot(CGColor)

    public var color: CGColor {
        switch self {
        case let .dots(color), let .bang(color), let .question(color), let .dot(color): color
        }
    }

    /// Which badge this is, colour included: a new one is popped in only when it differs.
    public var key: String {
        let rgb = (color.components ?? []).prefix(3).map { String(Int($0 * 255)) }.joined(separator: ".")
        switch self {
        case .dots: return "dots-" + rgb
        case .bang: return "bang-" + rgb
        case .question: return "q-" + rgb
        case .dot: return "dot-" + rgb
        }
    }
}

// MARK: - The states

/// How the buddy shows one `BotState`: its colour and how much of it the
/// body takes, its eyes, its badge, its glow, and what it does on its own.
struct BotStateCfg {
    public let color: CGColor
    let tint: CGFloat
    let eye: EyeShape
    let badge: BadgeType?
    let glow: CGColor
    let glowOpacity: CGFloat
    let bounces, scans, breathes, zz, sweat: Bool
    /// Where it looks whatever the pointer does, partly.
    public let look: CGPoint?
    public let tilt: CGFloat

    /// What a state does by itself, besides its look.
    enum Habit { case bounces, scans, breathes, snoozes, sweats }

    /// The badge takes the state's own colour, and so does the glow unless
    /// `glowColor` says otherwise.
    init(_ state: BotState, tint: CGFloat, eye: EyeShape,
         badge: ((CGColor) -> BadgeType)?, glow: CGFloat, glowColor: CGColor? = nil,
         habits: Set<Habit> = [], look: CGPoint? = nil, tilt: CGFloat = 0) {
        let rgb = RGB(hex: state.hex)
        color = CGColor(red: rgb.r, green: rgb.g, blue: rgb.b, alpha: 1)
        self.tint = tint
        self.eye = eye
        self.badge = badge?(color)
        self.glow = glowColor ?? color
        glowOpacity = glow
        bounces = habits.contains(.bounces)
        scans = habits.contains(.scans)
        breathes = habits.contains(.breathes)
        zz = habits.contains(.snoozes)
        sweat = habits.contains(.sweats)
        self.look = look
        self.tilt = tilt
    }
}

/// Every state's look. `BotEngine` reads one whenever its state changes.
let BotStates: [BotState: BotStateCfg] = [
    .idle: BotStateCfg(.idle, tint: 0, eye: .pill, badge: nil, glow: 0.25,
                       glowColor: CGColor(red: 1, green: 1, blue: 1, alpha: 0.35)),
    .working: BotStateCfg(.working, tint: 0.72, eye: .pill, badge: BadgeType.dots, glow: 0.55),
    // Thinking looks up and away.
    .thinking: BotStateCfg(.thinking, tint: 0.72, eye: .pill, badge: BadgeType.dots, glow: 0.5,
                           look: CGPoint(x: 0.55, y: 0.55)),
    .searching: BotStateCfg(.searching, tint: 0.72, eye: .pill, badge: BadgeType.dots, glow: 0.55,
                            habits: [.scans]),
    .approval: BotStateCfg(.approval, tint: 0.78, eye: .wide, badge: BadgeType.bang, glow: 0.6,
                           habits: [.bounces]),
    // A question tilts the head.
    .question: BotStateCfg(.question, tint: 0.75, eye: .pill, badge: BadgeType.question, glow: 0.55,
                           tilt: 0.17),
    .error: BotStateCfg(.error, tint: 0.78, eye: .flat, badge: BadgeType.dot, glow: 0.55),
    .finished: BotStateCfg(.finished, tint: 0.35, eye: .happy, badge: BadgeType.dot, glow: 0.5),
    .ratelimit: BotStateCfg(.ratelimit, tint: 0.72, eye: .tired, badge: BadgeType.dot, glow: 0.45,
                            habits: [.sweats]),
    .sleeping: BotStateCfg(.sleeping, tint: 0.32, eye: .closed, badge: nil, glow: 0.2,
                           habits: [.breathes, .snoozes]),
    .dizzy: BotStateCfg(.dizzy, tint: 0.7, eye: .spiral, badge: nil, glow: 0.55),
]
