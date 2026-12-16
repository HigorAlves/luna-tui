import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
import LunaRuntime

/// The next turn's process, started early and waiting: adopted only when
/// everything on its command line still holds (PandaCode's `warm.rs`).
@Suite(.timeLimit(.minutes(1)))
struct ClaudeWarmPoolTests {
    private final class Owner {}

    private func spare(_ owner: Owner, key: String = "k", epoch: Int = 1) throws -> ClaudeWarmPool.Spare {
        let p = LineProcess(executable: URL(fileURLWithPath: "/bin/cat"), arguments: [],
                            cwd: FileManager.default.temporaryDirectory, environment: [:])
        try p.run()
        return ClaudeWarmPool.Spare(key: key, owner: ObjectIdentifier(owner), epoch: epoch, process: p, host: nil)
    }

    private func gone(_ s: ClaudeWarmPool.Spare) async -> Bool {
        for _ in 0..<100 where s.process.isRunning { try? await Task.sleep(for: .milliseconds(30)) }
        return !s.process.isRunning
    }

    @Test func anExactMatchIsAdopted() throws {
        let pool = ClaudeWarmPool()
        let owner = Owner()
        let s = try spare(owner)
        pool.put(s)
        let taken = pool.take(owner: ObjectIdentifier(owner), key: "k", epoch: 1)
        #expect(taken?.process === s.process && taken?.process.isRunning == true)
        #expect(pool.count == 0)
        taken?.process.stop()
    }

    @Test func aMismatchIsEndedAndTheTurnStartsCold() async throws {
        let pool = ClaudeWarmPool()
        let owner = Owner()
        let changed = try spare(owner, key: "model=opus")
        pool.put(changed)
        #expect(pool.take(owner: ObjectIdentifier(owner), key: "model=sonnet", epoch: 1) == nil)
        #expect(await gone(changed))
        let stale = try spare(owner, epoch: 1)
        pool.put(stale)
        #expect(pool.take(owner: ObjectIdentifier(owner), key: "k", epoch: 2) == nil, "a launch came in between")
        #expect(await gone(stale))
    }

    @Test func onlyTheNewestTwoAreKept() async throws {
        let pool = ClaudeWarmPool()
        let a = Owner(), b = Owner(), c = Owner()
        let first = try spare(a), second = try spare(b), third = try spare(c)
        pool.put(first); pool.put(second); pool.put(third)
        #expect(pool.count == ClaudeWarmPool.limit)
        #expect(await gone(first), "the oldest makes room")
        pool.drop(owner: ObjectIdentifier(b)); pool.drop(owner: ObjectIdentifier(c))
        let secondGone = await gone(second), thirdGone = await gone(third)
        #expect(secondGone && thirdGone)
    }

    @Test func aSpareNobodyCameForIsEnded() async throws {
        let pool = ClaudeWarmPool(idle: .milliseconds(150))
        let owner = Owner()
        let s = try spare(owner)
        pool.put(s)
        #expect(await gone(s))
        #expect(pool.count == 0)
    }

    @Test func oneSparePerSession() async throws {
        let pool = ClaudeWarmPool()
        let owner = Owner()
        let old = try spare(owner, epoch: 1), new = try spare(owner, epoch: 2)
        pool.put(old); pool.put(new)
        let oldGone = await gone(old)
        #expect(pool.count == 1 && oldGone)
        pool.drop(owner: ObjectIdentifier(owner))
    }

    @Test func theSettingCanTurnItOff() async throws {
        let defaults = try #require(UserDefaults(suiteName: "luna-warm-\(UUID())"))
        #expect(ClaudeWarmPool.isOn(defaults), "on unless turned off")
        defaults.set(false, forKey: ClaudeWarmPool.settingKey)
        #expect(!ClaudeWarmPool.isOn(defaults))
        let pool = ClaudeWarmPool(), owner = Owner()
        let s = try spare(owner)
        pool.put(s)
        pool.dropAll()
        let ended = await gone(s)
        #expect(pool.count == 0 && ended)
    }
}
