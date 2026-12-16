import Foundation
import CoreGraphics

/// One of the two buddies, and everything that makes it look like itself.
///
/// This replaces the `isMini` boolean that used to be threaded through
/// `BotEngine`, which conflated two different questions: *which buddy is
/// this* and *is it drawn small*. They coincide today — Luna is always the big
/// one, Starfy always the small one — but they are no longer the same field.
///
/// - `luna`   — the moon in the island. Near-round, cratered, warm ivory, with
///              a corona tinted by the current state.
/// - `starfy` — the star on an integration pill, filled flat with the
///              service's brand colour. No craters, no corona: at 76pt both
///              turn to mud.
public struct BuddySkin: Sendable {

    /// A crater, in body-relative units: `x`/`y` are fractions of the body
    /// half-extents, `radius` a fraction of `R`, `depth` an opacity scale.
    struct Crater: Sendable {
        let x: CGFloat
        let y: CGFloat
        let radius: CGFloat
        let depth: CGFloat
    }

    enum Body: Sendable {
        /// Superellipse disc, optionally morphing to the mailbox rounded rect.
        case moon
        /// Rounded star — see `BuddyShape.roundStar`.
        case star
    }

    let name: String
    let body: Body

    // Silhouette. Half-extents are multiples of `R`.
    let halfWidth: CGFloat
    let halfHeight: CGFloat
    let centerOffsetY: CGFloat
    /// Superellipse degree, `.moon` only. Higher is boxier.
    public let degree: CGFloat
    public let segments: Int
    /// `.star` only: inner radius as a fraction of the outer, and how sharply
    /// the points taper. A high inner radius is what keeps a round core the
    /// face can sit on — a classic sharp star has nowhere to put eyes at 76pt.
    let innerRadius: CGFloat
    let points: Int
    let pointiness: CGFloat

    // Eyes, in the prototype's units.
    let eyeWidth: CGFloat
    let eyeHeight: CGFloat
    let eyeSpacing: CGFloat
    let eyePitch: CGFloat
    /// Eyes are drawn proportionally larger on the small buddy so they
    /// still read at pill size.
    let eyeScale: CGFloat
    /// Eye positions are pulled toward the middle on a star, so they sit on
    /// the core rather than drifting out onto a point.
    let eyeInset: CGFloat

    // Palette.
    let baseTop: CGColor
    let baseBottom: CGColor
    let ink: CGColor

    // Features.
    let craters: [Crater]
    let drawsCorona: Bool
    let drawsHands: Bool
    let blushFloor: CGFloat
    /// True for the buddy drawn at pill size. Drives behaviour — the
    /// periodic idle loop, breathing amplitude, whether sweat is emitted.
    let isCompact: Bool
}

extension BuddySkin {

    /// The moon. Lives in the island.
    public static let luna = BuddySkin(
        name: "Luna",
        body: .moon,
        halfWidth: 1.06,
        halfHeight: 0.96,
        centerOffsetY: 0,
        degree: 2.1,
        segments: 96,
        innerRadius: 0, points: 0, pointiness: 0,
        eyeWidth: 0.25, eyeHeight: 0.28, eyeSpacing: 0.35, eyePitch: -0.06,
        eyeScale: 1.0,
        eyeInset: 1.0,
        // Warm ivory on the lit side, cool grey in the shade. The old buddy
        // palette was cool all through (#EDEDEF → #C4C5CA), which is the main
        // reason it read as plastic rather than as a moon.
        baseTop:    CGColor(red: 1.000, green: 0.992, blue: 0.969, alpha: 1),  // #FFFDF7
        baseBottom: CGColor(red: 0.788, green: 0.765, blue: 0.737, alpha: 1),  // #C9C3BC
        ink:        CGColor(red: 0.141, green: 0.110, blue: 0.086, alpha: 1),  // #241C16
        craters: [
            Crater(x: -0.45, y: -0.46, radius: 0.19, depth: 0.13),
            Crater(x:  0.36, y: -0.54, radius: 0.12, depth: 0.10),
            Crater(x:  0.04, y:  0.62, radius: 0.15, depth: 0.11),
        ],
        drawsCorona: true,
        drawsHands: true,
        blushFloor: 0.22,
        isCompact: false
    )

    /// The star. One per integration pill, filled with the service's colour.
    static let starfy = BuddySkin(
        name: "Starfy",
        body: .star,
        halfWidth: 1.18,
        halfHeight: 1.18,
        centerOffsetY: 0,
        degree: 0,
        segments: 160,
        innerRadius: 0.62,
        points: 5,
        pointiness: 1.25,
        eyeWidth: 0.25, eyeHeight: 0.27, eyeSpacing: 0.30, eyePitch: -0.02,
        eyeScale: 1.9,
        eyeInset: 0.78,
        baseTop:    CGColor(red: 1.000, green: 0.953, blue: 0.839, alpha: 1),
        baseBottom: CGColor(red: 0.910, green: 0.788, blue: 0.478, alpha: 1),
        ink:        CGColor(red: 0.063, green: 0.075, blue: 0.102, alpha: 1),  // #10131A
        craters: [],
        drawsCorona: false,
        drawsHands: false,
        blushFloor: 0,
        isCompact: true
    )
}
