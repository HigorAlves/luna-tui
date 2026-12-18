import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Codex's tokens beside Claude Code's: read from its own rollouts in
/// `~/.codex/sessions` (0.164.0, 2026-10-30), one `token_usage_record` a
/// response, the model from the turn's context, the project from its folder.
struct CodexUsageTests {

    private func record(_ id: String, input: Int, cached: Int, output: Int,
                        timestamp: String = "2026-10-30T12:35:34.837Z") -> String {
        let root: [String: Any] = ["timestamp": timestamp, "type": "token_usage_record",
                                   "payload": ["response_id": id,
                                               "usage": ["input_tokens": input, "cached_input_tokens": cached,
                                                         "cache_write_input_tokens": 0, "output_tokens": output,
                                                         "reasoning_output_tokens": 0, "total_tokens": input + output],
                                               "thread_token_usage": ["input_tokens": 999_999]]]
        return String(decoding: try! JSONSerialization.data(withJSONObject: root), as: UTF8.self)
    }

    private let meta = #"{"type":"session_meta","timestamp":"2026-10-30T12:35:31.000Z","payload":{"cwd":"/Users/x/Developer/demo","model_provider":"openai"}}"#
    private let context = #"{"type":"turn_context","timestamp":"2026-10-30T12:35:31.100Z","payload":{"model":"gpt-6-luna","cwd":"/Users/x/Developer/demo"}}"#
    private let tokenCount = #"{"type":"event_msg","timestamp":"2026-10-30T12:35:34.838Z","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":13294,"output_tokens":12}}}}"#

    @Test func eachResponseIsCountedOnceWithItsCacheApart() {
        var state = CodexUsageContext()
        let text = [meta, context, record("r1", input: 13294, cached: 10880, output: 12), tokenCount,
                    record("r1", input: 13294, cached: 10880, output: 12), record("r2", input: 100, cached: 0, output: 5)]
            .joined(separator: "\n")
        let records = UsageTracker.codexRecords(in: text, context: &state)
        #expect(records.count == 2, "a token_count repeats a record; the same response twice is one")
        #expect(records[0].model == "gpt-6-luna")
        #expect(records[0].project == "demo")
        #expect(records[0].counts == TokenCounts(input: 2414, output: 12, cacheRead: 10880))
        #expect(records[0].day == UsageTracker.dayString(fromISO: "2026-10-30T12:35:34.837Z"))
    }

    /// A scan can stop between a turn's context and its tokens: the context carries over.
    @Test func theTurnsContextCarriesAcrossScans() {
        var state = CodexUsageContext()
        _ = UsageTracker.codexRecords(in: [meta, context].joined(separator: "\n"), context: &state)
        let later = UsageTracker.codexRecords(in: record("r9", input: 10, cached: 0, output: 1), context: &state)
        #expect(later.first?.model == "gpt-6-luna" && later.first?.project == "demo")
    }

    @Test func theTrackerReadsCodexSessionsBesideClaudes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsageTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects"), sessions = root.appendingPathComponent("sessions")
        let rollout = sessions.appendingPathComponent("2026/10/30/rollout-a.jsonl")
        try FileManager.default.createDirectory(at: rollout.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        try Data(([meta, context, record("r1", input: 110, cached: 100, output: 7)].joined(separator: "\n") + "\n").utf8).write(to: rollout)

        let tracker = UsageTracker(projects: projects, codexSessions: sessions,
                                   storeURL: root.appendingPathComponent("usage.json"), publish: { _ in })
        tracker.scanAndWait()
        var store = UsageStore()
        store.load(from: root.appendingPathComponent("usage.json"))
        #expect(store.days.first?.byModel["gpt-6-luna"] == TokenCounts(input: 10, output: 7, cacheRead: 100))
        #expect(store.days.first?.costByProject["demo"] ?? 0 > 0)

        // Read forward only: a second scan of an unchanged rollout opens nothing.
        #expect(tracker.scanAndWait().filesOpened == 0)
    }

    /// The chat's own API calls (Claude or Codex on a key) are counted too, as their own project.
    @Test func theChatsAPITokensAreCountedAsTheirOwnProject() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("CodexUsageTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let tracker = UsageTracker(projects: root.appendingPathComponent("projects"),
                                   storeURL: root.appendingPathComponent("usage.json"), publish: { _ in })
        tracker.recordAndWait(model: "gpt-5", counts: TokenCounts(input: 12, output: 3), at: Date())
        var store = UsageStore()
        store.load(from: root.appendingPathComponent("usage.json"))
        #expect(store.days.first?.byModel["gpt-5"] == TokenCounts(input: 12, output: 3))
        #expect(store.days.first?.costByProject[UsageTracker.chatProject] ?? 0 > 0)
    }

    @Test func modelsArePricedAndToldApartByTool() {
        #expect(UsageTracker.rate(forModel: "gpt-6-luna") != UsageTracker.fallbackRate)
        #expect(UsageTool(model: "claude-opus-5-5") == .claude)
        #expect(UsageTool(model: "gpt-6-luna") == .codex)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let today = Date(timeIntervalSince1970: 1_800_000_000)
        let day = UsageDay(date: UsageTracker.dayString(from: today, calendar: utc),
                           byModel: ["claude-opus-5": TokenCounts(input: 10), "gpt-5": TokenCounts(input: 30)])
        let tools = UsageInsights(days: [day], range: .week, today: today, calendar: utc).tools
        #expect(tools.map(\.tool) == [.codex, .claude], "by tokens")
        #expect(tools.first?.tokens == 30)
    }
}

/// Usage says how each is paid: the CLIs by their sign-in, the chat by the user's choice.
struct PaidForTests {
    @Test func eachToolNamesWhatPaysForIt() {
        let rows = PaidFor.rows(status: [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "API key")],
                                accounts: AssistantAccounts(claude: .apiKey, codex: .subscription))
        #expect(rows.map(\.0) == ["Claude Code", "Codex", "Chat"])
        #expect(rows[0].1 == "Claude Max subscription")
        #expect(rows[1].1 == "API key")
        #expect(rows[2].1 == "Claude on your API key · Codex on your subscription")
        #expect(PaidFor.rows(status: [:], accounts: AssistantAccounts())[0].1 == "—")
    }
}
