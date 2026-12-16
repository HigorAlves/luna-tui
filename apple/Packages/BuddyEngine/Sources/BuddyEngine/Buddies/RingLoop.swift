import SwiftUI
import LunaDesign

/// The state ring as a loop for someone else to turn.
///
/// An arc going round a fixed band is a rotation, and a canvas that redraws to
/// rotate something costs a frame every refresh — 20 % of a core for as long
/// as a session works. Core Animation rotates in the window server for
/// nothing. So for the two motions that are plain rotations the engine leaves
/// the ring out of its picture and hands its host this instead: the band, to
/// mask with, and which pattern turns inside it (`RingLoopView`).
public struct RingLoop: Equatable, Sendable {
    /// An arc spinning (working) or two orbiting (thinking).
    public enum Kind: Equatable, Sendable { case spin, orbit }

    public var kind: Kind
    public var color: RGB
    /// The buddy's outline in its own coordinates, and how those sit in the
    /// canvas: the band is drawn round it exactly as the canvas draws it.
    public var silhouette: Path
    public var center: CGPoint
    public var tilt: CGFloat
    public var scale: CGSize
    public var gap: CGFloat
    public var width: CGFloat
    /// The ring fades as the buddy morphs into the mailbox.
    public var opacity: CGFloat
}

extension StateCueRenderer {
    /// The ring's track, behind its arcs, as a share of the state colour.
    static let trackAlpha: CGFloat = 0.22

    /// The loop a state's ring is, if its motion is a rotation of a fixed
    /// pattern. A sweep reverses, a pulse changes width, a dashed ring is
    /// still: those stay the canvas's.
    static func loop(for state: BotState) -> RingLoop.Kind? {
        switch ring(for: state) {
        case .spin: .spin
        case .orbit: .orbit
        default: nil
        }
    }

    /// How fast the pattern goes round, as `drawRing` turns it.
    public static func turnsPerSecond(_ kind: RingLoop.Kind) -> Double {
        switch kind {
        case .spin: 0.55
        case .orbit: 0.16
        }
    }

    /// The pattern at rest: stops round the ring from twelve o'clock,
    /// clockwise, each a share of the state colour.
    public static func pattern(_ kind: RingLoop.Kind) -> [(location: CGFloat, alpha: CGFloat)] {
        let arcs: [(CGFloat, CGFloat)] = kind == .spin ? [(0, 0.28)] : [(0, 0.12), (0.5, 0.12)]
        var stops: [(location: CGFloat, alpha: CGFloat)] = []
        for (start, length) in arcs {
            stops += [(start, 1), (start + length, 1), (start + length, trackAlpha)]
            stops.append((arcs.first { $0.0 > start }?.0 ?? 1, trackAlpha))
        }
        return stops
    }
}
