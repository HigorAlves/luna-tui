import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// One session: this turn's tool steps show in the feed as quiet lines.
@MainActor
@Suite(.serialized, .tags(.ui))
struct SessionDetailTests {

    private func send(_ event: String, tool: String? = nil, file: String = "/tmp/a.swift") {
        var p: [String: Any] = ["hook_event_name": event, "session_id": "detail", "cwd": "/Users/someone/Developer/luna",
                                "term_program": "ghostty", "prompt": "make it so"]
        if let tool { p["tool_name"] = tool; p["tool_input"] = ["file_path": file] }
        HookServer.shared.processEvent(name: event, payload: p)
    }

    private var task: AgentTask? {
        IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "detail") }
    }

    @Test func aTurnsStepsAreItsToolCalls() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        send("PreToolUse", tool: "Read", file: "/tmp/old.swift")
        send("UserPromptSubmit")
        send("PreToolUse", tool: "Read", file: "/tmp/IslandRootView.swift")
        send("PreToolUse", tool: "Edit", file: "/tmp/SPEC.md")
        let steps = task?.turnSteps ?? []
        #expect(steps.count == 2, "\(steps)")
        #expect(steps.first?.contains("IslandRootView") == true)
        #expect(steps.last?.contains("SPEC") == true)
    }

    @Test func trimmedScrollbackKeepsTheTurnAligned() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        for i in 0..<(HookServer.maxSteps - 1) { send("PreToolUse", tool: "Read", file: "/tmp/f\(i).swift") }
        send("UserPromptSubmit")
        send("PreToolUse", tool: "Edit", file: "/tmp/first.swift")
        send("PreToolUse", tool: "Edit", file: "/tmp/second.swift")
        let steps = task?.turnSteps ?? []
        #expect(steps.count == 2, "\(steps)")
        #expect(steps.first?.contains("first") == true)
    }
}
