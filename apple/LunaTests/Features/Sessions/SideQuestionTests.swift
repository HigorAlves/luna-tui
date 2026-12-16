import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A side question (Labs: Session tools, pin 21): `/btw`, a read-only fork at
/// the last finished turn, Bring back as a quote.
struct SideQuestionTests {
    @Test func btwAsksTheRestOfTheLine() {
        #expect(SideQuestion.parse("/btw does ModBridge retry?") == "does ModBridge retry?")
        #expect(SideQuestion.parse("  /BTW  why?  ") == "why?")
        #expect(SideQuestion.parse("/btw") == nil, "no question")
        #expect(SideQuestion.parse("/btwx hello") == nil)
        #expect(SideQuestion.parse("by the way /btw") == nil)
    }

    @Test func theForkStopsAtTheLastFinishedTurn() {
        let a = AgentMessage(role: .user, text: "first"), b = AgentMessage(role: .assistant, text: "done")
        let c = AgentMessage(role: .user, text: "second"), d = AgentMessage(role: .assistant, text: "half…")
        let q = AgentMessage(role: .user, text: "queued", waiting: .queued)
        #expect(SideQuestion.kept([a, b, c, d, q], busy: true).map(\.text) == ["first", "done"], "the running turn stays out")
        #expect(SideQuestion.kept([a, b, c, d, q], busy: false).map(\.text) == ["first", "done", "second", "half…"])
    }

    @Test func itRunsReadOnlyOnTheSameEngine() {
        #expect(SideQuestion.mode(.claudeCode) == "plan")
        #expect(SideQuestion.mode(.codex) == "read-only")
        #expect(SideQuestion.mode(.apple) == "plan")
        #expect(SideQuestion.mode(.opencode) == nil)
        #expect(SideQuestion.refusal(kind: .opencode, hasConversation: true) != nil)
        #expect(SideQuestion.refusal(kind: .codex, hasConversation: false) != nil)
        #expect(SideQuestion.refusal(kind: .codex, hasConversation: true) == nil)
        #expect(SideQuestion.instructions.contains("Change nothing"))
    }

    @Test func bringBackQuotesTheAnswerInTheComposer() {
        let msgs = [AgentMessage(role: .user, text: "q"), AgentMessage(role: .assistant, text: "No."),
                    AgentMessage(role: .tool, text: "Read"), AgentMessage(role: .assistant, text: "It gives up.")]
        #expect(SideQuestion.answer(msgs) == "No.\n\nIt gives up.")
        #expect(SideQuestion.answer([AgentMessage(role: .user, text: "q")]) == nil)
        #expect(SideQuestion.broughtBack("No.", into: "") == QuoteDraft.adding("No.", to: ""))
    }
}
