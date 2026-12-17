import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The mic in a question's Something else: what you say goes into that field only; nothing answers until ↩.
struct QuestionDictationTests {
    @Test func theMicShowsOnlyWhereWordsCanBeTyped() {
        #expect(QuestionCard.offersMic(allowsFreeText: true, dictation: true))
        #expect(!QuestionCard.offersMic(allowsFreeText: false, dictation: true), "options only: nothing to type into")
        #expect(!QuestionCard.offersMic(allowsFreeText: true, dictation: false), "Session tools off: as before")
    }

    @Test func whatWasSaidJoinsTheFieldAndSendsNothing() {
        let after = QuestionCard.dictated("Use the", said: " staging bucket ")
        #expect(after.field == "Use the staging bucket")
        #expect(!after.answers, "the answer goes only on ↩ or Answer")
        #expect(QuestionCard.dictated("", said: "   ").field == "", "silence adds nothing")
    }

    @Test func theFieldSaysItIsListening() {
        #expect(QuestionCard.placeholder(listening: false) == "Something else…")
        #expect(QuestionCard.placeholder(listening: true) == "Listening…")
    }
}
