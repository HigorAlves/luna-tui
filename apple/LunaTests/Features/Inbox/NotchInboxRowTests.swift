import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A row's one button: "Answer…" opens the card; a question the notch can't
/// answer acts on its button ("Open session ↗"), never opens a card.
@Suite
struct NotchInboxRowTests {
    @Test func theButtonActsUnlessItIsAnswer() throws {
        var q = PendingQuestion(sessionId: "s", header: "h", question: "Which?", options: ["a"])
        let seen = InboxQueue.Entry(id: "question-x", kind: .question, since: Date(), question: q)
        let b = try #require(NotchInboxRow.action(seen))
        #expect(b.action == .openSession)
        #expect(!NotchInboxRow.opensCard(b))
        q.answerable = true
        let held = InboxQueue.Entry(id: "question-y", kind: .question, since: Date(), question: q)
        #expect(NotchInboxRow.opensCard(try #require(NotchInboxRow.action(held))))
    }
}
