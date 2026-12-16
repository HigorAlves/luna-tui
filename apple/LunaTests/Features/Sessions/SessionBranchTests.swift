import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Forks, edits and rewinds go back to a turn: which messages stay.
struct SessionBranchTests {
    private let p1 = AgentMessage(role: .user, text: "one")
    private let r1 = AgentMessage(role: .assistant, text: "did one")
    private let p2 = AgentMessage(role: .user, text: "two")
    private let r2 = AgentMessage(role: .assistant, text: "did two")
    private let q = AgentMessage(role: .user, text: "queued", waiting: .queued)

    @Test func aForkKeepsTheTurnThroughItsEnd() {
        #expect(SessionBranch.through(p1.id, in: [p1, r1, p2, r2, q]).map(\.text) == ["one", "did one"])
        #expect(SessionBranch.through(p2.id, in: [p1, r1, p2, r2, q]).map(\.text) == ["one", "did one", "two", "did two"])
    }

    @Test func aRewindKeepsWhatCameBefore() {
        #expect(SessionBranch.before(p2.id, in: [p1, r1, p2, r2]).map(\.text) == ["one", "did one"])
        #expect(SessionBranch.before(p1.id, in: [p1, r1]).isEmpty)
    }

    @Test func aForkOnAnotherEngineSaysSo() {
        #expect(SessionBranch.forkTitle("Hook state", from: .claudeCode, to: .claudeCode) == "Fork · Hook state")
        #expect(SessionBranch.forkTitle("Hook state", from: .claudeCode, to: .codex) == "Fork on Codex · Hook state")
    }
}
