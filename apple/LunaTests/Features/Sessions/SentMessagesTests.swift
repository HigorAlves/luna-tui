import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Sent messages: what you sent in this session, or in every session, newest first, found by its words;
/// Jump goes to it in its thread, Put back fills the composer. Nothing is sent from the list.
@MainActor
struct SentMessagesTests {
    private func prompt(_ text: String, at t: TimeInterval) -> AgentMessage {
        var m = AgentMessage(role: .user, text: text)
        m.sentAt = Date(timeIntervalSinceReferenceDate: t)
        return m
    }

    private func session(_ title: String, _ messages: [AgentMessage], rewound: [SentPrompt] = []) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"), title: title)
        s.messages = messages
        s.rewound = rewound
        return s
    }

    @Test func thisSessionsPromptsNewestFirst() {
        let a = session("Routing", [prompt("one", at: 10), AgentMessage(role: .assistant, text: "ok"), prompt("two", at: 30)],
                        rewound: [SentPrompt(text: "gone", sentAt: Date(timeIntervalSinceReferenceDate: 20), rewound: true)])
        let b = session("Usage", [prompt("elsewhere", at: 40)])
        let rows = SentMessages.rows([a, b], current: a.id, scope: .session, query: "")
        #expect(rows.map(\.prompt.text) == ["two", "gone", "one"])
        #expect(rows.allSatisfy { $0.session == a.id })
    }

    @Test func allSessionsMergeByTime() {
        let a = session("Routing", [prompt("one", at: 10), prompt("two", at: 30)])
        let b = session("Usage", [prompt("elsewhere", at: 20)])
        let rows = SentMessages.rows([a, b], current: a.id, scope: .all, query: "")
        #expect(rows.map(\.prompt.text) == ["two", "elsewhere", "one"])
        #expect(rows[1].sessionTitle == "Usage")
    }

    @Test func wordsFilterCaseBlind() {
        let a = session("Routing", [prompt("Fix the failing routing test", at: 10), prompt("Run the mod tests", at: 20)])
        let rows = SentMessages.rows([a], current: a.id, scope: .session, query: "ROUTING")
        #expect(rows.map(\.prompt.text) == ["Fix the failing routing test"])
    }

    @Test func noSessionMeansNothingInThisSession() {
        let a = session("Routing", [prompt("one", at: 10)])
        #expect(SentMessages.rows([a], current: nil, scope: .session, query: "").isEmpty)
    }

    @Test func aRowSaysItsNumberTimeAndLength() {
        let long = SentPrompt(text: (1...38).map { "line \($0)" }.joined(separator: "\n"),
                              sentAt: Date(timeIntervalSinceReferenceDate: 10), number: 1)
        let meta = SentMessages.meta(long, title: nil)
        #expect(meta.hasPrefix("#M1 · "))
        #expect(meta.hasSuffix(" · 38 lines"))
        let short = SentPrompt(text: "one line", sentAt: nil, number: 2)
        #expect(SentMessages.meta(short, title: nil) == "#M2", "one line says no count")
        let gone = SentPrompt(text: "x", sentAt: nil, rewound: true)
        #expect(SentMessages.meta(gone, title: nil) == "Rewound")
        #expect(SentMessages.meta(short, title: "Usage") == "Usage · #M2", "in All, the session leads")
    }

    @Test func aRowShowsItsFirstLine() {
        #expect(SentMessages.firstLine("\n  When I answer\nin the terminal") == "When I answer")
    }

    @Test func onlyAPromptStillInTheThreadCanBeJumpedTo() {
        #expect(SentMessages.canJump(SentPrompt(text: "x", sentAt: nil, number: 3)))
        #expect(!SentMessages.canJump(SentPrompt(text: "x", sentAt: nil, rewound: true)))
    }
}
