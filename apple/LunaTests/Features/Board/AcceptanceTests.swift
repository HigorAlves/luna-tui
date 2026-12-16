import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Acceptance criteria: their own list, the brief's Acceptance, what Apple
/// Intelligence is asked and how what it writes is cleaned.
struct AcceptanceTests {
    private func task() -> BoardTask {
        var t = BoardTask(number: 1, title: "Today tab layout", brief: "Read height, the buddy on the rail.", columnId: BoardStage.plan.rawValue, order: 1)
        t.checklist = [BoardCheck(text: "draw the rows")]
        t.acceptance = [BoardCheck(text: "Three rows fit at 248"), BoardCheck(text: "Capture opens on its own", done: true)]
        return t
    }

    @Test func theBriefHasTheCriteriaThenTheSubtasks() {
        #expect(BoardLogic.briefPrompt(for: task()) == """
        Today tab layout

        Read height, the buddy on the rail.

        Acceptance:
        - [ ] Three rows fit at 248
        - [x] Capture opens on its own

        Subtasks:
        - [ ] draw the rows
        """)
        var none = task(); none.acceptance = []
        #expect(BoardLogic.briefPrompt(for: none).hasSuffix("Acceptance:\n- [ ] draw the rows"), "with no criteria the subtasks stand for them, as before")
    }

    @Test func recipesCanNameTheCriteria() {
        #expect(HarnessRecipe.placeholders.contains("task.acceptance") && HarnessRecipe.placeholders.contains("task.description"))
        var b = Board(); b.tasks = [task()]
        let v = HarnessPrompt.values(task: task(), board: b)
        #expect(v["task.acceptance"] == "- [ ] Three rows fit at 248\n- [x] Capture opens on its own")
        #expect(v["task.description"] == "Read height, the buddy on the rail.")
    }

    @Test func theModelIsToldTheTaskAndItsCriteriaAreCleaned() {
        let p = AcceptanceWriter.prompt(for: task())
        #expect(p.contains("Title: Today tab layout") && p.contains("Description:\nRead height") && p.contains("- draw the rows"))
        #expect(AcceptanceWriter.clean(["- Three rows fit", "1. Capture opens", "  ", "three rows fit", "• [ ] Esc closes it"])
                == ["Three rows fit", "Capture opens", "Esc closes it"], "marks gone, blanks and repeats dropped")
        #expect(AcceptanceWriter.clean((1...12).map { "Criterion \($0) holds" }).count == 8, "eight at most")
    }

    @Test func estimatesReadTheDescriptionAndTheCriteria() {
        let d = PlanSuggestions.describe(task(), number: 3)
        #expect(d == "3. Today tab layout\n   Description: Read height, the buddy on the rail.\n   Acceptance: Three rows fit at 248; Capture opens on its own\n   Subtasks: 1")
        var long = task(); long.brief = String(repeating: "x", count: 900); long.acceptance = []; long.checklist = []
        let cut = PlanSuggestions.describe(long, number: 1)
        #expect(cut.hasSuffix("…") && cut.count < 450 && !cut.contains("Acceptance"), "the start of a long description, nothing that isn't there")
        #expect(PlanSuggestions.describe(BoardTask(number: 0, title: "Buy milk", columnId: BoardStage.plan.rawValue, order: 1), number: 2) == "2. Buy milk")
    }

    @Test func aTaskSavedBeforeCriteriaLoadsWithNone() throws {
        let json = #"{"id":"6BA7B810-9DAD-11D1-80B4-00C04FD430C8","title":"T"}"#
        let t = try JSONDecoder().decode(BoardTask.self, from: Data(json.utf8))
        #expect(t.acceptance.isEmpty)
    }
}
