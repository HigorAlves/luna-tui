import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Claude Code's stream-json, both ways, as `ClaudeProtocol` reads it: the
/// recorded turn in `ClaudeFixture` (2.1.308, 2026-10-29) and frames cut from it.
struct ClaudeProtocolTests {
    /// Every frame of the recorded turn through one protocol, steps in order.
    private func replay(_ p: inout ClaudeProtocol) throws -> [ClaudeStep] {
        try ClaudeFixture.frames(ClaudeFixture.readTurn).map { try p.receive($0) }
    }

    @Test func aRunOpensWithInitializeAndNothingElse() {
        let p = ClaudeProtocol(prompt: "hi", sessionId: nil)
        let opening = p.opening()
        #expect(opening.writes.count == 1)
        #expect(opening.writes.first?.type == "control_request")
        #expect(opening.writes.first?.subtype == "initialize")
        #expect(opening.writes.first?.json["request_id"] as? String == ClaudeFrames.initId)
    }

    @Test func thePromptWaitsForInitializesAnswer() throws {
        var p = ClaudeProtocol(prompt: "Read README.md", sessionId: nil)
        let frames = ClaudeFixture.frames(ClaudeFixture.readTurn)
        let step = try p.receive(frames[0])
        #expect(p.phase == .running)
        let prompt = try #require(step.writes.first)
        #expect(prompt.type == "user")
        #expect((prompt.json["message"] as? [String: Any])?["content"] as? String == "Read README.md")
        #expect(!prompt.line.contains("\n"), "one frame, one line")
    }

    @Test func initializeReportsTheModelsAndCommands() throws {
        var p = ClaudeProtocol(prompt: "hi", sessionId: nil)
        let step = try p.receive(ClaudeFixture.frames(ClaudeFixture.readTurn)[0])
        guard case .catalog(let models, let commands) = try #require(step.events.first) else {
            Issue.record("no catalog: \(step.events)"); return
        }
        let byId = Dictionary(uniqueKeysWithValues: models.map { ($0.id, $0) })
        #expect(byId["default"]?.resolvedModel == "claude-opus-5-5")
        #expect(byId["default"]?.label == "Default (recommended)")
        #expect(byId["opus"]?.efforts == ["low", "medium", "high", "xhigh", "max"])
        #expect(byId["sonnet"]?.description == "Most efficient for simpler tasks", "each row says what the model is for")
        #expect(commands.map(\.name).contains("compact"))
        #expect(commands.allSatisfy { !$0.description.isEmpty }, "initialize describes every command")
    }

    @Test func aFailedInitializeFailsTheRun() {
        var p = ClaudeProtocol(prompt: "hi", sessionId: nil)
        let frame: [String: Any] = ["type": "control_response",
                                    "response": ["subtype": "error", "request_id": ClaudeFrames.initId, "error": "no auth"]]
        #expect(throws: ClaudeProtocol.Failure(message: "no auth")) { try p.receive(frame) }
    }

    @Test func theRecordedTurnReadsAsLunaShowsIt() throws {
        var p = ClaudeProtocol(prompt: "Read README.md", sessionId: nil)
        let events = try replay(&p).flatMap(\.events)
        #expect(events.contains(.started(sessionId: "77f58c2f-7b51-4141-8298-9b3c7a7b267f")))
        let text = events.compactMap { if case .textDelta(let t) = $0 { t } else { nil } }.joined()
        #expect(text == "Lantern", "deltas and the snapshot that follows say it once")
        let started = events.compactMap { if case .toolStarted(let r) = $0 { r } else { nil } }
        let filled = events.compactMap { if case .toolUpdated(let r) = $0 { r } else { nil } }
        #expect(started.count == 1 && filled.last?.label == "Read · README.md")
        #expect(events.contains { if case .toolFinished(let id, _, false, _) = $0 { id == started.first?.id } else { false } })
        #expect(events.filter { if case .messageStarted = $0 { true } else { false } }.count == 2)
        guard case .turnEnded(let summary) = try #require(events.last) else { Issue.record("no end"); return }
        #expect(summary.model == "claude-haiku-5-5")
        #expect(summary.costUSD != nil && summary.durationMs != nil)
    }

    @Test func theResultEndsTheRun() throws {
        var p = ClaudeProtocol(prompt: "hi", sessionId: nil)
        let steps = try replay(&p)
        #expect(steps.last?.done == true)
        #expect(steps.dropLast().allSatisfy { !$0.done })
    }

    @Test func anErrorResultFailsTheRun() {
        var p = ClaudeProtocol(prompt: "hi", sessionId: "s")
        let frame: [String: Any] = ["type": "result", "subtype": "error_during_execution", "is_error": true,
                                    "errors": ["API Error: overloaded"], "session_id": "s"]
        #expect(throws: ClaudeProtocol.Failure(message: "API Error: overloaded")) { try p.receive(frame) }
    }

    @Test func anUnknownControlRequestIsRefused() throws {
        var p = ClaudeProtocol(prompt: "hi", sessionId: "s")
        let step = try p.receive(["type": "control_request", "request_id": "r9", "request": ["subtype": "elicit"]])
        let reply = try #require(step.writes.first)
        #expect(reply.type == "control_response")
        let response = reply.json["response"] as? [String: Any]
        #expect(response?["subtype"] as? String == "error")
        #expect(response?["request_id"] as? String == "r9")
        #expect(response?["error"] as? String == "Control request unsupported")
    }

    @Test func aSubagentsFramesStayOutOfTheThread() throws {
        var p = ClaudeProtocol(prompt: "hi", sessionId: "s")
        let child: [String: Any] = ["type": "stream_event", "parent_tool_use_id": "toolu_parent",
                                    "event": ["type": "content_block_delta", "index": 0,
                                              "delta": ["type": "text_delta", "text": "child says"]]]
        #expect(try p.receive(child).events.isEmpty)
    }

    @Test func aReplayedToolCallIsNotAnotherRow() throws {
        var p = ClaudeProtocol(prompt: "hi", sessionId: "s")
        let call: [String: Any] = ["type": "assistant", "parent_tool_use_id": NSNull(),
                                   "message": ["id": "m1", "content": [["type": "tool_use", "id": "t1", "name": "Bash",
                                                                       "input": ["command": "ls"]]]]]
        #expect(try p.receive(call).events.count == 1)
        #expect(try p.receive(call).events.isEmpty)
    }

    @Test func thePromptCarriesTheSessionOnceKnown() throws {
        let fresh = ClaudeFrames.prompt("hi", sessionId: nil)
        #expect(fresh.json["session_id"] == nil)
        let resumed = ClaudeFrames.prompt("hi", sessionId: "s1")
        #expect(resumed.json["session_id"] as? String == "s1")
        #expect(resumed.json["parent_tool_use_id"] is NSNull)
    }
}
