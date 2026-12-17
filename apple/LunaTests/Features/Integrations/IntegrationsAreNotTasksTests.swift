import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The session list holds sessions only. Integrations used to ride in it as
/// pills, with a "Claude Code" placeholder standing in when nothing ran, so
/// Home's quiet state never showed and the closed island kept a mini bot per
/// integration.
@MainActor
@Suite(.serialized, .tags(.process))
struct IntegrationsAreNotTasksTests {

    private func payload(_ event: String, session: String) -> [String: Any] {
        ["hook_event_name": event, "session_id": session, "cwd": "/Users/someone/Developer/demo",
         "term_program": "ghostty", "tool_name": "Read", "tool_input": ["file_path": "/tmp/x.swift"]]
    }

    @Test func theListHoldsSessionsOnly() {
        let state = IslandState.shared
        state.tasks.removeAll { $0.id.hasPrefix("claude_") }
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("PreToolUse", session: "only"))
        HookServer.shared.processEvent(name: "SessionEnd", payload: payload("SessionEnd", session: "only"))
        #expect(state.tasks.allSatisfy { $0.id.hasPrefix("claude_") }, "\(state.tasks.map(\.id))")
        #expect(state.claudeSessions.isEmpty)
        #expect(state.focusTask == nil)
    }

    @Test func claudeCodeHasNoPlaceholderId() {
        #expect(AgentTask.isClaudeSession("integration_claude") == false)
        #expect(AgentTask.isClaudeSession("claude_abc"))
    }

    /// The buddy lives in the notch whether or not a session runs. A hidden
    /// island coming back is the state machine's (IslandStateOwnershipTests).
    @Test func theIslandStaysCompactWithNothingRunning() {
        let state = IslandState.shared, saved = (state.mode, state.isPresent)
        defer { state.setMode(saved.0); state.isPresent = saved.1 }
        state.tasks.removeAll { $0.id.hasPrefix("claude_") }
        state.isPresent = true
        state.setMode(.compact)
        state.syncMode()
        #expect(state.mode == .compact)
    }

    /// No more pill slots: Luna can follow every integration.
    @Test func everyIntegrationCanBeFollowed() {
        let state = IslandState.shared, saved = state.activeIntegrations
        defer { state.activeIntegrations = saved }
        state.activeIntegrations = []
        for i in Integration.allCases { state.toggleIntegration(i.agentId) }
        #expect(state.activeIntegrations.count == Integration.allCases.count)
        #expect(state.tasks.allSatisfy { $0.id.hasPrefix("claude_") }, "following adds no task")
    }
}
