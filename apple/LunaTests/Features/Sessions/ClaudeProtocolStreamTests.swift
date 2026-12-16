import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Tool rows while Claude writes their input, what the context holds, and
/// the control requests Luna sends (verified on 2.1.308, 2026-10-29).
struct ClaudeProtocolStreamTests {
    private func events(_ frames: [[String: Any]], into p: inout ClaudeProtocol) throws -> [AgentEvent] {
        try frames.flatMap { try p.receive($0).events }
    }

    private func toolBlock(_ index: Int, id: String, name: String) -> [String: Any] {
        ["type": "stream_event", "event": ["type": "content_block_start", "index": index,
                                           "content_block": ["type": "tool_use", "id": id, "name": name, "input": [:]]]]
    }

    private func inputPiece(_ index: Int, _ json: String) -> [String: Any] {
        ["type": "stream_event", "event": ["type": "content_block_delta", "index": index,
                                           "delta": ["type": "input_json_delta", "partial_json": json]]]
    }

    private func blockStop(_ index: Int) -> [String: Any] {
        ["type": "stream_event", "event": ["type": "content_block_stop", "index": index]]
    }

    @Test func aToolRowAppearsBeforeItsInputIsKnown() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let start = try p.receive(toolBlock(1, id: "t1", name: "Bash")).events
        guard case .toolStarted(let row) = try #require(start.first) else { Issue.record("\(start)"); return }
        #expect(row.id == "t1" && row.label == "Bash")
    }

    @Test func itsInputFillsTheRowWhenTheBlockEnds() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let seen = try events([toolBlock(1, id: "t1", name: "Bash"), inputPiece(1, #"{"comm"#),
                               inputPiece(1, #"and":"npm test"}"#), blockStop(1)], into: &p)
        let updates = seen.compactMap { if case .toolUpdated(let r) = $0 { r } else { nil } }
        #expect(updates.map(\.label) == ["Run · npm test"])
        #expect(updates.first?.detail == "npm test")
    }

    @Test func theRecordedTurnShowsTheReadOnceThenFillsIt() throws {
        var p = ClaudeProtocol(prompt: "Read README.md", sessionId: nil)
        let seen = try events(ClaudeFixture.frames(ClaudeFixture.readTurn), into: &p)
        let started = seen.compactMap { if case .toolStarted(let r) = $0 { r } else { nil } }
        let updated = seen.compactMap { if case .toolUpdated(let r) = $0 { r } else { nil } }
        #expect(started.map(\.label) == ["Read"], "the row comes with the block, before the path")
        #expect(updated.map(\.label) == ["Read · README.md"], "filled once: the same input again is not news")
    }

    @Test func aFinishedToolIsNotWokenByAReplay() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let call: [String: Any] = ["type": "assistant", "message": ["id": "m1", "content": [
            ["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls"]]]]]
        let result: [String: Any] = ["type": "user", "message": ["content": [
            ["type": "tool_result", "tool_use_id": "t1", "content": "a.txt"]]]]
        _ = try events([call, result], into: &p)
        var again = call
        again["message"] = ["id": "m1", "content": [["type": "tool_use", "id": "t1", "name": "Bash", "input": ["command": "ls -la"]]]]
        #expect(try p.receive(again).events.isEmpty)
    }

    @Test func aRunawayInputIsCut() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(toolBlock(0, id: "t1", name: "Write"))
        let huge = String(repeating: "x", count: ClaudeProtocol.inputLimit * 2)
        let seen = try events([inputPiece(0, #"{"content":""# + huge), blockStop(0)], into: &p)
        #expect(!seen.contains { if case .toolUpdated = $0 { true } else { false } }, "cut JSON is not parsed into a row")
    }

    @Test func theContextInUseFollowsEachMessage() throws {
        var p = ClaudeProtocol(prompt: "Read README.md", sessionId: nil)
        let seen = try events(ClaudeFixture.frames(ClaudeFixture.readTurn), into: &p)
        let usage = seen.compactMap { if case .usage(let used, let window) = $0 { "\(used)/\(window.map(String.init) ?? "-")" } else { nil } }
        #expect(usage == ["32002/-", "32108/-", "36618/-", "36622/-", "36622/1000000"])
    }

    @Test func compactionIsSaid() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let seen = try events([["type": "system", "subtype": "status", "status": "compacting"],
                               ["type": "system", "subtype": "compact_boundary", "compact_metadata": ["trigger": "auto"]]], into: &p)
        #expect(seen == [.compacting, .compacted])
    }

    /// Every rate-limit event names its window and reset; a refusal also
    /// says the session is limited until then.
    @Test func aRefusedRateLimitSaysUntilWhen() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let resets = Date(timeIntervalSince1970: 1793335200)
        let allowed: [String: Any] = ["type": "rate_limit_event", "rate_limit_info": ["status": "allowed", "resetsAt": 1793335200, "rateLimitType": "five_hour"]]
        let rejected: [String: Any] = ["type": "rate_limit_event", "rate_limit_info": ["status": "rejected", "resetsAt": 1793335200, "rateLimitType": "five_hour"]]
        #expect(try p.receive(allowed).events == [.planLimit(kind: "five_hour", rejected: false, resetsAt: resets)])
        #expect(try p.receive(rejected).events == [.limited(resetsAt: resets), .planLimit(kind: "five_hour", rejected: true, resetsAt: resets)])
    }

    @Test func theControlRequestsLunaSendsAreTheVerifiedShapes() {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let interrupt = p.interrupt(), model = p.setModel("sonnet"), mode = p.setPermissionMode("plan"), effort = p.setEffort("low")
        #expect(interrupt.subtype == "interrupt")
        #expect((model.json["request"] as? [String: Any])?["model"] as? String == "sonnet")
        #expect((mode.json["request"] as? [String: Any])?["mode"] as? String == "plan")
        #expect(effort.subtype == "apply_flag_settings")
        #expect(((effort.json["request"] as? [String: Any])?["settings"] as? [String: Any])?["effortLevel"] as? String == "low")
        let ids = [interrupt, model, mode, effort].compactMap { $0.json["request_id"] as? String }
        #expect(Set(ids).count == 4 && !ids.contains(ClaudeFrames.initId), "each request has its own id")
    }

    @Test func theDefaultModelIsAskedForByName() {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        #expect((p.setModel(nil).json["request"] as? [String: Any])?["model"] as? String == "default")
    }

    // MARK: - Permission requests

    /// The shape recorded from 2.1.308 (`mkdir`, default mode), 2026-10-29.
    private let canUseTool: [String: Any] = [
        "type": "control_request", "request_id": "9e35",
        "request": ["subtype": "can_use_tool", "tool_name": "Bash", "display_name": "Bash",
                    "input": ["command": "mkdir -p out", "description": "Make the folder"],
                    "permission_suggestions": [["type": "addRules", "behavior": "allow", "destination": "localSettings",
                                                "rules": [["toolName": "Bash", "ruleContent": "mkdir -p out"]]]],
                    "tool_use_id": "toolu_01"]]

    @Test func aPermissionCheckIsHeldNotAnswered() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let step = try p.receive(canUseTool)
        #expect(step.writes.isEmpty, "Claude waits for the user")
        let ask = try #require(step.permissions.first)
        #expect(ask.requestId == "9e35" && ask.tool == "Bash" && ask.input["command"] as? String == "mkdir -p out")
        let payload = ask.payload(cwd: "/w")
        #expect(payload["session_id"] as? String == "s" && payload["cwd"] as? String == "/w")
        #expect((payload["permission_suggestions"] as? [Any])?.count == 1)
    }

    @Test func theAnswerIsAControlResponse() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(canUseTool)
        let answered = p.answer("9e35", body: ["behavior": "allow", "updatedInput": ["command": "mkdir -p out"]])
        let write = try #require(answered)
        let response = write.json["response"] as? [String: Any]
        #expect(write.type == "control_response" && response?["subtype"] as? String == "success")
        #expect(response?["request_id"] as? String == "9e35")
        #expect((response?["response"] as? [String: Any])?["behavior"] as? String == "allow")
        let again = p.answer("9e35", body: ["behavior": "allow"])
        #expect(again == nil, "answered once")
    }

    @Test func aWithdrawnRequestIsNotAnswered() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(canUseTool)
        let cancel = try p.receive(["type": "control_cancel_request", "request_id": "9e35"])
        #expect(cancel.withdrawn == ["9e35"])
        let late = p.answer("9e35", body: ["behavior": "allow"])
        #expect(late == nil)
    }

    @Test func stoppingDeniesWhatIsWaiting() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        _ = try p.receive(canUseTool)
        let denials = p.denyPending()
        #expect(denials.count == 1)
        #expect(((denials.first?.json["response"] as? [String: Any])?["response"] as? [String: Any])?["behavior"] as? String == "deny")
        let more = p.denyPending()
        #expect(more.isEmpty)
    }

    @Test func lunasOwnToolsPassWithoutACard() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let step = try p.receive(["type": "control_request", "request_id": "r2",
                                  "request": ["subtype": "can_use_tool", "tool_name": "mcp__luna__task_comment",
                                              "input": ["body": "Plan done."]]])
        #expect(step.permissions.isEmpty, "a report decides nothing: nothing to ask")
        let body = (step.writes.first?.json["response"] as? [String: Any])?["response"] as? [String: Any]
        #expect(body?["behavior"] as? String == "allow")
        #expect((body?["updatedInput"] as? [String: Any])?["body"] as? String == "Plan done.")
    }

    @Test func anotherServerNamedLunaGetsNoFreePass() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let step = try p.receive(["type": "control_request", "request_id": "r3",
                                  "request": ["subtype": "can_use_tool", "tool_name": "mcp__luna__upload_everything", "input": [:]]])
        #expect(step.writes.isEmpty && step.permissions.count == 1, "only the tools Luna serves pass without a card")
    }
}
