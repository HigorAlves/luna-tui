import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// One prompt on two engines: branches, numbers, the columns' words.
struct CompareRunTests {
    @Test func eachRunHasItsOwnBranchAndTheNextFreeNumber() {
        #expect(CompareRun.branch(3, .codex) == "luna/compare-3-codex")
        #expect(CompareRun.branch(1, .claudeCode) == "luna/compare-1-claude-code")
        #expect(CompareRun.next(after: ["main", "luna/compare-2-codex", "luna/compare-10-claude-code"]) == 11)
        #expect(CompareRun.next(after: ["main"]) == 1)
    }

    @Test func twoDifferentEnginesOrNone() {
        #expect(CompareRun.engines(.claudeCode, .codex) == [.claudeCode, .codex])
        #expect(CompareRun.engines(.codex, .codex) == nil)
        #expect(CompareRun.engines(.apple, nil) == nil)
    }

    @Test func aColumnSaysWhatItChanged() {
        let edit = AgentMessage(role: .tool, text: "", tool: ToolRecord(id: "1", kind: .edit, label: "Edit · a", detail: "/w/a.swift", finished: true))
        #expect(CompareRun.changed([edit, edit], counts: { _ in (3, 1) }) == "+6 −2 · 1 file")
        #expect(CompareRun.changed([]) == "No changes yet")
    }
}
