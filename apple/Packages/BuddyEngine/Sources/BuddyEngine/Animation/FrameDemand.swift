import Foundation

/// How often the buddy's picture needs redrawing.
///
/// A frame costs the same whatever is in it — the pass through SwiftUI, the
/// rasteriser and the compositor, about 2.5 ms of CPU — so a canvas that
/// commits one every refresh for a buddy that is standing still spends 13 % of
/// a core on nothing. `BotEngine` works this out after every step, and the
/// canvas asks its timeline for no more than it says.
public enum FrameDemand: Equatable, Sendable {
    /// Something is moving: a frame every display refresh.
    case display
    /// Only slow drift — a float, a rippling hem. One frame every `interval`
    /// seconds shows the same motion, each step being a fraction of a pixel.
    case ambient(interval: Double)
    /// Nothing changes until `until`, on the engine's clock, unless the
    /// engine is told something first.
    case rest(until: Double)

    /// The slowest and fastest an ambient beat runs. Past the fastest it is
    /// simply every frame.
    static let ambientRates: ClosedRange<Double> = 10...30

    /// The demand of a picture whose only motion needs `rate` frames a second.
    static func drifting(at rate: Double) -> FrameDemand {
        rate > ambientRates.upperBound ? .display : .ambient(interval: 1 / max(ambientRates.lowerBound, rate))
    }
}
