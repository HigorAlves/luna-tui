import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A subagent is one row in its parent's turn. Shapes from 2.1.308
/// (2026-10-29): the `Agent` call launches it in the background
/// (`async_launched`), `task_*` frames follow it, its own frames carry the
/// call's id as `parent_tool_use_id`.
struct ClaudeSubagentsTests {
    private let call: [String: Any] = ["type": "assistant", "parent_tool_use_id": NSNull(), "message": ["id": "m1", "content": [
        ["type": "tool_use", "id": "toolu_A", "name": "Agent",
         "input": ["description": "Read README", "subagent_type": "general-purpose", "prompt": "Read README.md"]]]]]

    private func system(_ subtype: String, _ fields: [String: Any]) -> [String: Any] {
        ["type": "system", "subtype": subtype].merging(fields) { $1 }
    }

    private func child(_ content: [[String: Any]]) -> [String: Any] {
        ["type": "assistant", "parent_tool_use_id": "toolu_A", "message": ["id": "c1", "content": content]]
    }

    private func rows(_ events: [AgentEvent]) -> [SubagentSnapshot] {
        events.compactMap { if case .subagent(let s) = $0 { s } else { nil } }
    }

    @Test func theAgentCallIsARowWithItsOwnName() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let events = try p.receive(call).events
        #expect(events.contains { if case .toolStarted(let r) = $0 { r.label == "Agent · Read README" } else { false } })
        let row = try #require(rows(events).first)
        #expect(row.id == "toolu_A" && row.name == "Read README" && row.status == .running)
    }

    @Test func itsOwnFramesFillTheRowNotTheThread() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(call)
        let used = try p.receive(child([["type": "tool_use", "id": "t9", "name": "Read", "input": ["file_path": "/w/README.md"]]])).events
        #expect(!used.contains { if case .toolStarted = $0 { true } else { false } }, "the child's tools are not the thread's")
        #expect(rows(used).last?.tools == 1 && rows(used).last?.lastTool == "Read")
        let said = try p.receive(child([["type": "text", "text": "Lantern"]])).events
        #expect(rows(said).last?.lastText == "Lantern")
        #expect(!said.contains { if case .textDelta = $0 { true } else { false } })
    }

    @Test func itsTaskFramesSayHowItGoes() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(call)
        _ = try p.receive(system("task_started", ["task_id": "a50", "tool_use_id": "toolu_A", "description": "Read README", "task_type": "local_agent"]))
        let progress = try p.receive(system("task_progress", ["task_id": "a50", "tool_use_id": "toolu_A", "description": "Reading README.md",
                                                              "last_tool_name": "Read", "usage": ["tool_uses": 2]]))
        #expect(rows(progress.events).last?.activity == "Reading README.md" && rows(progress.events).last?.tools == 2)
        let done = try p.receive(system("task_notification", ["task_id": "a50", "tool_use_id": "toolu_A", "status": "completed", "summary": "Lantern"]))
        #expect(rows(done.events).last?.status == .done && rows(done.events).last?.lastText == "Lantern")
        let failed = try p.receive(system("task_notification", ["task_id": "a50", "tool_use_id": "toolu_A", "status": "failed", "summary": "boom"]))
        #expect(rows(failed.events).last?.status == .failed)
    }

    /// Claude keeps the process while a background agent works, and starts
    /// a turn of its own when it finishes (verified 2026-10-29).
    @Test func aBackgroundAgentKeepsTheRunAlive() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(call)
        _ = try p.receive(system("task_started", ["task_id": "a50", "tool_use_id": "toolu_A", "task_type": "local_agent"]))
        let first = try p.receive(["type": "result", "subtype": "success", "session_id": "s", "result": "launched"])
        #expect(!first.done, "the agent still works in this process")
        #expect(first.events.contains { if case .turnEnded = $0 { true } else { false } }, "the user's turn did end")
        _ = try p.receive(system("task_notification", ["task_id": "a50", "tool_use_id": "toolu_A", "status": "completed", "summary": "done-x"]))
        #expect(try p.receive(["type": "result", "subtype": "success", "session_id": "s", "result": "It finished."]).done)
    }

    @Test func aLongReplyIsCut() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(call)
        let long = String(repeating: "x", count: ClaudeSubagents.textLimit * 2)
        let events = try p.receive(child([["type": "text", "text": long]])).events
        #expect((rows(events).last?.lastText.utf8.count ?? 0) <= ClaudeSubagents.textLimit)
    }
}
