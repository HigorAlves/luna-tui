import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// What Apple's model is told when it edits. The model itself never runs in
/// the test host: every call there throws before a session exists.
@MainActor
struct WritingModelTests {
    let english = WritingContext(language: "en", englishVariant: .us, engine: .onDevice)

    @Test func noModelRunsInTheTestHost() async {
        let model = AppleWritingModel()
        await #expect(throws: ChatEngineError.noModelInTests) { try await model.correct("teh text", context: english) }
        await #expect(throws: ChatEngineError.noModelInTests) {
            try await model.rewrite("hi", tone: .shorter, target: nil, context: english)
        }
        await #expect(throws: ChatEngineError.noModelInTests) { try await model.tidy("um hi", context: english) }
        await #expect(throws: ChatEngineError.noModelInTests) {
            try await model.explain([("teh", "the")], in: "teh text", context: english)
        }
        #expect(model.sessionsMade == 0)
    }

    @Test func proofreadingKeepsTheWordsAndTheLanguage() {
        let pt = AppleWritingModel.proofreadInstructions(WritingContext(language: "pt", englishVariant: .us, engine: .onDevice))
        #expect(pt.contains("Portuguese"))
        #expect(pt.contains("exact words"))
        #expect(pt.contains("do not rephrase"))
        #expect(pt.contains("never translate"))
        #expect(!pt.contains("spelling: American"))
        let uk = AppleWritingModel.proofreadInstructions(WritingContext(language: "en", englishVariant: .uk, engine: .onDevice))
        #expect(uk.contains("British"))
    }

    @Test func rewritesMayNotAddFacts() {
        let text = AppleWritingModel.rewriteInstructions(tone: .professional, target: nil, context: english)
        #expect(text.contains(Tone.professional.instruction))
        #expect(text.contains("Never add names, numbers, dates"))
        let translate = AppleWritingModel.rewriteInstructions(tone: .translate, target: "pt", context: english)
        #expect(translate.contains("Portuguese"))
        #expect(translate.contains("native speaker"))
    }

    @Test func tidyingKeepsTheWords() {
        let text = AppleWritingModel.tidyInstructions(english)
        #expect(text.contains("Keep every other word"))
    }

    @Test func theChangesAreNumberedForTheirReasons() {
        let prompt = AppleWritingModel.explainPrompt([("of", "have"), ("i", "I")], in: "it should of been, i think")
        #expect(prompt.contains("1. \"of\" → \"have\""))
        #expect(prompt.contains("2. \"i\" → \"I\""))
        #expect(prompt.hasPrefix("Text: it should of been, i think"))
    }

    @Test func everyKindMapsBothWays() {
        for kind in ProofreadKind.allCases {
            #expect(FixKind(rawValue: kind.rawValue) != nil)
        }
        #expect(ProofreadKind.allCases.count == FixKind.allCases.count)
    }
}
