import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The task screens' words and their reads, over the machine's real answers for the demo database.
@MainActor
struct TaskScreenTests {
    private static let fixtures = LunaSources.appRoot
        .appending(path: "Packages/LunaMachine/Tests/LunaMachineTests/Fixtures/task-view")
    private func data(_ name: String) throws -> Data { try Data(contentsOf: Self.fixtures.appending(path: "\(name).json")) }
    private func ticket(_ key: String) throws -> MachineTicket { try #require(try JSONDecoder().decode([MachineTicket].self, from: data("tasks")).first { $0.identifier == key }) }
    private func detail(_ key: String) throws -> TicketDetail { try JSONDecoder().decode(TicketDetail.self, from: data("detail-\(key)")) }
    private func now(_ iso: String) -> Date { TaskTimes.date(iso)! }

    @Test func eachActorGetsItsHarnessLunaAnIntegrationOrThePersonsInitials() {
        let mark = { (kind: TaskTimeline.ActorKind, name: String, engine: String?) in TaskActorMark.of(.init(kind: kind, name: name, engine: engine)) }
        #expect(mark(.agent, "Claude Code", "claude:opus") == .harness(.claudeCode))
        #expect(mark(.agent, "orc flow", "claude:sonnet") == .harness(.claudeCode), "the engine names the harness before the name does")
        #expect(mark(.agent, "Claude Code", nil) == .harness(.claudeCode) && mark(.agent, "claude-code", nil) == .harness(.claudeCode))
        #expect(mark(.agent, "Codex", nil) == .harness(.codex) && mark(.agent, "A session", "codex:sol") == .harness(.codex))
        #expect(mark(.agent, "Apple Intelligence", nil) == .harness(.apple) && mark(.agent, "OpenCode", nil) == .harness(.opencode))
        #expect(mark(.system, "Luna", nil) == .luna && mark(.system, "Luna machine", nil) == .luna && mark(.system, "", nil) == .luna)
        #expect(mark(.agent, "Luna", nil) == .luna, "Luna is Luna whatever kind the machine gave it")
        #expect(mark(.system, "Jira", nil) == .integration(.machineJira) && mark(.system, "Slack", nil) == .integration(.machineSlack) && mark(.system, "GitHub", nil) == .integration(.machineGitHub))
        #expect(mark(.person, "you", nil) == .person && mark(.person, "Claude Code", nil) == .person, "a person is their initials, whatever their name")
        #expect(mark(.agent, "A session", nil) == .agent && mark(.agent, "", "gemini:pro") == .agent, "an agent nobody knows is the neutral glyph")
        #expect(TaskAvatar.initials("Higor Alves") == "HA" && TaskAvatar.initials("") == "Y")
    }

    @Test func aCommentsAuthorIsTheSameActorTheHistoryDraws() {
        #expect(TaskActorMark.of(CommentRow.actor(BoardComment(author: .agent, name: "Claude Code", body: ""))) == .harness(.claudeCode))
        #expect(TaskActorMark.of(CommentRow.actor(BoardComment(author: .agent, body: ""))) == .agent)
        #expect(TaskActorMark.of(CommentRow.actor(BoardComment(author: .luna, name: "Luna machine", body: ""))) == .luna)
        #expect(TaskActorMark.of(CommentRow.actor(BoardComment(author: .you, body: ""))) == .person)
    }

    @Test func theCriteriaCountIsOfAllAndReadsBeforeTheDetailDoes() throws {
        let done = try ticket("ATL-5"), build = try ticket("ATL-3"), verify = try ticket("REL-3")
        let doneDetail = try detail("ATL-5"), buildDetail = try detail("ATL-3")
        let rows = TaskCriteria.rows(done, doneDetail)
        #expect(rows.count == 4 && rows.allSatisfy { $0.verdict == .pass && $0.passedIn != nil } && TaskCriteria.count(done, doneDetail) == "4 of 4")
        #expect(TaskCriteria.count(build, buildDetail) == "0 of 4")
        #expect(TaskCriteria.rows(verify, nil).count == 4 && TaskCriteria.count(verify, nil) == "3 of 4", "the list says it before the detail is read")
        #expect(TaskCriteria.count(TicketJSON.ticket(["criteria": []]), nil) == nil)
    }

    @Test func aFailedCriterionIsSaidAsFailed() throws {
        let verify = try ticket("REL-3"), verifyDetail = try detail("REL-3")
        let rows = TaskCriteria.rows(verify, verifyDetail)
        #expect(rows.filter { $0.verdict == .pass }.count == 3 && rows.filter { $0.verdict == .fail }.count == 1 && TaskCriteria.count(verify, verifyDetail) == "3 of 4")
    }

    @Test func theRailSaysItsStageItsEngineAndItsPullRequest() throws {
        let build = try ticket("ATL-3"), buildTask = MachineBoardMap.task(build, .init(), [:])!
        #expect(TaskPropertiesRail.stage(buildTask, build) == "Build · 2 / 4")
        #expect(TaskPropertiesRail.runsOn(build, try detail("ATL-3"), stage: "Build") == "Opus 5.5 · High")
        #expect(TaskPropertiesRail.runsOn(build, try detail("ATL-3"), stage: "Plan") == "Sonnet 5.5 · Medium", "the engine of the stage it is on, not the last that ran")
        let shipTask = MachineBoardMap.task(try ticket("LED-3"), .init(), [:])!
        #expect(TaskPropertiesRail.stage(shipTask, try ticket("LED-3")) == "Ship", "a Build phase is not said of another stage")
        let ship = try ticket("LED-3")
        #expect(TaskPropertiesRail.pullRequest(ship, try detail("LED-3"), stage: .ship) == "#214 · open")
        #expect(TaskPropertiesRail.pullRequest(build, try detail("ATL-3"), stage: .build) == "Opens at the end of Build")
        #expect(TaskPropertiesRail.pullRequest(try ticket("ATL-1"), try detail("ATL-1"), stage: .intake) == "None yet")
    }

    @Test func aDueDateIsTodayTomorrowOrTheDayWithItsHour() {
        let noon = now("2026-12-02T15:00:00.000Z")
        let today = Calendar.current.date(bySettingHour: 23, minute: 59, second: 0, of: noon)!
        #expect(TaskPropertiesRail.due(today, now: noon) == "Today, 23:59")
        #expect(TaskPropertiesRail.due(today.addingTimeInterval(86_400), now: noon) == "Tomorrow, 23:59")
        #expect(TaskPropertiesRail.due(today.addingTimeInterval(5 * 86_400), now: noon).hasSuffix(", 23:59"))
    }

    @Test func aKindIsYoursElseTriagesAndATypeIsTriagesAndAPlainTaskSaysNothing() throws {
        var task = BoardTask(number: 1, title: "T", columnId: BoardStage.build.rawValue, order: 1)
        let plain = try ticket("ATL-1")
        #expect(plain.card.record?.typeOfWork == nil && TaskChipsRow.kind(task, plain) == nil && TaskChipsRow.type(plain) == nil)
        let triaged = TicketJSON.ticket(["record": ["kind": "feature", "size": "S", "typeOfWork": "bug_fix"]])
        #expect(TaskChipsRow.kind(task, triaged) == "Feature" && TaskChipsRow.type(triaged) == "Bug fix")
        let underscored = TicketJSON.ticket(["record": ["kind": "tech_debt", "size": "S"]])
        #expect(TaskChipsRow.kind(task, underscored) == "Tech debt" && TaskChipsRow.type(underscored) == nil)
        task.kind = .bug
        #expect(TaskChipsRow.kind(task, plain) == "Bug")
        #expect(TaskChipsRow.kind(task, triaged) == "Bug" && TaskChipsRow.type(triaged) == "Bug fix", "yours wins the Kind chip, triage's type stays")
    }

    @Test func theTestsAreCountedWithWhatFailedAndWhatDidNotRun() throws {
        #expect(TaskTestsView.count(try #require(try detail("REL-3").tests)) == "4 of 5 passed · 1 failed")
        #expect(TaskTestsView.count(try #require(try detail("ATL-3").tests)) == "0 of 4 passed · 4 not run")
        let scored = try JSONDecoder().decode(TaskTests.self, from: Data(#"{"cases":[],"totals":{"passed":0,"failed":0,"pending":0},"mutation":{"score":71.5,"min":60}}"#.utf8))
        let bare = try JSONDecoder().decode(TaskTests.self, from: Data(#"{"cases":[],"mutation":{"score":80}}"#.utf8))
        let withMin = try #require(scored.mutation), withoutMin = try #require(bare.mutation)
        #expect(TaskTestsView.score(withMin) == "71.5 against the 60 it needs" && TaskTestsView.score(withoutMin) == "80")
    }

    @Test func theEnginesSayWhatWasGivenWhatRanAndWhatItCost() throws {
        let uses = try detail("ATL-3").engines
        let build = try #require(uses.last)
        #expect(TaskEnginesView.detail(build) == "Picked on this ticket: claude:opus, the default is claude:sonnet · Ran on Opus 5.5 · High")
        #expect(TaskEnginesView.end(build) == "1 run · 96 turns · $5.20")
        let idle = try JSONDecoder().decode(TaskEngineUse.self, from: Data(#"{"pack":"x","stage":"Plan","runs":0}"#.utf8))
        #expect(TaskEnginesView.end(idle) == "not run")
    }

    @Test func theLivePullRequestSaysEachFactItReadAndOnlyThose() throws {
        let pr = try JSONDecoder().decode(TaskPr.self, from: Data(#"{"repo":"a/b","number":1,"url":"u","state":"open","headRef":"h","baseRef":"main","checks":{"state":"failing","passed":11,"total":12,"failed":["unit"]},"reviewDecision":"changes_requested","mergeable":"conflicting","unresolvedThreads":2,"autoMerge":false,"fixRounds":1}"#.utf8))
        let facts = Dictionary(uniqueKeysWithValues: TaskPRView.facts(pr))
        #expect(facts["Checks"] == "1 failing: unit" && facts["Review"] == "Changes requested" && facts["Merge"] == "Conflicts with main" && facts["Threads"] == "2 unresolved")
        #expect(facts["Auto merge"] == "Off" && facts["Fix rounds"] == "1" && facts["Branch"] == "h → main")
        let local = try JSONDecoder().decode(TaskPr.self, from: Data(#"{"repo":"a/b","number":1,"url":"u","state":"merged"}"#.utf8))
        #expect(TaskPRView.facts(local).isEmpty && TaskPRView.state(.merged, draft: false) == "Merged" && TaskPRView.state(.open, draft: true) == "Draft")
    }

    @Test func theStageBlockNamesWhoMovedItAndTheStripKeepsTheCardsPhaseAndSpend() {
        #expect(TaskStageBlock.by(.init(kind: .person, name: "you")) == "by you" && TaskStageBlock.by(.init(kind: .system, name: "")) == "by the Harness")
        #expect(TaskRunStripLine.rest(.init(lead: "Claude Code is working", rest: "phase 3 of 5, implement", line: "Building · 18m · $1.42 of $5")) == "phase 3 of 5 · $1.42 of $5")
        #expect(TaskRunStripLine.rest(.init(lead: "Codex is working", rest: nil, line: "Writing the test")) == "")
    }

    // MARK: Reads

    private func rig(journey: Bool) async throws -> (MachineBoardRig, TicketWorkspace) {
        let rig = MachineBoardRig()
        try await rig.live()
        let wire = TicketJSON.wire()
        rig.machine.answer("GET \(rig.path)", 200, TicketJSON.text(["task": wire, "stageRuns": [], "approvals": [], "artifacts": [], "events": [], "pr": ["repo": "acme/app", "number": 7, "url": "https://github.com/acme/app/pull/7", "state": "open"]]))
        rig.machine.answer("GET /packs", 200, "[]")
        rig.machine.answer("GET /engines", 200, "[]")
        rig.machine.answer("GET \(rig.path)/timeline", 200, #"{"since":"2026-12-01T10:00:00.000Z","totals":{"agentsMs":1,"onYouMs":2,"waitingForStartMs":3,"notTriagedMs":4,"wallMs":10},"stages":[],"next":null,"movesBack":0,"nextCursor":null}"#)
        rig.machine.answer("GET \(rig.path)/pr", 200, #"{"pr":null,"at":null,"problems":[]}"#)
        let store = rig.store
        return (rig, TicketWorkspace(id: TicketJSON.id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }, approver: { nil }), drawsJourney: journey))
    }

    @Test func theTimelineAndThePullRequestAreReadWhenTheirTabsOpenNeverBeforeAndNeverByATimer() async throws {
        let (rig, workspace) = try await rig(journey: false)
        workspace.load()
        await eventually("read") { workspace.detail != nil }
        // Detail is what opens: nothing of the journey is read until Activity is; the Timeline's own view and the pull request wait for their tabs.
        #expect(rig.machine.count("GET \(rig.path)/timeline") == 0 && rig.machine.count("GET \(rig.path)/pr") == 0)
        workspace.pick(.activity)
        await eventually("activity") { workspace.everything != nil }
        #expect(rig.machine.count("GET \(rig.path)/timeline") == 1)
        workspace.pick(.timeline)
        await eventually("timeline") { workspace.timeline != nil && rig.machine.count("GET \(rig.path)/timeline") == 2 }
        workspace.pick(.pr)
        await eventually("pr") { workspace.pr != nil }
        try await Task.sleep(for: .milliseconds(50))
        #expect(rig.machine.count("GET \(rig.path)/timeline") == 2 && rig.machine.count("GET \(rig.path)/pr") == 1)
    }

    @Test func thePageReadsTheWholeJourneyOnceWithTheTicketAndFoldingItToStagesReadsNothing() async throws {
        let (page, wide) = try await rig(journey: true)
        wide.load()
        await eventually("journey") { wide.everything != nil }
        wide.timelineMode = .stages
        wide.pick(.timeline)
        try await Task.sleep(for: .milliseconds(60))
        #expect(page.machine.count("GET \(page.path)/timeline") == 1 && wide.journey != nil && wide.timeline != nil)
    }

    @Test func anOpenTabIsReadAgainWhenTheTicketChangesAndAClosedOneIsNot() async throws {
        let (rig, workspace) = try await rig(journey: false)
        workspace.load()
        await eventually("read") { workspace.detail != nil }
        workspace.pick(.pr)
        await eventually("pr") { workspace.pr != nil }
        let before = rig.machine.count("GET \(rig.path)/pr")
        rig.machine.answer("GET \(rig.path)", 200, TicketJSON.text(["task": TicketJSON.wire(["seq": 140]), "stageRuns": [], "approvals": [], "artifacts": [], "events": [], "pr": ["repo": "acme/app", "number": 7, "url": "https://github.com/acme/app/pull/7", "state": "open"]]))
        rig.says([:], seq: 140)
        workspace.load()
        await eventually("again") { rig.machine.count("GET \(rig.path)/pr") == before + 1 }
        workspace.pick(.runs)
        rig.says([:], seq: 150)
        workspace.load()
        try await Task.sleep(for: .milliseconds(60))
        #expect(rig.machine.count("GET \(rig.path)/pr") == before + 1)
    }

    @Test func theModeIsStagesInTheInspectorAndEverythingOnThePage() async throws {
        let narrow = try await rig(journey: false).1, wide = try await rig(journey: true).1
        #expect(narrow.timelineMode == .stages && wide.timelineMode == .everything)
    }

    @Test func theRailsEngineMarkIsTheStagesEngine() throws {
        #expect(TaskPropertiesRail.engine(try ticket("ATL-3"), try detail("ATL-3"), stage: "Build") == .claude)
        #expect(TaskPropertiesRail.engine(try ticket("ATL-1"), try detail("ATL-1"), stage: "Intake") == nil)
    }

    @Test func theTitlesTokensAreItsChipsInTheOrderTyped() {
        var board = Board()
        board.labels = [BoardLabel(name: "hooks", hue: 1, excludedFromCapacity: false)]
        #expect(NewTaskSheet.tokens("Notch keeps asking #hooks !1 =3h", board: board) == ["#hooks", "!1", "=3h"])
        #expect(NewTaskSheet.tokens("Plain title", board: board).isEmpty)
    }

    @Test func theStripTakesEachStagesSummaryOnceAndNothingWithoutOne() throws {
        #expect(TicketPage.summaries(try JSONDecoder().decode(TaskTimeline.self, from: data("timeline-ATL-3"))).isEmpty)
        let rich = try JSONDecoder().decode(TaskTimeline.self, from: Data(#"{"since":"2026-12-01T10:00:00.000Z","totals":{"agentsMs":0,"onYouMs":0,"waitingForStartMs":0,"notTriagedMs":0,"wallMs":0},"stages":[{"stage":"Triage","start":"2026-12-01T10:00:00.000Z","durationMs":1,"by":{"kind":"agent","name":"Claude Code"},"summary":{"actor":{"kind":"agent","name":"Claude Code"},"text":"4 criteria, 4h"}},{"stage":"Triage","start":"2026-12-01T11:00:00.000Z","durationMs":1,"by":{"kind":"agent","name":"Claude Code"},"summary":{"actor":{"kind":"agent","name":"Claude Code"},"text":"later"}}],"movesBack":0}"#.utf8))
        #expect(TicketPage.summaries(rich) == ["Triage": "4 criteria, 4h"])
    }

}
