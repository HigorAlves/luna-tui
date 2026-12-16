import Testing
import Foundation
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Pins state entry behaviour and the transient emote overlay.
@MainActor
struct StateTests {

    @Test func setStateAdoptsTheStatesConfig() {
        let engine = BotEngine()
        engine.setState(.working)
        #expect(engine.state == .working)
        #expect(engine.cfg.eye == BotStates[.working]!.eye)
        #expect(engine.cfg.tint == BotStates[.working]!.tint)
    }

    @Test func setStateIsANoOpForTheSameStateUnlessForced() {
        let engine = BotEngine()
        engine.setState(.error)                 // schedules an ox shake tween
        engine.tweens.removeAll()
        engine.locks.removeAll()

        engine.setState(.error)                 // same state: must do nothing
        #expect(engine.tweens[.ox] == nil)

        engine.setState(.error, force: true)    // forced: re-runs the entry animation
        #expect(engine.tweens[.ox] != nil)
    }

    @Test func errorShakesHorizontallyAndReturnsToCentre() {
        let engine = BotEngine()
        engine.setState(.error)
        let shake = engine.tweens[.ox]
        #expect(shake != nil)
        #expect(shake?.keys.count == 4, "four-step shake")
        #expect(shake?.keys.last?.target == 0, "must end centred")
    }

    @Test func approvalBouncesUpAndSettlesBack() {
        let engine = BotEngine()
        engine.setState(.approval)
        let bounce = engine.tweens[.oy]
        #expect(bounce?.keys.first?.target == -0.14, "up first (negative y is up)")
        #expect(bounce?.keys.last?.target == 0, "settles back")
    }

    @Test func behaviourFlagsMatchTheDesignTable() {
        // These flags are what the update loop reads; they are the buddy's
        // personality per state.
        #expect(BotStates[.approval]!.bounces)
        #expect(BotStates[.searching]!.scans)
        #expect(BotStates[.sleeping]!.breathes)
        #expect(BotStates[.sleeping]!.zz)
        #expect(BotStates[.ratelimit]!.sweat)
        #expect(BotStates[.idle]!.bounces == false)
        #expect(BotStates[.idle]!.tint == 0, "idle is untinted")
    }

    @Test func eyeShapesPerStateArePinned() {
        #expect(BotStates[.idle]!.eye      == .pill)
        #expect(BotStates[.approval]!.eye  == .wide)
        #expect(BotStates[.finished]!.eye  == .happy)
        #expect(BotStates[.error]!.eye     == .flat)
        #expect(BotStates[.dizzy]!.eye     == .spiral)
        #expect(BotStates[.sleeping]!.eye  == .closed)
        #expect(BotStates[.ratelimit]!.eye == .tired)
    }

    @Test func everyEmoteOverridesTheEyesWithAnExpiry() {
        // The shared emotes; a signature emote's eyes come from its buddy.
        let expected: [BotEmote: EyeShape] = [
            .love: .heart, .surprised: .dot, .proud: .star,
            .wink: .wink, .yawn: .tired, .happy: .happy, .annoyed: .line,
            .laugh: .happy, .sad: .tired, .confused: .dot, .dance: .happy,
        ]
        for emote in BotEmote.shared {
            let engine = BotEngine()
            engine.triggerEmote(emote, duration: 1.0, silent: true)
            #expect(engine.eyeOverride == expected[emote], "wrong eye for \(emote)")
            #expect(engine.eyeOverrideUntil > CACurrentMediaTime(), "\(emote) must expire")
        }
        #expect(expected.count == BotEmote.shared.count, "a shared emote is unmapped")
    }

    @Test func expiredEmoteFallsBackToThePermanentEye() {
        let engine = BotEngine()
        engine.permanentEye = .wide
        engine.triggerEmote(.love, duration: 1.0, silent: true)
        #expect(engine.eyeOverride == .heart)

        engine.eyeOverrideUntil = CACurrentMediaTime() - 1   // force expiry
        engine.update(dt: 0.016)

        #expect(engine.eyeOverride == .wide, "must restore the permanent eye")
        #expect(engine.eyeOverrideUntil == .greatestFiniteMagnitude)
    }

    @Test func expiredEmoteWithNoPermanentEyeClearsTheOverride() {
        let engine = BotEngine()
        engine.triggerEmote(.proud, duration: 1.0, silent: true)
        engine.eyeOverrideUntil = CACurrentMediaTime() - 1
        engine.update(dt: 0.016)
        #expect(engine.eyeOverride == nil)
    }

    @Test func loveBlushesAndEmitsHearts() {
        let engine = BotEngine()
        engine.triggerEmote(.love, duration: 1.8, silent: true)
        #expect(engine.tweens[.blush] != nil)
        #expect(engine.particles.filter { $0.type == .heart }.count == 4)
    }

    @Test func proudEmitsStarsAndTilts() {
        let engine = BotEngine()
        engine.triggerEmote(.proud, duration: 1.8, silent: true)
        #expect(engine.particles.filter { $0.type == .star }.count == 5)
        #expect(engine.tweens[.tilt]?.keys.last?.target == 0, "tilt returns level")
    }
}
