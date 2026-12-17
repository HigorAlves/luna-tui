import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A ticket's verbs: what each asks, and the one request it is.
@MainActor
struct TicketVerbsTests {
    private func rig(_ ticket: [String: WireValue]) async throws -> (MachineBoardRig, TicketVerbs) {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(ticket)])
        try await rig.live()
        let store = rig.store
        return (rig, TicketVerbs(source: rig.domain, store: { store }, approver: { "Ana" }))
    }

    private func ticket(_ rig: MachineBoardRig) -> MachineTicket { rig.domain.tickets[TicketJSON.id.uuidString.lowercased()]! }
    private func answer(_ prompt: KeyPrompt, _ reply: KeyPrompt.Reply = .yes) -> String? { prompt.send(reply) }
    private func taken(_ rig: MachineBoardRig, _ route: String) -> WireValue? { rig.machine.last("POST \(rig.path)/\(route)")?.json }
    private func gate(_ state: String, _ requested: WireValue = [:], _ approve: WireValue = TicketJSON.action("approve")) -> [String: WireValue] {
        ["state": .string(state), "column": "Plan", "waitingOnYou": true, "gate": ["id": "g1", "state": .string(state), "requested": requested], "actions": [approve, TicketJSON.action("request_changes"), TicketJSON.action("reject")]]
    }

    @Test func anApprovalNamesItsGateAndItsApprover() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_approval", ["brief": "b", "risk": ["level": "high"]]))
        rig.machine.answer("POST \(rig.path)/decision", 200, TicketJSON.text(TicketJSON.wire(["state": "implementing", "column": "Build", "seq": 110])))
        let prompt = try #require(verbs.prompt(.approve, ticket(rig)))
        #expect(prompt.question == "Approve the plan? · 1 of 2 approvers" && prompt.accepts == .yOrReturn && prompt.facts.first?.value == "LUNA-14")
        #expect(answer(prompt) == nil)
        await eventually("approved") { rig.task.columnId == "build" }
        #expect(taken(rig, "decision") == ["decision": "approved", "gate": "g1", "approver": "Ana"])
    }

    private let inSession: [String: WireValue] = ["state": "in_session", "column": "Build", "execution": "session", "actions": [TicketJSON.action("handoff"), TicketJSON.action("end_session")],
                                                  "session": ["sessionId": "0f8c1d1e-0000-4000-8000-0000000000ff", "agent": "claude_code", "status": "working"]]

    /// Handed to the machine, its pipeline works it: this Mac's session is stopped before the machine is asked.
    @Test func handingOffStopsThisMacsSessionFirst() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(inSession)])
        try await rig.live()
        let session = UUID(uuidString: "0F8C1D1E-0000-4000-8000-0000000000FF")!, store = rig.store
        var order: [String] = []
        let verbs = TicketVerbs(source: rig.domain, store: { store }, approver: { nil }, here: { _ in .init(session: session) {
            order.append("stopped, \(rig.machine.count("POST \(rig.path)/handoff")) asked")
        } })
        rig.machine.answer("POST \(rig.path)/handoff", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 130])))
        let prompt = try #require(verbs.prompt(.handOff, ticket(rig)))
        #expect(prompt.facts.contains(.init(label: "Its session here", value: "Is stopped first")))
        #expect(answer(prompt, .text("Half done")) == nil)
        await eventually("handed over") { rig.task.columnId == "triage" }
        #expect(order == ["stopped, 0 asked"] && taken(rig, "handoff") == ["sessionId": .string(session.uuidString.lowercased()), "note": "Half done"])
    }

    /// One elsewhere can't be stopped from here: said before it is asked.
    @Test func handingOffAnothersSessionSaysItIsntStopped() async throws {
        let (rig, verbs) = try await rig(inSession)
        rig.machine.answer("POST \(rig.path)/handoff", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 130])))
        let prompt = try #require(verbs.prompt(.handOff, ticket(rig)))
        #expect(prompt.facts.contains(.init(label: "Its session", value: "Isn't this Mac's, and isn't stopped")))
        #expect(answer(prompt, .text("")) == nil)
        await eventually("handed over") { rig.task.columnId == "triage" }
        #expect(taken(rig, "handoff") == ["force": true])
    }

    @Test func theDuplicateGatesKeyAsksWhichOne() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_setup", ["kind": "dedup", "candidates": [["id": "c1", "slot": 1, "title": "Same", "score": 0.8]]]))
        rig.machine.answer("POST \(rig.path)/dedup", 200, TicketJSON.text(TicketJSON.wire(["seq": 130])))
        let prompt = try #require(verbs.prompt(.dedup, ticket(rig)))
        #expect(prompt.question == "Is LUNA-14 a duplicate?" && verbs.prompt(.approve, ticket(rig)) == nil, "it can't be approved by another way")
    }

    /// An issue is linked on its site: the one named, or the only one the machine has.
    @Test func aLinkNamesItsSite() async throws {
        let (rig, verbs) = try await rig([:])
        rig.machine.answer("POST \(rig.path)/jira", 200, TicketJSON.text(TicketJSON.wire(["jira": ["key": "PLAT-12", "site": "acme.atlassian.net"], "seq": 110])))
        rig.machine.answer("GET /jira/status", 200, #"{"configured":true,"sites":[{"site":"acme.atlassian.net"}]}"#)
        #expect(answer(try #require(verbs.prompt(.jira, ticket(rig))), .text("plat-12")) == nil)
        await eventually("linked") { rig.task.jira?.key == "PLAT-12" }
        #expect(taken(rig, "jira") == ["key": "PLAT-12", "site": "acme.atlassian.net"])
        // With no address of its own it has its site's.
        #expect(rig.task.jira?.url == "https://acme.atlassian.net/browse/PLAT-12")
        rig.machine.answer("GET /jira/status", 200, #"{"configured":true,"sites":[{"site":"a.net"},{"site":"b.net"}]}"#)
        #expect(answer(try #require(verbs.prompt(.jira, ticket(rig))), .text("plat-13")) == nil)
        await eventually("asked which") { rig.store.refusal?.why.contains("Name its site") == true }
        #expect(rig.machine.count("POST \(rig.path)/jira") == 1)
    }

    /// The board's own link keeps the site its address is on.
    @Test func theBoardsLinkCarriesItsSite() {
        #expect(MachineBoardChanges.typed(JiraLink(key: "PLAT-12", url: "https://acme.atlassian.net/browse/PLAT-12"))?.site == "acme.atlassian.net")
        #expect(MachineBoardChanges.typed(JiraLink(key: "PLAT-12", url: ""))?.site == nil)
    }

    /// The gate moved on between the question and the yes: nothing is sent.
    @Test func aGateThatMovedOnIsNotAnswered() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_approval"))
        let prompt = try #require(verbs.prompt(.sendBack, ticket(rig)))
        rig.says(gate("awaiting_approval").merging(["gate": ["id": "g2", "state": "awaiting_approval", "requested": [:]]]) { $1 }, seq: 120)
        #expect(answer(prompt, .text("Too big")) == "LUNA-14 moved on; nothing was sent")
        try await Task.sleep(for: .milliseconds(30))
        #expect(rig.machine.count("POST \(rig.path)/decision") == 0)
    }

    /// What merges, posts or closes is y's alone, and says so first.
    @Test func whatLeavesTheMachineIsAnsweredByYAlone() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_ship", ["gate": "ship_approval"], TicketJSON.action("approve", confirm: "This merges the pull request.")))
        let prompt = try #require(verbs.prompt(.ship, ticket(rig)))
        #expect(prompt.accepts == .yOnly && prompt.facts.contains(.init(label: "Then", value: "This merges the pull request.")))
        #expect(TicketGateKeys.bindings.first { $0.action == .ship }!.risk.accepts(prompt))
        for action in [TicketGateKeys.Action.reject] {
            let p = try #require(verbs.prompt(action, ticket(rig)))
            #expect(p.accepts == .yOnly, "\(action)")
        }
    }

    private func reviewGate() -> [String: WireValue] {
        gate("awaiting_ship", ["actions": [["kind": "pr_review_post", "payload": ["event": "COMMENT", "body": "Fine.", "comments": [["path": "a.ts", "line": 3, "side": "RIGHT", "body": "[Nit] one"], ["path": "b.ts", "line": 1, "body": "two"]]]]]]).merging(["route": "review"]) { $1 }
    }

    /// An untouched review is posted as drafted: no `edits`. One you changed rides with the approval, and the question shows it whole.
    @Test func aReviewYouChangedIsPostedAsShown() async throws {
        let (rig, verbs) = try await rig(reviewGate())
        rig.machine.answer("POST \(rig.path)/decision", 200, TicketJSON.text(TicketJSON.wire(["state": "done", "column": "Done", "seq": 110])))
        let first = try #require(verbs.prompt(.ship, ticket(rig)))
        #expect(first.question == "Post this review?" && first.verb == "Post" && !first.facts.contains { $0.label == "Edited" })
        #expect(first.facts.contains { $0.label == "Body" && $0.value == "Fine." })
        let draft = try #require(ticket(rig).gate?.review)
        verbs.reviewEditor.change(draft) { $0.setEvent(.requestChanges); $0.remove(commentAt: 1) }
        let prompt = try #require(verbs.prompt(.ship, ticket(rig)))
        #expect(prompt.facts.first { $0.label == "Verdict" }?.value == "Request changes")
        #expect(prompt.facts.contains { $0.label == "Edited" } && !prompt.facts.contains { $0.label == "b.ts:1" })
        #expect(answer(prompt) == nil)
        await eventually("posted") { taken(rig, "decision") != nil }
        #expect(taken(rig, "decision") == ["decision": "approved", "gate": "g1", "edits": ["event": "REQUEST_CHANGES", "comments": [["path": "a.ts", "line": 3, "side": "RIGHT", "body": "[Nit] one"]]]])
    }

    @Test func anUntouchedReviewSendsNoEdits() async throws {
        let (rig, verbs) = try await rig(reviewGate())
        rig.machine.answer("POST \(rig.path)/decision", 200, TicketJSON.text(TicketJSON.wire(["state": "done", "column": "Done", "seq": 110])))
        #expect(answer(try #require(verbs.prompt(.ship, ticket(rig)))) == nil)
        await eventually("posted") { taken(rig, "decision") != nil }
        #expect(taken(rig, "decision") == ["decision": "approved", "gate": "g1"])
    }

    @Test func aReviewThatCantBeReadWholeIsNotPosted() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_ship", ["actions": [["kind": "pr_review_post", "payload": ["event": "SHRUG", "body": "x"]]]]).merging(["route": "review"]) { $1 })
        let prompt = try #require(verbs.prompt(.ship, ticket(rig)))
        #expect(prompt.question == "This review can't be read whole here" && answer(prompt) == nil)
        try await Task.sleep(for: .milliseconds(20))
        #expect(rig.machine.count("POST \(rig.path)/decision") == 0)
    }

    @Test func theCoveragePickerExcusesWhatIsTicked() async throws {
        let plan: WireValue = ["brief": "b", "plan": ["acceptance_criteria": [["id": "C1", "text": "One"], ["id": "C2", "text": "Two"]]], "coverageReport": ["gaps": ["C1", "C2"]]]
        let (rig, verbs) = try await rig(gate("awaiting_approval", plan))
        rig.machine.answer("POST \(rig.path)/decision", 409, #"{"error":"coverage_gaps","message":"C2 has no scenario."}"#)
        let prompt = try #require(verbs.prompt(.excuse, ticket(rig)))
        guard case .rows(let rows) = prompt.body else { Issue.record("no rows"); return }
        #expect(rows.rows.map(\.title) == ["One", "Two"] && rows.needed != nil && prompt.accepts == .yOnly)
        _ = answer(prompt, .rows(["C1": "on", "C2": "off"]))
        await eventually("refused") { rig.store.refusal?.why == "C2 has no scenario." }
        #expect(taken(rig, "decision")?["untestable"] == ["C1"] && taken(rig, "decision")?["approver"] == nil, "a name only where two are needed")
    }

    @Test func theRecordSendsOnlyWhatYouChanged() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_approval").merging(["record": ["kind": "bug", "size": "S", "riskPrelim": "low", "editedFields": [], "qa": []]]) { $1 })
        rig.machine.answer("PATCH \(rig.path)/record", 200, TicketJSON.text(TicketJSON.wire()))
        let prompt = try #require(verbs.prompt(.record, ticket(rig)))
        _ = answer(prompt, .rows(["kind": "bug", "size": "M", "riskPrelim": "low", "typeOfWork": "Not set", "priority": "P1"]))
        await eventually("sent") { rig.machine.count("PATCH \(rig.path)/record") == 1 }
        #expect(rig.machine.last("PATCH \(rig.path)/record")?.json == ["size": "M", "priority": "P1"])
    }

    @Test func aWorktreeWithCommitsIsAskedAboutAgain() async throws {
        let (rig, verbs) = try await rig(["worktreePath": "/x", "actions": [TicketJSON.action("remove_worktree")]])
        rig.machine.answer("POST \(rig.path)/worktree/remove", 409, #"{"error":"unpushed_commits","message":"2 commits were never pushed."}"#)
        _ = answer(try #require(verbs.prompt(.worktree, ticket(rig))))
        await eventually("asked") { rig.store.asking != nil }
        #expect(rig.store.asking?.message == "2 commits were never pushed." && rig.store.asking?.destructive == true)
        rig.store.asking?.yes(nil)
        await eventually("discarded") { rig.machine.last("POST \(rig.path)/worktree/remove")?.query == ["discard": "true"] }
    }

    @Test func dedupIsAnsweredByItsSlotOrNeither() async throws {
        let (rig, verbs) = try await rig(gate("awaiting_setup", ["kind": "dedup", "candidates": [["id": "c1", "slot": 1, "title": "Same"], ["id": "c2", "slot": 2, "title": "Alike"]]]))
        rig.machine.answer("POST \(rig.path)/dedup", 200, TicketJSON.text(TicketJSON.wire()))
        let prompt = try #require(verbs.dedup(ticket(rig)))
        guard case .pick(let pick) = prompt.body else { Issue.record("no list"); return }
        #expect(pick.options.map(\.key) == ["1", "2", "r", "n"] && prompt.accepts == .yOnly)
        _ = answer(prompt, .pick("c2"))
        await eventually("sent") { taken(rig, "dedup") == ["choice": "duplicate", "of": ["c2"]] }
    }

    @Test func aRaiseGoesAboveTheSpendWithItsGate() async throws {
        let (rig, verbs) = try await rig(gate("escalated").merging(["hold": ["kind": "budget", "scope": "ticket", "spentUsd": 8.4, "limitUsd": 8]]) { $1 })
        let prompt = try #require(verbs.prompt(.raise, ticket(rig)))
        guard case .pick(let pick) = prompt.body else { Issue.record("no list"); return }
        #expect(pick.options.map(\.title) == ["$10.50", "$12.60", "$16.80"])
        rig.machine.answer("POST /budgets/ticket/\(TicketJSON.id.uuidString.lowercased())/raise", 200, TicketJSON.text(["budget": ["scope": "ticket", "id": "x", "limitUsd": 12.6, "spentUsd": 8.4], "task": TicketJSON.wire(["state": "implementing", "column": "Build", "seq": 140])]))
        _ = answer(prompt, .pick(pick.options[1].id))
        await eventually("raised") { rig.task.columnId == "build" }
        #expect(rig.machine.last("POST /budgets/ticket/\(TicketJSON.id.uuidString.lowercased())/raise")?.json == ["limitUsd": 12.6, "gate": "g1"])
    }

    @Test func severalAtOnceAreOneQuestionAndEachRefusalIsNamed() async throws {
        let other = UUID().uuidString.lowercased()
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(), TicketJSON.wire(["id": .string(other), "number": 15, "title": "Other"])])
        try await rig.live()
        let store = rig.store
        let verbs = TicketVerbs(source: rig.domain, store: { store }, approver: { nil })
        rig.machine.answer("POST \(rig.path)/start", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 150])))
        rig.machine.answer("POST /tasks/\(other)/start", 409, #"{"error":"no_checkout","message":"The machine has no checkout of it."}"#)
        let marked = rig.domain.tickets.values.sorted { ($0.number ?? 0) < ($1.number ?? 0) }
        let prompt = try #require(verbs.prompt(.start, marked: marked))
        #expect(prompt.question == "Start 2 tickets?" && prompt.accepts == .yOnly)
        _ = answer(prompt)
        await eventually("said") { rig.store.refusal != nil }
        #expect(rig.store.refusal?.why == "1 of 2 started. LUNA-15: The machine has no checkout of it." && rig.task.columnId == "triage")
        #expect(verbs.prompt(.record, marked: marked) == nil)
    }
}
