import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `+` picks another session: its last reply and the files it changed go as context, once, cut to the
/// mention budget. `#M3` points at an earlier prompt of this session by its number.
struct SessionLinkTests {
    private func session(_ title: String, status: AgentStatus = .idle, active: TimeInterval = 0) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"), title: title)
        s.status = status
        s.lastActivity = Date(timeIntervalSinceReferenceDate: active)
        return s
    }

    @Test func plusListsTheOtherSessionsWaitingFirst() {
        let me = session("This one", active: 50)
        let a = session("Usage pane charts", active: 40)
        let b = session("Codex in the assistant", status: .approval, active: 10)
        let c = session("Old work", active: 5)
        let rows = SessionMentions.sessionCandidates([me, a, b, c], excluding: me.id, query: "")
        #expect(rows.map(\.title) == ["Codex in the assistant", "Usage pane charts", "Old work"])
        #expect(rows.first?.detail == "Needs approval")
        #expect(rows.first?.token == "+codex-in-the-assistant")
        #expect(rows.first?.ref == .session(b.id))
    }

    @Test func plusFiltersByWords() {
        let a = session("Usage pane charts"), b = session("Codex in the assistant")
        #expect(SessionMentions.sessionCandidates([a, b], excluding: nil, query: "usage").map(\.title) == ["Usage pane charts"])
    }

    @Test func aPlusTokenIsKeptWhileItIsInTheWords() {
        let m = SessionMention(token: "+usage-pane-charts", ref: .session(UUID()))
        #expect(SessionMentions.kept([m], in: "Do what +usage-pane-charts did.") == [m])
        #expect(SessionMentions.kept([m], in: "Do what it did.").isEmpty)
        #expect(SessionMentions.segments("see +usage-pane-charts now", mentions: [m]) == [.text("see "), .mention(m), .text(" now")])
        #expect(SessionMentions.removing("+usage-pane-charts", from: "see +usage-pane-charts now") == "see now")
    }

    @Test func aSessionGoesAsItsLastReplyAndItsFiles() {
        var s = session("Usage pane charts")
        s.messages = [AgentMessage(role: .user, text: "chart it"),
                      AgentMessage(role: .tool, text: "", tool: ToolRecord(id: "1", kind: .edit, label: "Edit · UsagePane.swift", detail: "/w/luna/UsagePane.swift")),
                      AgentMessage(role: .tool, text: "", tool: ToolRecord(id: "2", kind: .edit, label: "Edit · UsagePane.swift", detail: "/w/luna/UsagePane.swift")),
                      AgentMessage(role: .tool, text: "", tool: ToolRecord(id: "3", kind: .read, label: "Read · README.md", detail: "/w/luna/README.md")),
                      AgentMessage(role: .assistant, text: "First draft."),
                      AgentMessage(role: .assistant, text: "The charts are in.")]
        let text = SessionMentions.context(session: s)
        #expect(text.contains("Usage pane charts"))
        #expect(text.contains("Last reply:\nThe charts are in."))
        #expect(!text.contains("First draft."), "only the last reply")
        #expect(text.contains("Files changed: /w/luna/UsagePane.swift"))
        #expect(!text.contains("README"), "a read changes nothing")
    }

    @Test func aSessionWithNoReplySaysSo() {
        #expect(SessionMentions.context(session: session("Fresh")).contains("No reply yet."))
    }

    @Test func hashMPointsAtAnEarlierPrompt() {
        let a = AgentMessage(role: .user, text: "Fix the routing test")
        let b = AgentMessage(role: .user, text: "Then the notch")
        let messages = [a, AgentMessage(role: .assistant, text: "ok"), b]
        #expect(SessionMentions.messageReferences(in: "keeping #M2 and #M1, not #M9 or #Mx") == [2, 1, 9])
        let block = SessionMentions.context(references: [2, 1, 9], messages: messages, tokens: 1500)
        #expect(block.contains("#M2: Then the notch"))
        #expect(block.contains("#M1: Fix the routing test"))
        #expect(!block.contains("#M9"), "a number with no prompt says nothing")
        #expect(SessionMentions.context(references: [], messages: messages, tokens: 1500).isEmpty)
    }
}
