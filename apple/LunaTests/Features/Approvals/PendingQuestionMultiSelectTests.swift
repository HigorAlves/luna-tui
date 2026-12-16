import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A question that takes several options: picked in any order, sent in the
/// options' order, one answer per question as Claude Code reads it back.
struct PendingQuestionMultiSelectTests {
    private var question: PendingQuestion {
        PendingQuestion(sessionId: "s", items: [
            .init(header: "Stack", question: "Which parts?", options: ["API", "Web", "iOS"], multiSelect: true),
            .init(header: "Ship", question: "When?", options: ["Now", "Later"]),
        ])
    }

    @Test func theCurrentItemSaysWhetherItTakesSeveral() {
        var q = question
        #expect(q.multiSelect)
        q.record("API")
        #expect(!q.multiSelect)
    }

    @Test func picksAreSentInTheOptionsOrder() {
        let q = question
        #expect(q.answer(picking: ["iOS", "API"]) == "API, iOS")
        #expect(q.answer(picking: ["Web"]) == "Web")
    }

    @Test func aTypedOtherFollowsThePicks() {
        let q = question
        #expect(q.answer(picking: ["Web"], other: "  Watch ") == "Web, Watch")
        #expect(q.answer(picking: [], other: "Watch") == "Watch")
    }

    @Test func nothingPickedIsNoAnswer() {
        #expect(question.answer(picking: [], other: "  ") == nil)
    }

    @Test func eachStepHasItsOwnPicks() {
        var q = question
        let first = q.stepId
        q.record("API")
        #expect(q.stepId != first, "the next question starts with nothing ticked")
    }
}
