import Testing
import Foundation
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `BuddyController` replaced a NotificationCenter command channel. These pin
/// what the notifications could not give us: a command that actually reaches
/// the engine, synchronously, with no mounted view required.
@MainActor
struct BuddyControllerTests {

    @Test func emoteReachesTheEngine() {
        let buddy = BuddyController()
        buddy.emote(.proud, silent: true)
        #expect(buddy.engine.eyeOverride == .star)
        #expect(buddy.engine.particles.filter { $0.type == .star }.count == 5)
    }

    @Test func blinkClosesAndReopensTheEyes() {
        let buddy = BuddyController()
        buddy.blink()
        let tween = buddy.engine.tweens[.open]
        #expect(tween?.keys.first?.target == 0.06, "shuts almost fully")
        #expect(tween?.keys.last?.target == 1, "and reopens")
    }

    @Test func morphUsesADifferentDurationOpeningAndClosing() {
        let opening = BuddyController()
        opening.morph(to: 1)
        #expect(opening.engine.tweens[.morph]?.keys.first?.duration == 550)

        let closing = BuddyController()
        closing.morph(to: 0)
        #expect(closing.engine.tweens[.morph]?.keys.first?.duration == 650)
    }

    @Test func resetMorphClearsTheTweenAndTheLock() {
        let buddy = BuddyController()
        buddy.morph(to: 1)
        #expect(buddy.engine.locks.contains(.morph))

        buddy.resetMorph()
        #expect(buddy.engine.tweens[.morph] == nil)
        #expect(!buddy.engine.locks.contains(.morph))
        #expect(buddy.engine.morph == 0)
    }

    @Test func eyeScaleTargetIsSettable() {
        let buddy = BuddyController()
        buddy.setEyeScaleTarget(1.08)
        #expect(buddy.engine.tgEs == 1.08)
    }

    /// Three slaps make the buddy dizzy, and that has to reach the island so it can
    /// show the confused view. Previously a broadcast notification; now a
    /// callback that can be asserted on.
    @Test func thirdSlapInvokesTheDizzyCallback() {
        let buddy = BuddyController()
        let fired = Counter()
        buddy.onDizzy = { fired.bump() }

        buddy.slap()
        buddy.slap()
        #expect(fired.value == 0, "not dizzy yet")

        buddy.slap()
        #expect(fired.value == 1, "third slap makes the buddy dizzy")
    }

    @Test func slapCounterResetsAfterGoingDizzy() {
        let buddy = BuddyController()
        let fired = Counter()
        buddy.onDizzy = { fired.bump() }

        for _ in 0..<3 { buddy.slap() }
        #expect(fired.value == 1)

        buddy.slap()
        buddy.slap()
        #expect(fired.value == 1, "counter restarted, so two more slaps are not enough")
    }

    /// The whole point of the refactor: commands work with no view mounted.
    @Test func commandsWorkWithoutAMountedCanvas() {
        let buddy = BuddyController()
        buddy.emote(.love, silent: true)
        buddy.setEyeScaleTarget(1.2)
        buddy.morph(to: 1)

        #expect(buddy.engine.eyeOverride == .heart)
        #expect(buddy.engine.tgEs == 1.2)
        #expect(buddy.engine.tweens[.morph] != nil)
    }
}
