import Testing
import Foundation
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Pins the simulation's frame step to the engine's own clock.
///
/// The canvases used to derive `dt` from `TimelineView`'s `Date` while the
/// engine stamped `lastTime` with `CACurrentMediaTime()`. The two clocks have
/// different epochs — seconds since 2001 versus seconds since boot — so the
/// difference was hundreds of millions and every single frame clamped to the
/// maximum step. The buddy animated, but never in step with real time.
@MainActor
struct FrameClockTests {

    @Test func frameDeltaIsMeasuredOnTheEnginesOwnClock() {
        let engine = BotEngine()
        engine.update(dt: 0.016)   // stamps lastTime on the engine's clock

        let dt = engine.frameDelta(at: engine.lastTime + 0.016)

        #expect(abs(dt - 0.016) < 0.0001, "a 16 ms frame must step the sim by 16 ms, got \(dt)")
    }

    /// The trap, pinned: a wall-clock timestamp clamps every frame.
    @Test func aWallClockTimestampClampsEveryFrame() {
        let engine = BotEngine()
        engine.update(dt: 0.016)

        let wrong = engine.frameDelta(at: Date().timeIntervalSinceReferenceDate)

        #expect(wrong == BotEngine.maxFrameDelta,
                "wall-clock input must be recognisably wrong, not plausibly small")
    }

    @Test func frameDeltaIsClampedAndNeverNegative() {
        let engine = BotEngine()
        engine.update(dt: 0.016)

        #expect(engine.frameDelta(at: engine.lastTime + 10) == BotEngine.maxFrameDelta)
        #expect(engine.frameDelta(at: engine.lastTime - 1) == 0)
    }
}
