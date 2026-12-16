import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign

/// ↑ in an empty composer brings back what you sent, newest first; ↓ goes forward; esc puts your draft back.
struct PromptRecallTests {
    private func prompt(_ text: String, at t: TimeInterval) -> AgentMessage {
        var m = AgentMessage(role: .user, text: text)
        m.sentAt = Date(timeIntervalSinceReferenceDate: t)
        return m
    }

    private var history: [SentPrompt] {
        let a = prompt("one", at: 100), r = AgentMessage(role: .assistant, text: "ok"), b = prompt("two", at: 300)
        let queued = AgentMessage(role: .user, text: "later", waiting: .queued)
        let rewound = SentPrompt(text: "gone", sentAt: Date(timeIntervalSinceReferenceDate: 200), rewound: true)
        return SentPrompt.history([a, r, b, queued], rewound: [rewound])
    }

    @Test func theHistoryIsNewestFirstWithRewoundPromptsAndNoQueuedOnes() {
        #expect(history.map(\.text) == ["two", "gone", "one"])
        #expect(history.map(\.rewound) == [false, true, false])
        #expect(history.first?.number == 2, "a prompt still in the thread keeps its #M")
        #expect(history[1].number == nil, "a rewound one has none")
    }

    @Test func upStartsOnlyInAnEmptyBox() {
        var recall = PromptRecall()
        #expect(recall.up(history, draft: "half typed") == nil)
        #expect(recall.up(history, draft: "   ") == "two", "blanks count as empty")
    }

    @Test func upStepsBackAndDownForwardPastTheNewestRestoresTheDraft() {
        var recall = PromptRecall()
        #expect(recall.up(history, draft: "") == "two")
        #expect(recall.up(history, draft: "two") == "gone", "a box still showing a recalled prompt steps on")
        #expect(recall.up(history, draft: "gone") == "one")
        #expect(recall.up(history, draft: "one") == "one", "the oldest stays")
        #expect(recall.down(history, draft: "one") == "gone")
        #expect(recall.down(history, draft: "gone") == "two")
        #expect(recall.down(history, draft: "two") == "", "past the newest, the draft as it was")
        #expect(!recall.isRecalling)
    }

    @Test func editingARecalledPromptMakesItYours() {
        var recall = PromptRecall()
        _ = recall.up(history, draft: "")
        #expect(recall.up(history, draft: "two, and more") == nil, "an edited box is a draft again")
        #expect(!recall.isRecalling)
    }

    @Test func escPutsTheDraftBack() {
        var recall = PromptRecall()
        _ = recall.up(history, draft: "")
        _ = recall.up(history, draft: "two")
        #expect(recall.escape(draft: "gone") == "")
        #expect(!recall.isRecalling)
        #expect(recall.escape(draft: "") == nil, "not recalling: esc is someone else's")
    }

    @Test func downOutsideARecallIsNotTaken() {
        var recall = PromptRecall()
        #expect(recall.down(history, draft: "") == nil)
    }

    @Test func nothingSentNothingRecalled() {
        var recall = PromptRecall()
        #expect(recall.up([], draft: "") == nil)
    }

    @Test func theCaptionNamesThePlaceAndTheTime() {
        var recall = PromptRecall()
        _ = recall.up(history, draft: "")
        let caption = recall.caption(history, draft: "two")
        #expect(caption?.hasPrefix("1 of 3 · sent ") == true)
        #expect(caption?.hasSuffix(" in this session") == true)
        _ = recall.up(history, draft: "two")
        #expect(recall.caption(history, draft: "gone")?.contains("rewound") == true)
        #expect(recall.caption(history, draft: "edited") == nil, "an edited box has no caption")
    }

    @Test func onlyAPlainArrowRecalls() {
        #expect(PromptRecall.takes(modifiers: []))
        #expect(!PromptRecall.takes(modifiers: [.option]), "⌥↑ is the thread's")
        #expect(!PromptRecall.takes(modifiers: [.command]))
    }
}

/// What a rewind drops is kept beside the session, and a relaunch keeps it.
@MainActor
struct RewoundPromptTests {
    @Test func aRewindKeepsThePromptsItDrops() {
        let a = AgentMessage(role: .user, text: "one"), r = AgentMessage(role: .assistant, text: "ok")
        let b = AgentMessage(role: .user, text: "two"), c = AgentMessage(role: .user, text: "three")
        let dropped = SentPrompt.dropped(by: b.id, in: [a, r, b, c])
        #expect(dropped.map(\.text) == ["two", "three"])
        #expect(dropped.allSatisfy { $0.rewound })
    }

    @Test func aRelaunchKeepsTheRewoundPrompts() throws {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        s.rewound = [SentPrompt(text: "gone", sentAt: Date(timeIntervalSinceReferenceDate: 5), rewound: true)]
        let data = try JSONEncoder().encode(SavedSession(s))
        let back = try #require(try JSONDecoder().decode(SavedSession.self, from: data).session)
        #expect(back.rewound.map(\.text) == ["gone"])
    }
}
