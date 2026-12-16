import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Compact first, when it pays: asked on ↩ only for Claude Code, after the prompt cache went cold
/// (5 min quiet) and with the context past half its window.
struct ColdCacheTests {
    private let now = Date(timeIntervalSinceReferenceDate: 10_000)
    private func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }

    @Test func asksWhenColdAndPastHalf() {
        let ask = ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(14), now: now, used: 380_000, window: 500_000)
        #expect(ask == ColdCache.Ask(minutes: 14, tokens: 380_000, compacted: 38_000))
    }

    @Test func notWhileTheCacheIsWarm() {
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(4.9), now: now, used: 380_000, window: 500_000) == nil)
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(5), now: now, used: 380_000, window: 500_000) != nil,
                "five minutes is the cache's life")
    }

    @Test func notWithLessThanHalfTheWindow() {
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(30), now: now, used: 249_999, window: 500_000) == nil)
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(30), now: now, used: 250_000, window: 500_000) != nil)
    }

    @Test func onlyClaudeCodeAndOnlyWhenItRests() {
        #expect(ColdCache.ask(kind: .codex, idle: true, lastTurnEnded: ago(30), now: now, used: 380_000, window: 500_000) == nil,
                "Codex reports no cache window")
        #expect(ColdCache.ask(kind: .apple, idle: true, lastTurnEnded: ago(30), now: now, used: 380_000, window: 500_000) == nil)
        #expect(ColdCache.ask(kind: .claudeCode, idle: false, lastTurnEnded: ago(30), now: now, used: 380_000, window: 500_000) == nil,
                "a busy session queues the message")
    }

    @Test func notWithoutTheFacts() {
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: nil, now: now, used: 380_000, window: 500_000) == nil)
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(30), now: now, used: nil, window: 500_000) == nil)
        #expect(ColdCache.ask(kind: .claudeCode, idle: true, lastTurnEnded: ago(30), now: now, used: 380_000, window: nil) == nil)
    }

    @Test func theWordsCarryTheMinutesAndBothCounts() {
        let ask = ColdCache.Ask(minutes: 14, tokens: 380_000, compacted: 38_000)
        #expect(ColdCache.title(ask) == "This session has been quiet for 14 min")
        #expect(ColdCache.detail(ask) == "The prompt cache has expired, so this message re-reads 380K tokens. Compacting first sends about 38K.")
        #expect(ColdCache.count(1_200_000) == "1.2M")
        #expect(ColdCache.count(950) == "950")
    }
}
