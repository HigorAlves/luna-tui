import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The study's card states, read from what the machine says (BoardCards.dc.html): the plan at its gate is Ready for approval,
/// a pull request's red checks are counted, its line says which pull request.
@MainActor
struct BoardCardStatesTests {
    private func session(_ checks: WireValue, pr: Int = 28) -> WireValue {
        ["sessionId": "s", "agent": "claude-code", "status": "working", "checks": checks, "pr": ["repo": "github.com/acme/app", "number": .int(pr), "state": "open"]]
    }

    @Test func aPlanAtItsGateIsReadyForApprovalNotWaitingOnYou() {
        let plan = MachineBoardMap.facts(TicketJSON.ticket(["state": "awaiting_approval", "waitingOnYou": true]))
        #expect(plan.atPlanGate)
        #expect(BoardCardView.machineLine(plan, isDone: false) == "Ready for your approval")
        let asking = MachineBoardMap.facts(TicketJSON.ticket(["state": "awaiting_answers", "waitingOnYou": true]))
        #expect(!asking.atPlanGate)
    }

    @Test func aPullRequestsRedChecksAreCountedAndItsLineSaysWhich() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["state": "pr_watch", "column": "Ship", "execution": "session",
                                                             "session": session(["state": "failing", "passed": 5, "total": 7])])])
        try await rig.live()
        let task = rig.task
        #expect(task.pullRequest?.checks == .failing && task.pullRequest?.failed == 2)
        #expect(BoardCardView.nowLine(task: task, session: nil, state: nil) == "PR #28")
        rig.says(["session": session(["state": "passing", "passed": 7, "total": 7])], seq: 110)
        #expect(rig.task.pullRequest?.checks == .passing && rig.task.pullRequest?.failed == nil)
    }

    private func facts(_ more: [String: WireValue] = [:]) -> BoardMachineFacts { MachineBoardMap.facts(TicketJSON.ticket(more)) }

    @Test func theCardsFactsComeFromTheMachinesList() {
        let m = facts(["identifier": "ATL-3", "projectRef": ["id": "p", "name": "Atlas", "prefix": "ATL", "hue": 3], "labelRefs": [["id": "l", "name": "api", "hue": 4]],
                       "commentCount": 3, "subtaskCount": 4, "subtasksDone": 2, "criteriaDone": 3, "criteriaTotal": 4,
                       "buildPhase": ["n": 2, "of": 4, "name": "Merge"], "evidenceSummary": ["count": 3, "seen": true]])
        #expect(m.identifier == "ATL-3" && m.project == .init(name: "Atlas", prefix: "ATL", hue: 3) && m.labels == [.init(name: "api", hue: 4)])
        #expect((m.comments, m.subtasks, m.subtasksDone, m.criteriaDone, m.criteriaTotal) == (3, 4, 2, 3, 4))
        #expect(m.phase == .init(n: 2, of: 4, name: "Merge") && m.evidence == .init(count: 3, seen: true))
    }

    @Test func criteriaAreCountedOnlyOnceTheStagesPassedSome() {
        #expect(BoardCardView.criteriaChip(facts(["criteriaDone": 4, "criteriaTotal": 4])) == "4/4 criteria")
        #expect(BoardCardView.criteriaChip(facts(["criteriaDone": 1, "criteriaTotal": 1])) == "1/1 criterion")
        #expect(BoardCardView.criteriaChip(facts(["criteriaDone": 0, "criteriaTotal": 6])) == nil, "a planned count says nothing on a card")
        #expect(BoardCardView.criteriaChip(facts()) == nil)
    }

    @Test func theFirstFailingCheckIsNamed() {
        #expect(BoardCardView.checksChip(failed: 2, first: "unit (macos)") == "unit (macos) + 1 failing")
        #expect(BoardCardView.checksChip(failed: nil, first: "lint") == "lint failing" && BoardCardView.checksChip(failed: 1, first: nil) == "1 check failing")
        let m = facts(["failedCheck": "e2e", "evidenceThumbs": [["href": "/tasks/t/evidence/a/0", "kind": "video", "label": "Walkthrough"]]])
        #expect(m.failedCheck == "e2e" && m.thumbs == [.init(href: "/tasks/t/evidence/a/0", kind: "video", label: "Walkthrough")])
    }

    @Test func aThumbnailIsReadOnceThroughTheMachineAndOneThatIsNoImageStaysATile() async throws {
        let rig = MachineBoardRig()
        try await rig.live()
        rig.machine.answer("GET /tasks/t/evidence/a/0", 200, "not an image")
        let thumbs = CardThumbs(source: { rig.domain })
        let thumb = BoardMachineFacts.Thumb(href: "/tasks/t/evidence/a/0", kind: "screenshot", label: "")
        await thumbs.load(thumb)
        await thumbs.load(thumb)
        #expect(rig.machine.count("GET /tasks/t/evidence/a/0") == 1 && thumbs.images.isEmpty)
        await thumbs.load(.init(href: "/settings/machine", kind: "cover", label: ""))
        #expect(rig.machine.count("GET /settings/machine") == 0, "no other route is read through a thumbnail")
    }

    @Test func aRunningCardSaysItsPhaseAndTheBarFollowsIt() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["state": "implementing", "column": "Build", "running": true, "identifier": "LUNA-14", "buildPhase": ["n": 3, "of": 5, "name": "implement"]])])
        try await rig.live()
        let task = rig.task
        #expect(BoardCardView.nowLine(task: task, session: nil, state: nil) == "Building · 3/5")
        let phase = try #require(BoardCardView.phase(task))
        #expect(phase.n == 3 && phase.of == 5 && phase.name == "implement")
        #expect(rig.store.board.displayId(of: task) == "LUNA-14")
    }

    @Test func aRunningShipRoundSaysWhatItDoesUnderTheLine() async throws {
        let label = "Merging task/c4207c86-part-2: unit (web) on the merged tree (7 of 10)"
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["state": "awaiting_ship", "column": "Ship", "running": true, "activity": ["label": .string(label), "at": "2026-12-01T10:00:00.000Z"]])])
        try await rig.live()
        #expect(BoardCardView.nowLine(task: rig.task, session: nil, state: nil) == "Awaiting ship")
        #expect(BoardCardView.activityLine(rig.task) == label)
        #expect(rig.task.machine?.activity?.at == MachineBoardMap.date("2026-12-01T10:00:00.000Z"))
        rig.says(["state": "awaiting_ship", "column": "Ship", "running": true, "activity": nil], seq: 110)
        #expect(BoardCardView.activityLine(rig.task) == nil)
    }

    @Test func aShipWatchThatOnlyWatchesIsNoRunningBandAndSaysWhatItWaitsFor() async throws {
        let waiting: WireValue = ["ready": false, "why": "CI is pending", "at": "2026-12-01T10:00:00.000Z"]
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["state": "awaiting_ship", "column": "Ship", "running": true, "shipWait": waiting])])
        try await rig.live()
        #expect(BoardCardView.isWatching(rig.task))
        #expect(BoardCardView.nowLine(task: rig.task, session: nil, state: nil) == "Watching · CI is pending")
        #expect(BoardCardView.footer(rig.task) == nil)
        // A round that works (a rebase, a fix) is work again: the band turns while it runs.
        rig.says(["state": "awaiting_ship", "column": "Ship", "running": true, "shipWait": waiting, "activity": ["label": "Fixing 2 review comments", "at": "2026-12-01T10:05:00.000Z"]], seq: 110)
        #expect(!BoardCardView.isWatching(rig.task))
    }

    @Test func aShipWatchReadyToMergeAsksYouToMergeAtTheFoot() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["state": "awaiting_ship", "column": "Ship", "running": true,
                                                             "shipWait": ["ready": true, "why": "ready; auto-merge is off, so a person merges it", "at": "2026-12-01T10:00:00.000Z"]])])
        try await rig.live()
        #expect(BoardCardView.isWatching(rig.task))
        #expect(BoardCardView.nowLine(task: rig.task, session: nil, state: nil) == "Watching · ready to merge")
        #expect(BoardCardView.footer(rig.task) == BoardCardView.Footer(tone: .ok, symbol: "arrow.triangle.merge", text: "Ready to merge", opens: .pullRequest))
    }

    @Test func aRunningStageOutsideShipIsNeverWatching() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["state": "implementing", "column": "Build", "running": true])])
        try await rig.live()
        #expect(!BoardCardView.isWatching(rig.task))
    }

    @Test func aCardSaysNoActivityWhenNothingRunsOrTheMachineSaysNone() {
        let activity: WireValue = ["label": "Rebasing onto main", "at": "2026-12-01T10:00:00.000Z"]
        #expect(facts(["running": false, "activity": activity]).activity == nil)
        #expect(facts(["running": true]).activity == nil)
        #expect(facts(["running": true, "activity": activity]).activity?.label == "Rebasing onto main")
    }

    @Test func aTicketNamedByTheMachineIsNotNamedByThePlannersNumber() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["identifier": "ATL-9", "number": 9])])
        try await rig.live()
        #expect(rig.store.board.displayId(of: rig.task) == "ATL-9")
        let none = MachineBoardRig(tickets: [TicketJSON.wire(["identifier": nil, "projectId": nil, "number": nil])])
        try await none.live()
        #expect(none.store.board.displayId(of: none.task) == nil)
    }
}
