import Testing
import QuartzCore
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Emotes move the body now, not just the eyes; buddies add their own take
/// and signature emotes. Values from `EMOTES` in docs/design/animations/buddies.js.
@MainActor
struct EmoteTests {

    private func engine(_ id: BuddyID = .luna) -> BotEngine {
        let e = BotEngine()
        e.buddy = id
        return e
    }

    @Test func sharedEmotesHaveTheStudysEyesAndLengths() {
        let expected: [BotEmote: (EyeShape, Double)] = [
            .love: (.heart, 2.0), .happy: (.happy, 1.4), .laugh: (.happy, 1.7), .surprised: (.dot, 1.4),
            .proud: (.star, 1.8), .wink: (.wink, 1.1), .yawn: (.tired, 2.2), .sad: (.tired, 2.2),
            .annoyed: (.line, 1.5), .confused: (.dot, 1.8), .dance: (.happy, 2.4),
        ]
        for emote in BotEmote.shared {
            let spec = try! #require(SharedEmotes.spec(emote), "\(emote) has no spec")
            #expect(spec.eye == expected[emote]?.0, "\(emote) eye")
            #expect(spec.duration == expected[emote]?.1, "\(emote) length")
        }
        #expect(BotEmote.allCases.filter { !$0.isShared }.allSatisfy { SharedEmotes.spec($0) == nil })
    }

    @Test func anEmoteRunsForItsOwnLengthAndReportsItsProgress() throws {
        let e = engine()
        e.triggerEmote(.dance, silent: true)
        let now = try #require(e.emoteNow)
        #expect(now.emote == .dance && now.duration == 2.4)
        let half = try #require(e.emoteProgress(at: now.start + 1.2))
        #expect(abs(half.p - 0.5) < 0.001)
        #expect(e.emoteProgress(at: now.start + 3) == nil, "over after its length")
    }

    @Test func anExplicitLengthStillWins() {
        let e = engine()
        e.triggerEmote(.happy, duration: 5, silent: true)
        #expect(e.emoteNow?.duration == 5)
    }

    @Test func sharedEmotesMoveTheBody() {
        let checks: [(BotEmote, BotProp)] = [(.happy, .oy), (.laugh, .oy), (.surprised, .sy), (.proud, .sx),
                                             (.yawn, .sy), (.sad, .pitch), (.annoyed, .ox), (.confused, .tilt), (.dance, .tilt), (.love, .tilt)]
        for (emote, prop) in checks {
            let e = engine()
            e.triggerEmote(emote, silent: true)
            #expect(e.tweens[prop] != nil, "\(emote) should move \(prop)")
        }
    }

    @Test func emotesThrowTheirParticles() {
        let checks: [(BotEmote, Particle.ParticleType, Int)] = [
            (.surprised, .bang, 1), (.sad, .tear, 1), (.annoyed, .vein, 1), (.confused, .q, 1),
            (.dance, .note, 3), (.wink, .spark, 1), (.love, .heart, 4), (.proud, .star, 5),
        ]
        for (emote, type, n) in checks {
            let e = engine()
            e.triggerEmote(emote, silent: true)
            #expect(e.particles.filter { $0.type == type }.count == n, "\(emote) throws \(n) \(type)")
        }
        let sad = engine()
        sad.triggerEmote(.sad, silent: true)
        #expect(sad.particles.first { $0.type == .tear }!.grav > 0, "a tear falls")
    }

    @Test func aBuddyIgnoresSignatureEmotesThatAreNotItsOwn() {
        let e = engine(.luna)
        e.triggerEmote(.purr, silent: true)
        #expect(e.emoteNow == nil)
        #expect(e.eyeOverride == nil)
    }

    @Test func lunaSpinsAndShines() {
        let e = engine(.luna)
        e.triggerEmote(.spin, silent: true)
        #expect(e.eyeOverride == .happy && e.emoteNow?.duration == 1.9)
        e.triggerEmote(.shine, silent: true)
        #expect(e.eyeOverride == .star)
        #expect(e.particles.filter { $0.type == .spark }.count == 8, "a ring of sparkles")
    }

    @Test func aWaveRunsThenEnds() {
        let e = engine()
        e.wave()
        let now = CACurrentMediaTime()
        #expect(e.currentWave(at: now + 0.5) != nil)
        #expect(e.currentWave(at: now + 2) == nil)
    }

    @Test func everyParticleKindDraws() throws {
        let img = try #require(BuddyRendering.image(.luna) { e in
            for type in Particle.ParticleType.allCases {
                e.emitAt(type, count: 1, x: 0, y: -0.6, vx: 0, vy: 0, life: 2, text: "hoo")
            }
            for i in e.particles.indices { e.particles[i].age = 0.5 }
        })
        #expect(BuddyRendering.coverage(img) > 0.2)
    }
}
