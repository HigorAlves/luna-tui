import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// The plan reaches the session from each engine's own wire (verified
/// 2026-11-24 on Claude Code 2.1.330 and codex-cli 0.171.0's v2 schema).
struct SessionPlanWireTests {
    @Test func claudesTodoWriteIsThePlan() throws {
        var p = ClaudeProtocol(prompt: nil, sessionId: "s")
        let frame: [String: Any] = ["type": "assistant", "message": ["id": "m1", "content": [
            ["type": "tool_use", "id": "t1", "name": "TodoWrite", "input": ["todos": [
                ["content": "Read", "status": "completed", "activeForm": "Reading"],
                ["content": "Write", "status": "in_progress", "activeForm": "Writing"],
            ]]],
        ]]]
        let events = try p.receive(frame).events
        let plan = events.compactMap { if case .plan(let steps) = $0 { steps } else { nil } }.last
        #expect(plan == [PlanStep(text: "Read", status: .done), PlanStep(text: "Writing", status: .active)])
    }

    @Test func codexsPlanUpdateIsThePlan() throws {
        var s = CodexStream(threadId: "t1")
        let plan: JSONValue = .array([.object(["step": .string("a"), "status": .string("completed")]),
                                      .object(["step": .string("b"), "status": .string("inProgress")])])
        let events = s.receive(.notification(method: "turn/plan/updated", params: ["threadId": .string("t1"), "turnId": .string("u1"), "plan": plan])).events
        let want: [AgentEvent] = [.plan([PlanStep(text: "a", status: .done), PlanStep(text: "b", status: .active)])]
        #expect(events == want)
    }
}
