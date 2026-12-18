import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The ticker and the session's feed follow the newest thing in a list that
/// is capped. Both followed the list's count, which stops changing at the cap
/// while the list keeps moving — so both stopped following there.
@MainActor
@Suite(.serialized, .tags(.ui))
struct FollowerTests {

    private func send(_ event: String, file: String) {
        let p: [String: Any] = ["hook_event_name": event, "session_id": "follower", "cwd": "/Users/someone/Developer/luna",
                                "term_program": "ghostty", "tool_name": "Read", "tool_input": ["file_path": file]]
        HookServer.shared.processEvent(name: event, payload: p)
    }

    private var task: AgentTask? {
        IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "follower") }
    }

    // MARK: - The ticker

    @Test func theTickerStillFollowsOnceTheStepsAreCapped() throws {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        defer { IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") } }
        for i in 0..<(HookServer.maxSteps + 5) { send("PreToolUse", file: "/tmp/f\(i).swift") }
        let full = try #require(task)
        #expect(full.steps.count == HookServer.maxSteps, "at the cap")
        let before = try #require(TickerStep.newest(of: full))

        send("PreToolUse", file: "/tmp/one-more.swift")
        let after = try #require(TickerStep.newest(of: task))
        #expect(after.count == before.count, "the count no longer says anything")
        #expect(after != before, "the newest step does")
        #expect(after.text.contains("one-more"))
    }

    /// Below the cap the same step twice in a row still ticks, as it did.
    @Test func aRepeatedStepIsStillANewStep() {
        var t = AgentTask(id: "claude_x", name: "x", color: "#EC4899", state: .working, steps: ["Read a.swift"], source: .claudeCode)
        let before = TickerStep.newest(of: t)
        t.steps.append("Read a.swift")
        #expect(TickerStep.newest(of: t) != before)
    }

    @Test func noStepsIsNothingToFollow() {
        let t = AgentTask(id: "claude_x", name: "x", color: "#EC4899", state: .working, steps: [], source: .claudeCode)
        #expect(TickerStep.newest(of: t) == nil)
        #expect(TickerStep.newest(of: nil) == nil)
    }

    // MARK: - The session's feed

    private func message(_ i: Int) -> ConversationMessage {
        ConversationMessage(id: "m\(i)", role: i % 2 == 0 ? .user : .assistant, text: "turn \(i)", timestamp: Date())
    }

    @Test func theFeedStillFollowsOnceTheThreadIsCapped() {
        var thread = (0..<ConversationReader.maxMessages).map(message)
        let before = SessionDetailView.newest(thread)

        // What ConversationReader does past the cap: the oldest turn goes.
        thread.append(message(ConversationReader.maxMessages))
        thread.removeFirst()
        #expect(thread.count == ConversationReader.maxMessages, "the count no longer says anything")
        #expect(SessionDetailView.newest(thread) != before)
        #expect(SessionDetailView.newest(thread) == "m\(ConversationReader.maxMessages)")
    }

    @Test func anEmptyThreadIsNothingToFollow() {
        #expect(SessionDetailView.newest([]) == nil)
    }
}
