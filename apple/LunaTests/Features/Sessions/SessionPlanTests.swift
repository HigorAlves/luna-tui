import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign

/// The agent's plan from each engine, and what the strip says of it.
struct SessionPlanTests {
    @Test func claudesTodosKeepTheStepUnderWay() {
        let steps = SessionPlan.fromTodos([
            ["content": "Read the store", "status": "completed", "activeForm": "Reading the store"],
            ["content": "Write the store", "status": "in_progress", "activeForm": "Writing the store"],
            ["content": "Test it", "status": "pending", "activeForm": "Testing it"],
        ])
        #expect(steps.map(\.status) == [.done, .active, .pending])
        #expect(steps[1].text == "Writing the store", "the step under way reads as it is done")
        #expect(SessionPlan.place(steps) == "2 of 3")
        #expect(SessionPlan.done(steps) == 1)
    }

    @Test func codexsPlanReadsTheSame() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data(#"[{"step":"a","status":"completed"},{"step":"b","status":"inProgress"},{"step":"c","status":"pending"}]"#.utf8))
        let steps = SessionPlan.fromCodex(json)
        #expect(steps.map(\.status) == [.done, .active, .pending])
        #expect(SessionPlan.current(steps)?.step.text == "b")
    }

    @Test func applesChecklistMarksTheFirstOpenStepUnderWay() {
        let steps = SessionPlan.fromChecklist("Plan:\n- [x] read the file\n- [ ] edit it\n- [ ] check it\n\nStarting.")
        #expect(steps.map(\.status) == [.done, .active, .pending])
        #expect(SessionPlan.fromChecklist("- [ ] only one").isEmpty, "one box is no plan")
        #expect(SessionPlan.fromChecklist("no list").isEmpty)
    }

    @Test func aFinishedPlanLeadsWithItsLastStep() {
        let steps = [PlanStep(text: "a", status: .done), PlanStep(text: "b", status: .done)]
        #expect(SessionPlan.place(steps) == "2 of 2")
        #expect(SessionPlan.current([]) == nil)
    }
}
