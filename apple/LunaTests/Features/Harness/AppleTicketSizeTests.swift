import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Whether a ticket looks too big for Apple Intelligence, said in the
/// study's words, and what Start does with it under each Bigger tickets
/// setting.
struct AppleTicketSizeTests {
    private func task(subtasks: Int = 0, criteria: Int = 0, brief: String = "") -> BoardTask {
        var t = BoardTask(number: 41, title: "Move the board onto eight stages", brief: brief, columnId: BoardStage.plan.rawValue, order: 0)
        t.checklist = (0..<subtasks).map { BoardCheck(text: "step \($0)") }
        t.acceptance = (0..<criteria).map { BoardCheck(text: "true \($0)") }
        return t
    }

    private let plain = HarnessRecipe.builtIns[0]
    private let orc = HarnessRecipe(id: "plugin.orc", name: "orc flow", agent: .claudeCode,
                                    start: "/orc:flow {{task.brief}} — plan it, build it, then open a pull request",
                                    phases: ["plan", "build", "qa", "ship"], source: .plugin("orc"))

    @Test func theStudysTwoReasons() throws {
        let reasons = try #require(AppleTicketSize.looksBig(task: task(subtasks: 6, criteria: 4), recipe: orc))
        #expect(reasons == ["6 subtasks and 4 acceptance criteria", "Its recipe, orc flow, plans and opens a pull request"])
    }

    @Test func aSmallTicketLooksSmall() {
        #expect(AppleTicketSize.looksBig(task: task(subtasks: 3, criteria: 3, brief: "Fix the typo in the README."), recipe: plain) == nil)
        #expect(AppleTicketSize.looksBig(task: task(), recipe: plain) == nil, "the built-in recipe sends the ticket as it is")
    }

    @Test func eachReasonOnItsOwn() {
        #expect(AppleTicketSize.looksBig(task: task(subtasks: 4), recipe: plain) == ["4 subtasks"])
        #expect(AppleTicketSize.looksBig(task: task(subtasks: 1, criteria: 5), recipe: plain) == ["1 subtask and 5 acceptance criteria"])
        let long = String(repeating: "word ", count: 300)
        #expect(AppleTicketSize.looksBig(task: task(brief: long), recipe: plain) == ["A long description: 300 words"])
        let planner = HarnessRecipe(id: "user.p", name: "Planner", agent: .claudeCode, start: "Write a plan for {{task.title}}")
        #expect(AppleTicketSize.recipeReach(planner) == "plans its work")
        let shipper = HarnessRecipe(id: "user.s", name: "Shipper", agent: .codex, start: "Fix it and gh pr create")
        #expect(AppleTicketSize.recipeReach(shipper) == "opens a pull request")
        let neither = HarnessRecipe(id: "user.n", name: "Explainer", agent: .claudeCode, start: "Explain {{task.title}}, and print a summary")
        #expect(AppleTicketSize.recipeReach(neither) == nil, "\"print\" is not \"pr\"")
    }

    @Test func theThreeSettings() {
        let big = task(subtasks: 6, criteria: 4)
        var s = HarnessSettings()
        s.startOn = .apple
        s.biggerTickets = .ask
        s.biggerTicketsOffer = .codex
        #expect(AppleStartGate.decide(task: big, recipe: orc, settings: s) == .ask(["6 subtasks and 4 acceptance criteria", "Its recipe, orc flow, plans and opens a pull request"], offer: .codex))
        s.biggerTickets = .startAnyway
        guard case .startNoting(let reasons) = AppleStartGate.decide(task: big, recipe: orc, settings: s) else { Issue.record("not noted"); return }
        #expect(AppleStartGate.note(reasons) == "Started on Apple Intelligence though it looks big: 6 subtasks and 4 acceptance criteria; its recipe, orc flow, plans and opens a pull request.")
        s.biggerTickets = .neverAsk
        #expect(AppleStartGate.decide(task: big, recipe: orc, settings: s) == .start, "never asked: not even looked at")
        s.biggerTickets = .ask
        #expect(AppleStartGate.decide(task: task(), recipe: plain, settings: s) == .start, "a small ticket starts as any other")
        s.biggerTicketsOffer = .apple
        #expect(AppleStartGate.decide(task: big, recipe: orc, settings: s) == .ask(["6 subtasks and 4 acceptance criteria", "Its recipe, orc flow, plans and opens a pull request"], offer: .claudeCode),
                "the offer is never Apple itself")
    }

    @Test func theQuestionsWords() {
        #expect(AppleStartQuestion.title == "This ticket may be too much for Apple Intelligence")
        #expect(AppleStartQuestion.anyway == "Start on Apple anyway")
        #expect(AppleStartQuestion.runOn(.claudeCode) == "Run on Claude Code")
    }

    @Test func theTableSaysWhatEachIsGoodAt() {
        #expect(HarnessStrengths.columns == ["Claude", "Codex", "Apple"])
        #expect(HarnessStrengths.rows.count == 7)
        #expect(HarnessStrengths.rows.allSatisfy { $0.cells.count == 3 })
        let apple = HarnessStrengths.rows.map { $0.cells[2].text }
        #expect(apple == ["Good", "Fine, check it", "Not suited", "Not suited", "Small ones", "Yes", "Free"])
        #expect(HarnessStrengths.rows.first?.cells[2].tone == .good, "what Apple does well is said too")
    }
}
