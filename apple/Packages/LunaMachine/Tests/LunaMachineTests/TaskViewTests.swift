import Foundation
import Testing
@testable import LunaMachine

/// What the machine answers for the task screens, read from its real answers over the demo database
/// (`Fixtures/task-view`, taken with the machine's own HTTP app).
enum TaskViewFixture {
    static func data(_ name: String) throws -> Data {
        let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures/task-view"))
        return try Data(contentsOf: url)
    }
    static func tickets() throws -> [MachineTicket] { try JSONDecoder().decode(Lossy<MachineTicket>.self, from: data("tasks")).elements }
    static func ticket(_ key: String) throws -> MachineTicket { try #require(try tickets().first { $0.identifier == key }) }
    static func detail(_ key: String) throws -> TicketDetail { try JSONDecoder().decode(TicketDetail.self, from: data("detail-\(key)")) }
    static func timeline(_ key: String, stages: Bool = false) throws -> TaskTimeline { try JSONDecoder().decode(TaskTimeline.self, from: data("timeline-\(stages ? "stages-" : "")\(key)")) }
}

struct TaskViewTests {
    @Test func theListCarriesTheCardsFacts() throws {
        let all = try TaskViewFixture.tickets()
        #expect(all.count == 15)
        let build = try TaskViewFixture.ticket("ATL-3")
        #expect(build.projectRef?.name == "Atlas" && build.projectRef?.prefix == "ATL" && build.projectRef?.hue == 3)
        #expect(build.labelRefs.map(\.name) == ["api", "migration"])
        #expect((build.commentCount, build.subtaskCount, build.subtasksDone) == (3, 4, 2))
        #expect((build.criteriaDone, build.criteriaTotal) == (0, 4))
        #expect(build.buildPhase == BuildPhase(n: 2, of: 4, name: "Merge the guest cart on login"))
        #expect(build.evidenceSummary == nil && build.ceilingUsd == 12)
        let evidence = try TaskViewFixture.ticket("ATL-4")
        #expect(evidence.evidenceSummary?.count == 3)
        #expect(try TaskViewFixture.ticket("ATL-5").criteriaDone == 4)
    }

    @Test func theCommentsAndSubtasksTheMachineAnswersAgreeWithTheCardsCounts() throws {
        for key in ["ATL-1", "ATL-3", "REL-3"] {
            let card = try TaskViewFixture.ticket(key)
            let comments = try JSONDecoder().decode(MachineList<TicketComment>.self, from: TaskViewFixture.data("comments-\(key)")).items
            let subtasks = try JSONDecoder().decode(MachineList<TicketSubtask>.self, from: TaskViewFixture.data("subtasks-\(key)")).items
            #expect(comments.count == card.commentCount && subtasks.count == card.subtaskCount && subtasks.filter(\.done).count == card.subtasksDone)
        }
    }

    @Test func aTicketWithNoProjectHasNoName() throws {
        let loose = try #require(try TaskViewFixture.tickets().first { $0.identifier == nil })
        #expect(loose.projectRef == nil && loose.labelRefs.isEmpty && loose.number == nil)
    }

    @Test func aMachineThatSendsNoneOfItReadsAsZeroes() throws {
        let old = TicketFixture.ticket()
        #expect(old.identifier == nil && old.projectRef == nil && old.labelRefs.isEmpty)
        #expect((old.commentCount, old.subtaskCount, old.subtasksDone, old.criteriaDone, old.criteriaTotal) == (0, 0, 0, 0, 0))
        #expect(old.buildPhase == nil && old.evidenceSummary == nil)
    }

    @Test func aFactOfAShapeThisBuildDoesNotKnowIsMissingNeverTheTicket() throws {
        let odd = TicketFixture.ticket(["buildPhase": "three of five", "evidenceSummary": ["count": "many"], "projectRef": 7, "labelRefs": [["id": "a", "name": "ui", "hue": 1], 4]])
        #expect(odd.buildPhase == nil && odd.evidenceSummary == nil && odd.projectRef == nil)
        #expect(odd.labelRefs.map(\.name) == ["ui"])
    }

    @Test func aRunningStageSaysWhatItDoesNowAndAnOlderMachineSaysNothing() throws {
        let ship = TicketFixture.ticket(["state": "awaiting_ship", "running": true, "activity": ["label": "Rebasing onto main", "at": "2026-12-01T10:00:00.000Z"]])
        #expect(ship.activity == TaskActivity(label: "Rebasing onto main", at: "2026-12-01T10:00:00.000Z"))
        #expect(TaskRunWords.activity(ship) == ship.activity)
        #expect(TicketFixture.ticket(["running": true, "activity": nil]).activity == nil)
        #expect(TicketFixture.ticket(["running": true]).activity == nil)
        #expect(TicketFixture.ticket(["running": true, "activity": "rebasing"]).activity == nil)
    }

    @Test func aShipWatchSaysWhatItWaitsForAndAnOlderMachineSaysNothing() {
        let ready = TicketFixture.ticket(["state": "awaiting_ship", "running": true, "shipWait": ["ready": true, "why": "ready; auto-merge is off, so a person merges it", "at": "2026-12-01T10:00:00.000Z"]])
        #expect(ready.shipWait == ShipWait(ready: true, why: "ready; auto-merge is off, so a person merges it", at: "2026-12-01T10:00:00.000Z"))
        #expect(TaskRunWords.shipWait(ready) == ready.shipWait)
        #expect(TicketFixture.ticket(["running": true]).shipWait == nil)
        #expect(TicketFixture.ticket(["running": true, "shipWait": "ready"]).shipWait == nil)
        let idle = TicketFixture.ticket(["running": false, "shipWait": ["ready": false, "why": "CI is pending", "at": "2026-12-01T10:00:00.000Z"]])
        #expect(idle.shipWait != nil && TaskRunWords.shipWait(idle) == nil, "only a running watch waits")
    }

    @Test func aRunningStageSaysWhenItStartedAndAnOlderMachineSaysNothing() {
        let running = TicketFixture.ticket(["running": true, "runningSince": "2026-12-01T10:00:00.000Z"])
        #expect(running.runningSince == "2026-12-01T10:00:00.000Z")
        #expect(TicketFixture.ticket(["running": true]).runningSince == nil)
        #expect(TicketFixture.ticket(["running": true, "runningSince": 3]).runningSince == nil)
    }

    @Test func onlyARunningStagesActivityIsSaid() {
        let idle = TicketFixture.ticket(["running": false, "activity": ["label": "Rebasing onto main", "at": "2026-12-01T10:00:00.000Z"]])
        #expect(idle.activity != nil && TaskRunWords.activity(idle) == nil)
        #expect(TaskRunWords.activity(TicketFixture.ticket(["running": true, "activity": ["label": " ", "at": "2026-12-01T10:00:00.000Z"]])) == nil)
    }

    @Test func theDetailHoldsTheTypedPlanTestsCriteriaQuestionsAndEngines() throws {
        let d = try TaskViewFixture.detail("ATL-3")
        #expect(d.plan?.state == .approved && d.plan?.steps.count == 4 && d.plan?.risk?.level == "medium" && d.plan?.lane == "full" && d.plan?.version == 1)
        #expect(d.plan?.steps.first?.doneWhen == ["A cart row holds an owner, lines and a last-seen time"] && d.plan?.steps.first?.estLoc == 110)
        #expect(d.tests?.cases.count == 4 && d.tests?.totals == TaskTests.Totals(passed: 0, failed: 0, pending: 4) && d.tests?.cases.first?.ranIn == nil)
        #expect(d.criteriaStatus.count == 4 && d.criteriaStatus.allSatisfy { $0.verdict == .pending && $0.planned })
        #expect(d.questions.map(\.open) == [false] && d.questions.first?.answeredBy == "you")
        #expect(d.engines.map(\.pack) == ["triage", "test_design", "implementing"])
        let build = try #require(d.engines.last)
        #expect(build.chosen == "claude:opus" && build.defaultEngine == "claude:sonnet" && build.ranOn == "claude:opus" && build.effort == "high" && build.runs == 1 && build.turns == 96)
    }

    @Test func aRunKeepsItsDurationEffortTokensAndError() throws {
        let run = try #require(try TaskViewFixture.detail("ATL-3").runs.last)
        #expect(run.durationMs == 3_120_000 && run.effort == "high" && run.tokens == TicketRun.Tokens(input: 820_000, output: 71_000) && run.error == nil)
    }

    @Test func aPlanWaitingOnYouIsAV2() throws {
        let plan = try #require(try TaskViewFixture.detail("LED-1").plan)
        #expect(plan.state == .waiting && plan.version == 2 && plan.flags == ["touches money", "migration of existing rows"] && plan.risk?.scores["blast_radius"] == 3)
    }

    @Test func aFailingCaseAndThePassedInStage() throws {
        let d = try TaskViewFixture.detail("REL-3")
        #expect(d.tests?.totals.failed == 1 && d.tests?.cases.contains { $0.verdict == .fail && $0.ranIn == "Verify" } == true)
        #expect(d.criteriaStatus.filter { $0.verdict == .pass }.count == 3)
        let done = try TaskViewFixture.detail("ATL-5")
        #expect(done.criteriaStatus.allSatisfy { $0.verdict == .pass && $0.passedIn != nil })
    }

    @Test func theDetailsPullRequestIsOnlyWhatTheMachineHoldsLocally() throws {
        let pr = try #require(try TaskViewFixture.detail("LED-3").pr)
        #expect(pr.number == 214 && pr.repo == "acme/ledger" && pr.state == .open && pr.headRef == "luna/led-charge-idempotency")
        #expect(pr.checks == nil && pr.reviewDecision == nil && pr.mergeable == nil && pr.unresolvedThreads == nil)
        #expect(try TaskViewFixture.detail("ATL-1").pr == nil)
    }

    @Test func aPartThisBuildCannotReadIsMissingNeverTheDetail() throws {
        var json = try #require(try JSONSerialization.jsonObject(with: TaskViewFixture.data("detail-ATL-3")) as? [String: Any])
        json["plan"] = ["steps": "none", "state": 4]
        json["tests"] = "broken"
        json["engines"] = [3, "x"]
        let d = try JSONDecoder().decode(TicketDetail.self, from: JSONSerialization.data(withJSONObject: json))
        #expect(d.plan == nil && d.tests == nil && d.engines.isEmpty && d.criteriaStatus.count == 4)
    }

    @Test func theLivePullRequestHasItsFactsAndWhenTheyWereRead() throws {
        let read = try JSONDecoder().decode(TaskPrRead.self, from: Data("""
        {"pr":{"repo":"acme/ledger","number":214,"url":"https://github.com/acme/ledger/pull/214","state":"open","draft":false,"headRef":"h","baseRef":"main",
         "checks":{"state":"failing","passed":11,"total":12,"failed":["unit"]},"reviewDecision":"changes_requested","mergeable":"conflicting","unresolvedThreads":2,"autoMerge":null,"fixRounds":1},
         "at":"2026-12-02T10:00:00.000Z","problems":[{"code":"pr_stale","message":"read 4 minutes ago"}]}
        """.utf8))
        let pr = try #require(read.pr)
        #expect(pr.checks == TaskPr.Checks(state: .failing, passed: 11, total: 12, failed: ["unit"]) && pr.reviewDecision == .changesRequested && pr.mergeable == .conflicting)
        #expect(pr.unresolvedThreads == 2 && pr.autoMerge == nil && pr.fixRounds == 1 && pr.baseRef == "main" && pr.draft == false)
        #expect(read.at == "2026-12-02T10:00:00.000Z" && read.problems == [TaskProblem(code: "pr_stale", message: "read 4 minutes ago")])
    }

    @Test func noPullRequestCanSayWhy() throws {
        let read = try JSONDecoder().decode(TaskPrRead.self, from: TaskViewFixture.data("pr-ATL-3"))
        #expect(read.pr == nil && read.at == nil && read.problems.map(\.code) == ["pr_unreadable"])
        #expect(try JSONDecoder().decode(TaskPrRead.self, from: TaskViewFixture.data("pr-ATL-1")).problems.isEmpty)
    }

    @Test func aStateOrVerdictOfANewerMachineIsUnknownNeverAFailure() throws {
        let read = try JSONDecoder().decode(TaskPrRead.self, from: Data(#"{"pr":{"repo":"a/b","number":1,"url":"u","state":"locked","checks":{"state":"queued","passed":0,"total":0,"failed":[]},"reviewDecision":"x","mergeable":"y"},"problems":[]}"#.utf8))
        #expect(read.pr?.state == .unknown && read.pr?.checks?.state == .unknown && read.pr?.reviewDecision == .unknown && read.pr?.mergeable == .unknown)
    }
}

struct TaskTimelineTests {
    @Test func theStagesAreTheJourneyInOrderAndTheTotalsAddUpToTheWall() throws {
        let t = try TaskViewFixture.timeline("REL-3")
        #expect(t.stages.map(\.stage) == ["Intake", "Triage", "Plan", "Build", "Verify", "Build", "Verify"])
        #expect(t.stages.last?.current == true && t.stages.dropLast().allSatisfy { !$0.current })
        #expect(t.totals.agentsMs + t.totals.onYouMs + t.totals.waitingForStartMs + t.totals.notTriagedMs == t.totals.wallMs)
        #expect(t.movesBack == 1 && t.next == TaskTimeline.Next(stage: "Evidence", when: "when you decide") && t.nextCursor == nil)
    }

    @Test func everyEntryKeepsItsKindToneActorAndText() throws {
        let t = try TaskViewFixture.timeline("REL-3")
        let all = t.stages.flatMap(\.entries)
        #expect(!all.isEmpty && all.allSatisfy { !$0.text.isEmpty })
        #expect(all.contains { $0.kind == .escalated })
        let first = try #require(t.stages[1].entries.first { $0.kind == .runStarted })
        #expect(first.actor == TaskTimeline.Actor(kind: .agent, name: "Claude Code", engine: "claude:opus") && first.text.hasPrefix("Started run 1"))
    }

    @Test func aSendBackIsARedLineInsideItsStageAndWaitingIsAnAmberBand() throws {
        let t = try TaskViewFixture.timeline("LED-1")
        let all = t.stages.flatMap(\.entries)
        #expect(all.contains { $0.kind == .sentBack && $0.tone == .back })
        #expect(t.stages.map(\.stage).filter { $0 == "Plan" }.count == 1)
        let band = try #require(all.first { $0.kind == .waitingOnYou })
        #expect(band.tone == .waiting && (band.waitMs ?? 0) > 0)
    }

    @Test func theCurrentStageHasItsLimitWhenTheMachineSaysOne() throws {
        let t = try TaskViewFixture.timeline("ATL-3", stages: true)
        let current = try #require(t.stages.last)
        #expect(current.current && current.end == nil && current.stage == "Build")
        #expect(!current.entries.isEmpty)
    }

    @Test func aCardWithNoProjectStillHasAJourney() throws {
        let t = try TaskViewFixture.timeline("NOID")
        #expect(t.stages.first?.stage == "Intake" && t.stages.first?.entries.first?.kind == .captured)
    }

    @Test func aKindOrToneOfANewerMachineIsOtherAndNormalNeverDropped() throws {
        let t = try JSONDecoder().decode(TaskTimeline.self, from: Data("""
        {"since":"2026-12-01T10:00:00.000Z","totals":{"agentsMs":1,"onYouMs":2,"waitingForStartMs":3,"notTriagedMs":4,"wallMs":10},"stages":[{"stage":"Intake","start":"2026-12-01T10:00:00.000Z","end":null,"durationMs":10,"current":true,"limitMs":null,
        "by":{"kind":"robot","name":"x"},"waitingOnYouMs":0,"entries":[{"id":"e1","at":"2026-12-01T10:00:00.000Z","actor":{"kind":"person","name":"you"},"kind":"teleported","text":"Moved","tone":"loud"},{"id":"e2","kind":"comment"}]}],"next":null,"movesBack":0,"nextCursor":null}
        """.utf8))
        let entry = try #require(t.stages.first?.entries.first)
        #expect(t.stages.first?.entries.count == 1 && entry.kind == .other && entry.tone == .normal && t.stages.first?.by.kind == .system)
    }

    @Test func aStageSummaryAndTheVerbOfWhoMovedItReadWhenTheMachineSendsThemAndNotWhenItDoesnt() throws {
        let rich = try JSONDecoder().decode(TaskTimeline.self, from: Data("""
        {"since":"2026-12-01T10:00:00.000Z","totals":{"agentsMs":1,"onYouMs":2,"waitingForStartMs":3,"notTriagedMs":4,"wallMs":10},"stages":[{"stage":"Triage","start":"2026-12-01T10:00:00.000Z","end":null,"durationMs":10,"current":true,"limitMs":null,
        "by":{"kind":"person","name":"you","how":"your Start"},"waitingOnYouMs":0,"summary":{"actor":{"kind":"agent","name":"Claude Code"},"text":"4 criteria, 4h"},
        "entries":[{"id":"e","at":"2026-12-01T10:00:00.000Z","actor":{"kind":"system","name":""},"kind":"waiting_for_start","text":"Waited for Start","tone":"waiting","queuePosition":2}]}],"next":null,"movesBack":0,"nextCursor":null}
        """.utf8))
        let stage = try #require(rich.stages.first)
        #expect(stage.by.how == "your Start" && stage.summary?.text == "4 criteria, 4h" && stage.summary?.actor.name == "Claude Code" && stage.entries.first?.queuePosition == 2)
        let plain = try TaskViewFixture.timeline("ATL-3")
        #expect(plain.stages.allSatisfy { $0.summary == nil && $0.by.how == nil })
        #expect(try TaskViewFixture.ticket("ATL-3").evidenceThumbs.isEmpty && TaskViewFixture.ticket("ATL-3").failedCheck == nil)
        let card = TicketFixture.ticket(["failedCheck": "unit (macos)", "evidenceThumbs": [["href": "/tasks/t1/evidence/abc123/0", "kind": "screenshot", "label": "Checkout"], ["href": "/tasks/t1/evidence/abc123/1", "kind": "teleport"], 4]])
        #expect(card.failedCheck == "unit (macos)" && card.evidenceThumbs.map(\.kind) == [.screenshot, .unknown] && card.evidenceThumbs.first?.label == "Checkout")
    }

    @Test func aThumbnailIsReadOnlyFromAPacksMediaRoute() {
        #expect(EvidenceThumb(href: "/tasks/t1/evidence/abc/0", kind: .cover, label: "").path?.encoded == "/tasks/t1/evidence/abc/0")
        for bad in ["/settings/machine", "/tasks/t1/evidence/abc/x", "/tasks/../evidence/a/0", "https://example.com/tasks/t/evidence/a/0", "/tasks/t1/artifacts/a/0", "/tasks/t1/evidence/a/0/extra"] {
            #expect(EvidenceThumb(href: bad, kind: .cover, label: "").path == nil, "\(bad)")
        }
    }
}
