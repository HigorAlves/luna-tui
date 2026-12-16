import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A question's pick (Labs: Session tools): the agent's own recommended
/// option, the detail and preview each option carries, and the pill that
/// says one is waiting out of view.
struct QuestionPickTests {
    private func item(_ labels: [String], recommended: Int? = nil, defaults: [Bool] = [], previews: [String] = [],
                      multi: Bool = false) -> PendingQuestion.Item {
        PendingQuestion.Item(header: "Leaving", question: "How should it leave?", options: labels, multiSelect: multi,
                             descriptions: labels.map { "About \($0)" }, previews: previews, recommended: recommended, defaults: defaults)
    }

    @Test func anOptionLabelledRecommendedIsThePick() {
        let q = PendingQuestion(sessionId: "s", items: [item(["Leave it", "Fade it out (Recommended)", "Say so"])])
        #expect(QuestionPick.pick(q) == 1)
        #expect(QuestionPick.label("Fade it out (Recommended)") == "Fade it out", "shown without the word")
        #expect(QuestionPick.label("Fade it out (recommended) ") == "Fade it out")
        #expect(QuestionPick.label("Leave it") == "Leave it")
    }

    @Test func theAgentsOwnIndexOrDefaultIsThePick() {
        // Codex marks its default option; a question may name its recommended index.
        let codex = PendingQuestion(sessionId: "s", items: [item(["A", "B", "C"], defaults: [false, false, true])])
        #expect(QuestionPick.pick(codex) == 2)
        let indexed = PendingQuestion(sessionId: "s", items: [item(["A", "B (Recommended)"], recommended: 0)])
        #expect(QuestionPick.pick(indexed) == 0, "the index the agent named wins")
        let outOfRange = PendingQuestion(sessionId: "s", items: [item(["A", "B"], recommended: 7)])
        #expect(QuestionPick.pick(outOfRange) == nil)
        let none = PendingQuestion(sessionId: "s", items: [item(["A", "B"])])
        #expect(QuestionPick.pick(none) == nil)
    }

    @Test func returnTakesThePickWithItsOwnLabel() {
        let q = PendingQuestion(sessionId: "s", items: [item(["Leave it", "Fade it out (Recommended)"])])
        #expect(QuestionPick.onReturn(q) == "Fade it out (Recommended)", "the agent reads back the label it wrote")
        let multi = PendingQuestion(sessionId: "s", items: [item(["A (Recommended)", "B"], multi: true)])
        #expect(QuestionPick.onReturn(multi) == nil, "several to tick: ↩ answers nothing")
        let none = PendingQuestion(sessionId: "s", items: [item(["A", "B"])])
        #expect(QuestionPick.onReturn(none) == nil)
    }

    @Test func aPreviewShowsOnlyWhenTheOptionCarriesOne() {
        let q = PendingQuestion(sessionId: "s", items: [item(["A (Recommended)", "B"], previews: ["+--+\n|A |\n+--+", ""])])
        #expect(QuestionPick.preview(q, option: 0) == "+--+\n|A |\n+--+")
        #expect(QuestionPick.preview(q, option: 1) == nil, "an empty one is none")
        #expect(QuestionPick.preview(q, option: 5) == nil)
        #expect(QuestionPick.detail(q, option: 1) == "About B")
        let bare = PendingQuestion(sessionId: "s", header: "H", question: "Q", options: ["A"])
        #expect(QuestionPick.preview(bare, option: 0) == nil)
        #expect(QuestionPick.detail(bare, option: 0) == nil)
        // The preview shown with nothing hovered is the pick's.
        #expect(QuestionPick.previewed(q, hovered: nil) == 0)
        #expect(QuestionPick.previewed(q, hovered: 1) == 1)
    }

    @Test func forLaterKeepsTheNotchShut() {
        #expect(QuestionPick.opensNotch("q1", later: []))
        #expect(!QuestionPick.opensNotch("q1", later: ["q1"]))
        #expect(QuestionPick.opensNotch("q2", later: ["q1"]))
    }

    @Test func thePillSaysWhereTheOpenQuestionIs() {
        #expect(QuestionPick.pill(open: 0, above: true) == nil)
        #expect(QuestionPick.pill(open: 1, above: true) == "1 open question above")
        #expect(QuestionPick.pill(open: 2, above: false) == "2 open questions below")
    }

    @Test func aQuestionsOptionsAreReadWithTheirDetail() {
        let payload: [String: Any] = ["tool_input": ["questions": [[
            "question": "Which?", "header": "Pick",
            "options": [["label": "One", "description": "the first", "preview": "box"],
                        ["label": "Two (Recommended)", "description": "the second"]]]]]]
        let q = HookServer.parseQuestion(from: payload, sessionId: "s")
        #expect(q?.options == ["One", "Two (Recommended)"], "labels as they were: the notch's card is unchanged")
        #expect(q.flatMap { QuestionPick.detail($0, option: 0) } == "the first")
        #expect(q.flatMap { QuestionPick.preview($0, option: 0) } == "box")
        #expect(q.flatMap(QuestionPick.pick) == 1)
    }

    @Test func codexsDefaultReachesTheCard() {
        let ask = CodexAsk(id: 4, kind: .question, params: ["questions": .array([.object([
            "id": .string("q"), "question": .string("Which?"), "header": .string("Pick"),
            "options": .array([.object(["label": .string("A"), "description": .string("first")]),
                               .object(["label": .string("B"), "isDefault": .bool(true)])])])])])
        let q = HookServer.parseQuestion(from: ask.payload(sessionId: "t", cwd: "/tmp"), sessionId: "t")
        #expect(q.flatMap(QuestionPick.pick) == 1)
        #expect(q.flatMap { QuestionPick.detail($0, option: 0) } == "first")
    }
}
