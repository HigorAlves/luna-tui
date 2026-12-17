import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Pins the keyframe tween driver: values land exactly on targets, keyframes run
/// in order, completion fires once, and the lock is released afterwards.
@MainActor
struct TweenTests {

    /// Tween progress is derived from the wall clock, not from the `dt` argument,
    /// so these tests sleep for real and then step the engine once.
    private func step(_ engine: BotEngine, afterMs ms: UInt64) async throws {
        try await Task.sleep(nanoseconds: ms * 1_000_000)
        engine.update(dt: Double(ms) / 1000)
    }

    @Test func tweenLandsExactlyOnTarget() async throws {
        let engine = BotEngine()
        // `blush` is driven only by tweens — no smoothing competes for it.
        engine.anim(.blush, keys: [TweenKey(target: 0.75, duration: 40, ease: Ease.lin)])

        #expect(engine.locks.contains(.blush), "anim must lock the property")

        try await step(engine, afterMs: 90)

        #expect(engine.blush == 0.75, "tween must settle on the exact target")
        #expect(engine.tweens[.blush] == nil, "finished tween must be removed")
        #expect(!engine.locks.contains(.blush), "lock must be released")
    }

    /// `oy` is both tweened and exponentially smoothed toward the bounce value,
    /// and update() releases the lock and runs the smoothing in the SAME pass —
    /// so a tween ending away from the bounce value is pulled off its final
    /// keyframe in the very frame it completes. Pinned because it is real
    /// current behaviour, not because it is desirable.
    @Test func smoothedPropertyIsRelaxedInTheFrameItsTweenCompletes() async throws {
        let engine = BotEngine()
        #expect(engine.cfg.bounces == false, "idle does not bounce, so the target is 0")
        engine.anim(.oy, keys: [TweenKey(target: -0.5, duration: 40, ease: Ease.lin)])

        try await step(engine, afterMs: 90)

        #expect(engine.tweens[.oy] == nil, "tween completed")
        #expect(engine.oy > -0.5, "already relaxed toward the bounce value")
        #expect(engine.oy < 0, "but not all the way")
    }

    @Test func keyframesRunInOrder() async throws {
        let engine = BotEngine()
        engine.anim(.ox, keys: [
            TweenKey(target: 1.0, duration: 40, ease: Ease.lin),
            TweenKey(target: 0.0, duration: 40, ease: Ease.lin),
        ])

        try await step(engine, afterMs: 60)
        #expect(engine.ox == 1.0, "first keyframe target reached")
        #expect(engine.tweens[.ox] != nil, "second keyframe still pending")

        try await step(engine, afterMs: 60)
        #expect(engine.ox == 0.0, "second keyframe target reached")
        #expect(engine.tweens[.ox] == nil)
    }

    @Test func onCompleteFiresOnceAfterLastKeyframe() async throws {
        let engine = BotEngine()
        let calls = Counter()
        engine.anim(.hands, keys: [
            TweenKey(target: 1, duration: 30, ease: Ease.lin),
            TweenKey(target: 0, duration: 30, ease: Ease.lin),
        ], onComplete: { calls.bump() })

        try await step(engine, afterMs: 50)
        #expect(calls.value == 0, "must not fire between keyframes")

        try await step(engine, afterMs: 50)
        #expect(calls.value == 1, "fires exactly once at the end")

        engine.update(dt: 0.016)
        #expect(calls.value == 1, "must not fire again")
    }

    /// The engine has two ways to move a property — keyframe tweens and
    /// exponential smoothing toward a target — and `locks` is what stops them
    /// fighting. This is the engine's central invariant.
    @Test func lockStopsSmoothingFromFightingTheTween() async throws {
        let engine = BotEngine()
        // Hold yaw at 0 for a long time.
        engine.anim(.yaw, keys: [TweenKey(target: 0, duration: 5_000, ease: Ease.lin)])
        // Ask the smoother to pull yaw far away (lookX drives tgYaw = lookX * 0.62).
        engine.lookX = 1.0

        for _ in 0..<10 { engine.update(dt: 0.016) }

        #expect(engine.tgYaw > 0.5, "smoothing target really was moved")
        #expect(abs(engine.yaw) < 0.001, "locked property must ignore smoothing")
    }

    @Test func smoothingResumesOnceTheLockIsReleased() async throws {
        let engine = BotEngine()
        engine.anim(.yaw, keys: [TweenKey(target: 0, duration: 30, ease: Ease.lin)])
        engine.lookX = 1.0

        try await step(engine, afterMs: 50)
        #expect(!engine.locks.contains(.yaw))

        for _ in 0..<20 { engine.update(dt: 0.016) }
        #expect(engine.yaw > 0.1, "smoothing must take over after the tween ends")
    }

    /// Smoothing uses `1 - pow(k, dt)` so the result barely depends on how the
    /// frame time is chopped up. Pinned loosely: the discrete update is close,
    /// not exact.
    @Test func smoothingIsNearlyFrameRateIndependent() {
        let coarse = BotEngine()
        let fine   = BotEngine()
        coarse.lookX = 1.0
        fine.lookX   = 1.0

        coarse.update(dt: 0.1)
        for _ in 0..<10 { fine.update(dt: 0.01) }

        #expect(abs(coarse.yaw - fine.yaw) < 0.01,
                "coarse \(coarse.yaw) vs fine \(fine.yaw)")
    }

    @Test func easingsHitTheirEndpoints() {
        for ease in [Ease.lin, Ease.out, Ease.inOut, Ease.back] {
            #expect(abs(ease(0) - 0) < 1e-9)
            #expect(abs(ease(1) - 1) < 1e-9)
        }
        // `back` is the only one that overshoots on the way in.
        #expect(Ease.back(0.5) > 1.0 || Ease.back(0.9) > 1.0)
    }
}

/// Reference box so a `@Sendable` completion closure can record calls.
final class Counter: @unchecked Sendable {
    private(set) var value = 0
    func bump() { value += 1 }
}
