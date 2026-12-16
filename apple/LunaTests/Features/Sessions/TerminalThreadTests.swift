import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A terminal session's thread is read from what the mod already reports.
struct TerminalThreadTests {
    @Test func stepsSitAfterThePromptTheyBelongTo() {
        let t0 = Date(timeIntervalSince1970: 100)
        let conversation = [ConversationMessage(id: "u1", role: .user, text: "fix it", timestamp: t0),
                            ConversationMessage(id: "a1", role: .assistant, text: "Fixed.", timestamp: t0 + 30)]
        let lines = TerminalThread.lines(conversation: conversation, steps: ["Read · a.swift", "Edit · a.swift"], turnStepStart: 0)
        #expect(lines.map(\.text) == ["fix it", "Read · a.swift", "Edit · a.swift", "Fixed."])
        #expect(lines.map(\.role) == [.user, .tool, .tool, .assistant])
        #expect(lines[1].tool?.finished == true)
    }

    @Test func onlyThisTurnsStepsShow() {
        let t0 = Date(timeIntervalSince1970: 100)
        let conversation = [ConversationMessage(id: "u1", role: .user, text: "one", timestamp: t0),
                            ConversationMessage(id: "a1", role: .assistant, text: "A", timestamp: t0 + 1),
                            ConversationMessage(id: "u2", role: .user, text: "two", timestamp: t0 + 2)]
        let lines = TerminalThread.lines(conversation: conversation, steps: ["old", "Run · ls"], turnStepStart: 1)
        #expect(lines.map(\.text) == ["one", "A", "two", "Run · ls"])
    }

    @Test func noConversationStillShowsTheSteps() {
        let lines = TerminalThread.lines(conversation: [], steps: ["Run · ls"], turnStepStart: nil)
        #expect(lines.map(\.text) == ["Run · ls"])
    }
}
