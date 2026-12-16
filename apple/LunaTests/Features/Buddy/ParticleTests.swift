import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Pins particle emission, ageing and the mouth-slot spring.
@MainActor
struct ParticleTests {

    @Test func emitAddsTheRequestedCount() {
        let engine = BotEngine()
        engine.emit(.spark, count: 5)
        #expect(engine.particles.count == 5)
        #expect(engine.particles.allSatisfy { $0.type == .spark })
    }

    /// Particles are staggered by a negative starting age so a burst fans out
    /// instead of appearing as one clump.
    @Test func burstIsStaggeredInTime() {
        let engine = BotEngine()
        engine.emit(.heart, count: 4)
        let ages = engine.particles.map(\.age)
        for (i, age) in ages.enumerated() {
            #expect(abs(age - -Double(i) * 0.18) < 1e-9, "particle \(i) age \(age)")
        }
        #expect(engine.particles.allSatisfy { $0.vy < 0 }, "particles drift upward")
    }

    @Test func particlesAgeAndAreRemovedWhenTheirLifeEnds() {
        let engine = BotEngine()
        engine.emit(.star, count: 1)
        let life = engine.particles[0].life

        engine.update(dt: 0.1)
        #expect(abs(engine.particles[0].age - 0.1) < 1e-9)

        engine.update(dt: life)
        #expect(engine.particles.isEmpty, "expired particle must be dropped")
    }

    @Test func slotSpringConvergesOnItsTarget() {
        let engine = BotEngine()
        engine.slotHTarget = 0.20

        for _ in 0..<200 { engine.update(dt: 1.0 / 120) }

        #expect(abs(engine.slotH - 0.20) < 0.005, "settled at \(engine.slotH)")
        #expect(abs(engine.slotHVel) < 0.05, "and at rest")
    }

    /// zeta = 0.6 is underdamped on purpose: the slot overshoots so the mouth
    /// clacks open rather than easing.
    @Test func slotSpringOvershootsBecauseItIsUnderdamped() {
        let engine = BotEngine()
        engine.slotHTarget = 0.20

        var peak: CGFloat = 0
        for _ in 0..<200 {
            engine.update(dt: 1.0 / 120)
            peak = max(peak, engine.slotH)
        }
        #expect(peak > 0.20, "must overshoot, peaked at \(peak)")
        #expect(peak < 0.30, "but not wildly, peaked at \(peak)")
    }

    @Test func slotHeightNeverGoesNegative() {
        let engine = BotEngine()
        engine.slotH = 0.20
        engine.slotHTarget = 0            // slam shut
        for _ in 0..<400 {
            engine.update(dt: 1.0 / 120)
            #expect(engine.slotH >= 0, "slot height went negative")
        }
    }
}
