import Foundation
import Testing
@testable import LunaMachine

/// The detail a page test builds on.
enum TicketSectionTests {
    static func detail(_ ticket: [String: WireValue] = [:], _ parts: [String: WireValue] = [:]) -> TicketDetail {
        try! WireValue.object(["task": TicketFixture.wire(ticket), "stageRuns": [], "approvals": [], "events": [], "artifacts": []].merging(parts) { $1 }).decoded()
    }
}

struct TicketWordsTests {
    private func question(_ state: String, _ requested: WireValue = [:], _ more: [String: WireValue] = [:]) -> String? {
        TicketWords.question(TicketFixture.ticket(["state": .string(state), "waitingOnYou": true, "gate": ["id": "g", "state": .string(state), "requested": requested]].merging(more) { $1 }))
    }

    @Test func aGateSaysWhatItAsks() {
        #expect(question("awaiting_approval") == "Approve the plan?")
        #expect(question("awaiting_approval", ["risk": ["level": "high"]]) == "Approve the plan? · 1 of 2 approvers")
        #expect(question("awaiting_approval", ["approvalRule": ["needed": 2], "approvers": ["ana"]]) == "Approve the plan? · 2 of 2 approvers")
        #expect(question("awaiting_approval", ["outcome": "split", "split": ["children": [[:], [:]], "via": "tickets"]]) == "Approve the split (2 tickets)?")
        #expect(question("awaiting_approval", ["outcome": "archive"]) == "Archive this ticket?")
        #expect(question("awaiting_answers", ["questions": [["question": "Which?"]]]) == "Answer 1 question")
        #expect(question("awaiting_setup", ["kind": "dedup"]) == "Is this a duplicate?")
        #expect(question("awaiting_design", ["design": ["parity": ["counts": ["blocker": 1, "nit": 2]]]]) == "Sign off the design? · 3 open")
        #expect(question("awaiting_ship", [:], ["route": "review"]) == "Post the verdict?")
        #expect(question("awaiting_ship", ["gate": "ship_approval", "risk": "high"]) == "Approve the release? · high risk")
        #expect(question("implementing") == nil)
        #expect(question("awaiting_ship", [:], ["waitingOnYou": false]) == nil, "it doesn't wait on you")
    }

    @Test func anUnknownReasonIsStillWords() {
        #expect(TicketWords.escalation("plan_wrong") == "the plan is wrong")
        #expect(TicketWords.escalation("new_reason_here") == "new reason here" && TicketWords.state("new_state") == "new state")
    }
}

struct TicketPagesTests {
    private func gate(_ kind: String, _ requested: WireValue, decision: WireValue = nil, more: [String: WireValue] = [:]) -> WireValue {
        .object(["id": "g", "kind": .string(kind), "requested": requested, "decision": decision].merging(more) { $1 })
    }
    private func detail(_ ticket: [String: WireValue], _ parts: [String: WireValue]) -> TicketDetail { TicketSectionTests.detail(ticket, parts) }

    private let plan: WireValue = [
        "brief": "Keep the row.", "criteria": ["The row comes back", "It is quick"],
        "plan": ["acceptance_criteria": [["id": "C1", "text": "The row comes back"], ["id": "C2", "text": "It is quick"]],
                 "steps": [["description": "Store the id", "est_loc": 40, "files": ["a.swift", "b.swift"]]], "out_of_scope": ["iOS"], "rollback": "Revert"],
        "coverageReport": ["gaps": ["C2"], "untestable": []], "risk": ["level": "medium", "scores": ["blast_radius": 2, "reversibility": 1.5]],
        "verdicts": ["coverage": "flag", "plan": "proceed", "risk": "skipped"], "flagged": ["coverage", "triage.size", "over the size limit"], "planIssues": ["step 1 names no test"],
        "assumptions": ["One window"], "map": ["files": ["a.swift", ["path": "t.swift", "role": "test"]], "stale": true, "behind": 12],
        "cases": [["id": "S1", "title": "Row is there", "criterion_ref": "C1", "type": "happy", "layer": "unit", "approach": "run it"]],
    ]

    @Test func thePlansPageTiesCriteriaToScenariosAndNamesTheGaps() throws {
        let t: [String: WireValue] = ["state": "awaiting_approval", "gate": ["id": "g", "state": "awaiting_approval", "requested": plan]]
        let page = try #require(PlanPage(TicketFixture.ticket(t), detail(t, ["approvals": [gate("awaiting_approval", plan)]])))
        #expect(page.brief == "Keep the row." && page.criteria.map(\.id) == ["C1", "C2"] && page.criteria[0].scenarios.map(\.title) == ["Row is there"])
        #expect(page.gaps.map(\.text) == ["It is quick"] && page.isOpen)
        #expect(page.steps.first?.lines == 40 && page.steps.first?.files == ["a.swift", "b.swift"] && page.outOfScope == ["iOS"] && page.rollback == "Revert")
        #expect(page.risk == "medium · blast 2 · reversibility 1.5" && page.riskLevel == "medium" && page.files.map(\.role) == ["change", "test"])
        #expect(page.flags == ["Plan: step 1 names no test", "No scenario for C2: It is quick", "The code map is 12 commits behind", "Triage wasn't sure of the size", "over the size limit"])
    }

    @Test func aGapExcusedOrAPlanAnsweredIsNoGap() throws {
        var excused = plan
        if case .object(var o) = excused { o["coverageReport"] = ["gaps": ["C2"], "untestable": ["C2"]]; excused = .object(o) }
        let t: [String: WireValue] = ["state": "awaiting_approval"]
        #expect(try #require(PlanPage(TicketFixture.ticket(t), detail(t, ["approvals": [gate("awaiting_approval", excused)]]))).gaps.isEmpty)
        let done = try #require(PlanPage(TicketFixture.ticket(["state": "implementing"]), detail(["state": "implementing"], ["approvals": [gate("awaiting_approval", plan, decision: "approved")]])))
        #expect(done.gaps.isEmpty && !done.isOpen && done.history == ["approved"])
    }

    @Test func aTicketWithNoPlanHasNoPage() {
        #expect(PlanPage(TicketFixture.ticket(), detail([:], [:])) == nil)
    }

    @Test func aQuestionSaysWhatCanBePicked() {
        let page = QuestionPage(TicketFixture.ticket(["state": "awaiting_setup", "gate": ["id": "g", "state": "awaiting_setup", "requested": [
            "kind": "dedup", "candidates": [["id": "0f8c1d1e-1", "slot": 1, "title": "Same bug", "score": 0.82]], "missing": ["repository", "x"], "notes": ["n"],
            "changes": [["pack": "triage", "engine": ["from": "a", "to": "b"], "why": "cheaper"]], "rules": ["Never do it"], "sandboxBase": "node:24"]]]))
        #expect(page.title == "Is this a duplicate?" && page.candidates.first?.why == "82 % alike" && page.missing == ["which repository it is for", "more context"])
        #expect(page.changes.first?.what == "engine a → b" && page.rules == ["Never do it"] && page.baseImage == "node:24")
    }

    @Test func aStoppedTicketSaysWhyAndTheLastOfItsOutput() {
        let tail = (1...25).map { "line \($0)" }.joined(separator: "\n")
        let page = StoppedPage(TicketFixture.ticket(["state": "escalated", "reason": "Two tests fail.", "resumeTo": "verifying", "gate": ["id": "g", "state": "escalated", "requested": [
            "escalationDecision": ["reason": "flaky_tests", "confidence": 0.816, "source": "decision"], "outputTail": .string(tail), "summary": "It failed.", "auto": ["held": true]]]]))
        #expect(page.head == "Stopped · the tests are flaky" && page.sentence == "Two tests fail." && page.how == "82 % sure · judged by the escalation check")
        #expect(page.output.count == 20 && page.earlier == 5 && page.output.last == "line 25" && page.reason == "flaky_tests")
        #expect(page.resumesAt == "verifying" && page.auto && page.held)
        #expect(StoppedPage(TicketFixture.ticket(["state": "paused_rate_limit", "reason": "Until 14:00"])).head == "Paused for the usage window · Until 14:00")
    }

    @Test func nowSaysTheStageItsBudgetAndWhoHoldsIt() {
        let d = detail(["state": "implementing", "running": true], ["stageRuns": [["id": "r", "stage": "implementing", "status": "running", "engine": "claude:opus", "costUsd": 1.25, "startedAt": "s"]],
                       "buildProgress": ["scenarios": [["id": "S1", "state": "green"]], "budget": ["iterations": 3, "tokens": 1_500_000, "minutes": 12, "limits": ["max_iterations": 9, "max_tokens": 4_000_000, "max_minutes": 60]]]])
        let page = NowPage(d.task, d)
        #expect(page.title == "building" && page.engine == "claude:opus" && page.spentUsd == 1.25 && page.meters.map(\.text) == ["3 of 9", "1.5M of 4M", "12 of 60 min"])
        let held = NowPage(TicketFixture.ticket(["state": "in_session", "execution": "session", "session": ["sessionId": "s", "agent": "codex", "status": "waiting", "costUsd": 0.4]]))
        #expect(held.session?.status == .waiting && held.spentUsd == 0.4)
    }

    @Test func theResultPutsBlockersFirstAndLeavesOutWhatEnded() {
        let findings: WireValue = [["id": "f1", "title": "Nit", "severity": "nit", "path": "", "line": 0], ["id": "f2", "title": "Leak", "severity": "blocker", "path": "a.swift", "line": 3],
                                   ["id": "f3", "title": "Old", "severity": "should_fix", "path": "b", "line": 1, "resolution": ["status": "dismissed", "by": "ana"]]]
        let t: [String: WireValue] = ["state": "awaiting_ship", "waitingOnYou": true, "gate": ["id": "g", "state": "awaiting_ship", "requested": [
            "gate": "ship_approval", "question": "Safe now?", "risk": "high", "checklist": [["id": "ci", "ok": false, "detail": "red"]]]]]
        let page = ResultPage(TicketFixture.ticket(t), detail(t, ["reports": ["build": nil, "verify": ["findings": findings]], "ship": ["pr": ["number": 4, "url": "u"], "ready": true, "checklist": []],
                              "approvals": [gate("awaiting_ship", ["pack": ["diffSummary": ["what": "Keeps it", "why": "Asked"]]])]]))
        #expect(page.releaseQuestion == "Safe now?" && page.isHighRisk && page.checklist.first?.ok == false && page.what == "Keeps it" && page.why == "Asked")
        #expect(page.findings.map(\.title) == ["Leak", "Nit"] && page.findings[0].place == "a.swift:3" && page.findings[1].place == nil)
        #expect(page.settled.first?.how == "dismissed by ana" && page.pr?.number == 4 && page.isReady)
    }

    @Test func theDesignPagePutsEachFindingOnItsFrame() throws {
        let design: WireValue = ["parity": ["frames": [["frame": "F", "node": "1:2", "viewport": "desktop", "name": "Home", "status": "compared", "diffRatio": 0.031],
                                                       ["frame": "G", "node": "3:4", "name": "Empty", "status": "skipped", "reason": "no capture"]]],
                                 "findings": [["id": "d1", "title": "Wrong gap", "severity": "nit", "design": ["frame": "F", "node": "1:2", "expected": "8", "actual": "12"]],
                                              ["id": "d2", "title": "Contrast", "severity": "blocker", "design": ["element": "a"], "resolution": ["status": "waived", "by": "ana"]]]]
        let page = try #require(DesignPage(detail(["state": "awaiting_design"], ["approvals": [gate("awaiting_design", ["design": design])]])))
        #expect(page.frames.map(\.verdict) == ["compared · 3.1 % differs", "not compared: no capture"] && page.frames[0].findings.map(\.id) == ["d1"])
        #expect(page.other.map(\.settled) == ["waived by ana"] && page.isOpen)
        #expect(DesignPage(detail([:], [:])) == nil)
    }

    @Test func theEnginesAreTheTicketsStagesOnly() throws {
        let packs: [TicketPack] = try ([["id": "triage", "kind": "agent", "engines": ["default": "claude:haiku", "allowed": ["claude:haiku", "codex:sol"]], "states": ["triage"]],
                                       ["id": "foreman", "engines": ["default": "x", "allowed": ["x"]], "states": []],
                                       ["id": "implement", "engines": ["default": "claude:opus", "allowed": ["claude:opus"]], "states": ["implementing"]]] as WireValue).decoded()
        let engines: [TicketEngine] = try ([["id": "claude:haiku", "auth": "subscription", "available": true], ["id": "codex:sol", "available": false, "reason": "no login"]] as WireValue).decoded()
        let d = detail(["stages": ["triage": "codex:sol"]], ["stageRuns": [["id": "r", "stage": "triage"]]])
        let page = EnginesPage(d.task, d, packs: packs, engines: engines)
        #expect(page.rows.map(\.pack) == ["triage", "implement"])
        #expect(page.rows[0].engine == "codex:sol" && page.rows[0].isPicked && page.rows[0].isFixed && page.rows[0].choices.map(\.off) == [nil, "no login"])
        #expect(!page.rows[1].isPicked && !page.rows[1].isFixed && page.rows[1].choices.first?.off == "not on this Harness")
    }

    /// What a ticket points to, each once, the machine's tickets by their name here and nothing that isn't a web page.
    @Test func theReferencesAreItsLinksAndTheTicketsItIsTiedTo() {
        let t = TicketFixture.ticket(["jira": ["key": "PLAT-12", "site": "acme.atlassian.net"], "source": ["kind": "github", "url": "https://github.com/acme/app/issues/9"],
                                      "links": ["Design": "https://figma.com/f/1", "Local": "file:///etc/passwd", "Run": "javascript:alert(1)", "Issue again": "https://github.com/acme/app/issues/9"],
                                      "related": ["a1", "gone-0000-1"], "mergedInto": "b2", "merged": [["id": "c3"]], "splitFrom": "d4", "splitInto": ["e5"], "dependsOn": ["a1"]])
        let d = detail([:], ["ship": ["pr": ["number": 7, "url": "https://github.com/acme/app/pull/7"], "ready": false, "checklist": []]])
        let refs = TicketReference.all(t, d) { $0 == "gone-0000-1" ? nil : "LUNA-\($0)" }
        #expect(refs.map(\.label) == ["Issue", "Jira", "Pull request", "Design", "Merged into", "Split from", "Waits for", "Related", "Related", "Merged here", "Split into"])
        #expect(refs.map(\.title) == ["github.com/acme/app/issues/9", "PLAT-12", "#7", "figma.com/f/1", "LUNA-b2", "LUNA-d4", "LUNA-a1", "LUNA-a1", "gone-000", "LUNA-c3", "LUNA-e5"])
        #expect(refs[1].url?.absoluteString == "https://acme.atlassian.net/browse/PLAT-12" && refs[4].ticket == "b2" && refs[8].ticket == nil, "one this Mac doesn't hold isn't opened")
        #expect(TicketReference.all(TicketFixture.ticket(), nil) { $0 }.isEmpty)
    }
}
