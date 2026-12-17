import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The pool makes a sound's player the first time the sound plays, instead of
/// preparing three for all 28 sounds at launch. The player factory is
/// injected, so none of this opens a file or makes a noise.
@Suite struct SoundPoolTests {

    /// Stands in for `AVAudioPlayer`. The pool touches it on its queue and the
    /// test reads it after `drain()`, so the two never overlap.
    final class FakePlayer: SoundPlayer, @unchecked Sendable {
        var isPlaying = false
        var volume: Float = 1
        var currentTime: TimeInterval = 9
        var prepares = 0
        var plays = 0

        func prepareToPlay() -> Bool { prepares += 1; return true }
        func play() -> Bool { plays += 1; isPlaying = true; return true }
    }

    /// Records every player the pool asks for.
    final class Factory: @unchecked Sendable {
        private let lock = NSLock()
        private var record: [(name: String, player: FakePlayer)] = []
        var missing: Set<String> = []

        func make(_ name: String) -> FakePlayer? {
            guard !missing.contains(name) else { return nil }
            let player = FakePlayer()
            lock.withLock { record.append((name, player)) }
            return player
        }

        var made: [(name: String, player: FakePlayer)] { lock.withLock { record } }
        func players(of name: String) -> [FakePlayer] { made.filter { $0.name == name }.map(\.player) }
    }

    private func makePool() -> (SoundPool, Factory) {
        let factory = Factory()
        return (SoundPool(make: { factory.make($0) }), factory)
    }

    @Test func aNewPoolMakesAndPreparesNothing() {
        let (pool, factory) = makePool()
        pool.drain()
        #expect(factory.made.isEmpty)
    }

    /// The first sound after launch is the greeting's, in step with its
    /// animation: its player — and with it the audio hardware — is ready
    /// before it is asked for, and nothing is heard until it is.
    @Test func aWarmedSoundIsPreparedAndSilentThenPlaysWithoutBeingMadeAgain() {
        let (pool, factory) = makePool()
        pool.warm("greet")
        pool.warm("greet")
        pool.drain()

        #expect(factory.made.map(\.name) == ["greet"], "warming twice makes one player")
        let player = factory.made[0].player
        #expect(player.prepares == 1 && player.plays == 0)

        pool.play("greet", volume: 0.12)
        pool.drain()
        #expect(factory.made.count == 1, "the warmed player is the one that plays")
        #expect(player.plays == 1)
    }

    @Test func theFirstPlayOfASoundMakesAndPreparesOnePlayer() {
        let (pool, factory) = makePool()
        pool.play("blip", volume: 0.12)
        pool.drain()

        #expect(factory.made.map(\.name) == ["blip"], "only the sound that played gets a player")
        let player = factory.made[0].player
        #expect(player.prepares == 1)
        #expect(player.plays == 1)
        #expect(player.volume == 0.12)
        #expect(player.currentTime == 0)
    }

    @Test func aSoundOverlappingItselfGrowsToThreePlayersAndNoFurther() {
        let (pool, factory) = makePool()
        // Nothing finishes in between, so every play overlaps the ones before.
        for _ in 0..<5 { pool.play("tick", volume: 0.1) }
        pool.drain()

        let players = factory.players(of: "tick")
        #expect(players.count == SoundPool.maxOverlap)
        #expect(SoundPool.maxOverlap == 3)
        #expect(players.map(\.prepares) == [1, 1, 1])
        // With all three busy the first is restarted, as the fixed pool did.
        #expect(players.map(\.plays) == [3, 1, 1])
    }

    @Test func aFinishedPlayerIsReused() {
        let (pool, factory) = makePool()
        pool.play("open", volume: 0.1)
        pool.drain()
        factory.players(of: "open")[0].isPlaying = false

        pool.play("open", volume: 0.2)
        pool.drain()

        let players = factory.players(of: "open")
        #expect(players.count == 1, "a player that finished is played again, not replaced")
        #expect(players[0].prepares == 1)
        #expect(players[0].plays == 2)
        #expect(players[0].volume == 0.2)
    }

    @Test func eachSoundHasItsOwnPlayers() {
        let (pool, factory) = makePool()
        pool.play("open", volume: 0.1)
        pool.play("close", volume: 0.1)
        pool.drain()
        #expect(factory.made.map(\.name) == ["open", "close"])
    }

    @Test func aSoundWithNoFileIsSkipped() {
        let (pool, factory) = makePool()
        factory.missing = ["nope"]
        pool.play("nope", volume: 0.1)
        pool.drain()
        #expect(factory.made.isEmpty)
    }

    @Test func aVolumeChangeReachesThePlayersAlreadyMade() {
        let (pool, factory) = makePool()
        pool.play("open", volume: 0.1)
        pool.play("close", volume: 0.1)
        pool.setVolume(0.05)
        pool.drain()
        #expect(factory.made.map(\.player.volume) == [0.05, 0.05])
    }
}
