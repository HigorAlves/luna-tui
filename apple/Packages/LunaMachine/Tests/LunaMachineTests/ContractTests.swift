import Foundation
import Testing
@testable import LunaMachine

/// The wire types against JSON written by hand from the contract (RFC 0015); the backend's own captures
/// replace it, file by file, as each PR freezes them.
private func read<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T {
    try JSONDecoder().decode(T.self, from: Data(json.utf8))
}

private func sent<T: Encodable>(_ value: T) throws -> WireValue { try WireValue(encoding: value) }

@Suite struct TicketContractTests {
    private let full = #"""
    {"id":"t1","title":"Fix the lock","state":"in_session","column":"Build","number":14,"description":"why","criteria":["one","two"],"repo":"github.com/acme/app",
     "route":"feature","source":{"kind":"luna","by":"session"},"projectId":"p1","labels":["l1","l2"],"dueAt":"2026-12-09T00:00:00Z","manualPriority":"high",
     "estimateMinutes":50,"day":"2026-12-01","dayOrder":1.5,"startMinute":540,"order":12,"recurrenceId":null,"eventRef":null,"recipeId":"r1","dependsOn":["t0"],
     "hold":{"kind":"budget","scope":"project","spentUsd":8.4,"limitUsd":8},"execution":"session",
     "session":{"sessionId":"uuid","agent":"claude-code","client":"luna-notch","stage":"Build","status":"working","summary":null,
       "pr":{"repo":"github.com/acme/app","number":12,"state":"open"},"checks":null,"costUsd":1.2,"takenAt":"a","reportedAt":"b"},
     "actions":[{"id":"start","allowed":false,"reason":"a session holds it","confirm":null},{"id":"hold","allowed":true,"reason":null,"confirm":"Hold it?"}],
     "moves":[{"to":"Done","allowed":true,"reason":null,"confirm":"Close it?"},{"to":"Plan","allowed":false,"reason":"it is in a session","confirm":null}],
     "gate":null,"waitingOnYou":false,"running":false,"queued":false,"spentUsd":8.4,"createdAt":"c","updatedAt":"d","seq":4182}
    """#

    @Test func aTicketReadsWhole() throws {
        let t: MachineTicket = try read(full)
        #expect(t.number == 14 && t.column == .build && t.state == "in_session" && t.seq == 4182)
        #expect(t.source?.by == "session" && t.dependsOn == ["t0"] && t.criteria == ["one", "two"])
        #expect(t.plan.projectId == "p1" && t.plan.labels == ["l1", "l2"] && t.plan.manualPriority == .high && t.plan.startMinute == 540 && t.plan.dayOrder == 1.5)
        #expect(t.hold?.scope == .project && t.hold?.limitUsd == 8)
        #expect(t.execution == .session && t.session?.agent == .claudeCode && t.session?.stage == .build && t.session?.pr?.number == 12)
        #expect(t.action("start")?.reason == "a session holds it" && t.action("start")?.allowed == false)
        #expect(t.move(to: .done)?.confirm == "Close it?" && t.move(to: .plan)?.allowed == false)
    }

    /// The machine of today: none of the new fields.
    @Test func aTicketWithNoneOfTheNewFieldsReads() throws {
        let t: MachineTicket = try read(#"{"id":"t1","title":"x","state":"draft"}"#)
        #expect(t.column == .unknown && t.execution == .pipeline && t.actions.isEmpty && t.plan.labels.isEmpty && t.session == nil && t.gate == nil)
    }

    @Test func aFieldOfAnotherShapeTakesOnlyItselfAway() throws {
        let t: MachineTicket = try read(#"{"id":"t1","title":"x","state":"new_state","column":"Limbo","number":"LUNA-14","manualPriority":9,"labels":["a",4],"actions":[{"id":"a","allowed":true},{"oops":1}],"session":{"agent":"codex"},"execution":"orbit"}"#)
        #expect(t.column == .unknown && t.number == nil && t.plan.manualPriority == nil && t.plan.labels == ["a"])
        #expect(t.actions.map(\.id) == ["a"] && t.session == nil && t.execution == .unknown)
        // A gate that can't be read is never taken for none.
        let gated: MachineTicket = try read(#"{"id":"t1","title":"x","state":"awaiting_ship","gate":{"oops":1}}"#)
        #expect(gated.gate?.review?.unreadable.isEmpty == false)
    }

    /// `allowed` is true exactly when there is no reason.
    @Test func whatHasAReasonIsNotAllowedWhateverItSays() throws {
        #expect(try read(#"{"id":"a","allowed":true,"reason":"busy"}"#, as: MachineAction.self).allowed == false)
        #expect(try read(#"{"id":"a"}"#, as: MachineAction.self).allowed == false)
        #expect(try read(#"{"id":"request_changes","allowed":true,"reason":null,"confirm":null,"needsReason":true}"#, as: MachineAction.self).needsReason, "a send-back asks for a note first")
        #expect(try read(#"{"id":"approve","allowed":true,"reason":null,"confirm":null}"#, as: MachineAction.self).needsReason == false)
        #expect(try read(#"{"to":"Ship","allowed":true,"reason":null}"#, as: MachineMove.self).allowed)
    }

    @Test func thePlanFieldsAreTheContracts() {
        #expect(TicketPlan.Field.allCases.map(\.rawValue) == ["projectId", "labels", "dueAt", "manualPriority", "estimateMinutes", "day", "dayOrder", "startMinute", "order", "recurrenceId", "eventRef", "recipeId"])
        #expect(MachineColumn.allCases.filter { $0 != .unknown }.map(\.rawValue) == ["Intake", "Triage", "Plan", "Build", "Verify", "Evidence", "Ship", "Done"])
    }

    @Test func commentsAndSubtasksRead() throws {
        let comments: MachineList<TicketComment> = try read(#"{"comments":[{"id":"c1","taskId":"t1","author":"session","name":"Claude","body":"done","kind":"summary","at":"x","seq":9},{"id":"c2"}]}"#)
        #expect(comments.items.map(\.kind) == [.summary] && comments.items.first?.author == .session && comments.unreadable == 1)
        let subtasks: MachineList<TicketSubtask> = try read(#"{"subtasks":[{"id":"s1","taskId":"t1","text":"write it","done":true,"order":2,"seq":3}]}"#)
        #expect(subtasks.items.first?.done == true && subtasks.unreadable == 0)
        #expect(throws: DecodingError.self) { try read(#"{"oops":1}"#, as: MachineList<TicketSubtask>.self) }
    }

    @Test func aBatchGoesOutWithEachRowsKeyAndRefAndComesBack() throws {
        let a = TicketBatch.Row(key: "k-a", draft: TicketDraft(id: "ida", title: "A", by: .session, start: true))
        let b = TicketBatch.Row(key: "k-b", draft: TicketDraft(id: "idb", title: "B", by: .session), dependsOn: ["k-a"])
        #expect(try sent(TicketBatch([a, b])) == .object(["tickets": [
            .object(["ref": "k-a", "idempotencyKey": "k-a", "id": "ida", "title": "A", "source": .object(["kind": "luna", "by": "session"]), "start": true]),
            .object(["ref": "k-b", "idempotencyKey": "k-b", "id": "idb", "title": "B", "source": .object(["kind": "luna", "by": "session"]), "dependsOnRefs": ["k-a"]]),
        ]]))
        let answer: TicketBatchAnswer = try read(#"{"tickets":[{"ref":"a","id":"1","number":14,"created":true,"start":{"ok":true,"state":"triage"}},{"ref":"b","id":"2","number":15,"created":false,"start":{"ok":false,"error":"no_checkout","message":"none"}},{"ref":"c","id":"3","number":null,"created":true,"start":null}]}"#)
        #expect(answer.tickets.map(\.created) == [true, false, true])
        #expect(answer.tickets[1].start?.error == "no_checkout" && answer.tickets[2].start == nil && answer.tickets[2].number == nil)
    }

    @Test func movesSessionsAndHandOffsGoOutAsTheContractWritesThem() throws {
        #expect(try sent(TicketMoveRequest(to: .done, confirm: true)) == .object(["to": "Done", "confirm": true]))
        #expect(try sent(TicketMoveRequest(to: .triage)) == .object(["to": "Triage"]), "a move is { to, confirm? }: nothing else goes out")
        #expect(try sent(TicketTake(sessionId: "u", agent: .codex)) == .object(["sessionId": "u", "agent": "codex", "client": "luna-notch"]))
        var report = TicketReport(sessionId: "u", reportKey: "k")
        report.stage = .verify
        report.pr = .init(repo: "github.com/acme/app", number: 12)
        #expect(try sent(report) == .object(["sessionId": "u", "reportKey": "k", "stage": "Verify", "pr": .object(["repo": "github.com/acme/app", "number": 12])]))
        #expect(try sent(TicketHolder.session("u")) == .object(["sessionId": "u"]))
        #expect(try sent(TicketHandoff(by: .force, branch: "b")) == .object(["force": true, "branch": "b"]))
    }

    @Test func budgetsReadAndALimitLiftedIsNull() throws {
        let list: MachineList<MachineBudget> = try read(#"{"budgets":[{"scope":"day","id":"today","limitUsd":20,"spentUsd":3.5,"window":"24h","rev":2},{"scope":"galaxy","id":"g","limitUsd":null,"spentUsd":0,"window":null,"rev":0}]}"#)
        #expect(list.items.map(\.scope) == [.day, .unknown] && list.items[1].limitUsd == nil)
        #expect(try sent(MachineBudgetLimit(limitUsd: nil)) == .object(["limitUsd": .null]))
        #expect(try sent(MachineBudgetRaise(limitUsd: 12, gate: "g")) == .object(["limitUsd": 12, "gate": "g"]))
        let raised: MachineBudgetRaised = try read(#"{"budget":{"scope":"ticket","id":"t1","limitUsd":12,"spentUsd":8,"window":null,"rev":3},"task":{"id":"t1","title":"x","state":"implementing"}}"#)
        #expect(raised.task?.id == "t1" && raised.budget.rev == 3)
    }

    @Test func itsPathsAreTheContracts() {
        typealias P = MachineClient.TicketPaths
        #expect([P.batch, P.planFields("t"), P.move("t"), P.session("t"), P.handoff("t"), P.comment("t", "c"), P.subtasks("t"), P.budget(.repo, "github.com/a/b"), P.raise(.day, "today")].map(\.encoded)
            == ["/tasks/batch", "/tasks/t/plan-fields", "/tasks/t/move", "/tasks/t/session", "/tasks/t/handoff", "/tasks/t/comments/c", "/tasks/t/subtasks", "/budgets/repo/github.com%2Fa%2Fb", "/budgets/day/today/raise"])
    }
}

@Suite struct PlannerContractTests {
    @Test func everyEntityReads() throws {
        let project: PlannerProject = try read(#"{"id":"p1","seq":4,"name":"Luna","prefix":"LUNA","hue":210,"repo":"github.com/acme/app","recipeId":null,"archived":false,"budgetUsd":100}"#)
        #expect(project.prefix == "LUNA" && project.budgetUsd == 100)
        #expect(try read(#"{"id":"l1","seq":5,"name":"bug","hue":12,"excludedFromCapacity":true}"#, as: PlannerLabel.self).excludedFromCapacity)
        let template: PlannerTemplate = try read(#"{"id":"x","seq":1,"title":"Weekly","brief":"b","estimateMinutes":30,"manualPriority":"low","labels":["l1"],"subtasks":["one"],"projectId":"p1"}"#)
        #expect(template.subtasks == ["one"] && template.manualPriority == .low)
        let recurrence: PlannerRecurrence = try read(#"{"id":"r","seq":1,"rule":{"kind":"everyNDays","n":3},"startDay":"2026-12-01","atMinute":540,"templateId":"x","stoppedAfter":null}"#)
        #expect(recurrence.rule?.kind == .everyNDays && recurrence.rule?.n == 3)
        let view: PlannerView = try read(#"{"id":"v","seq":1,"name":"Mine","filter":{"project":"p1"},"options":null}"#)
        #expect(view.filter == .object(["project": "p1"]))
        #expect(try read(#"{"id":"2026-12-01","seq":1,"plannedAt":"x","shutDownAt":null}"#, as: PlannerDay.self).plannedAt == "x")
        #expect(try read(#"{"id":"f","seq":1,"taskId":null,"day":"2026-12-01","seconds":1500,"at":"x"}"#, as: PlannerFocus.self).seconds == 1500)
        #expect(try read(#"{"id":"rc","seq":1,"name":"TDD","agent":"claude","needsPlugin":null,"start":"go","reply":null,"phases":[],"doneWhen":"tests pass","model":"opus","mode":"plan"}"#, as: PlannerRecipe.self).phases == .array([]))
    }

    @Test func aListCarriesItsSeqAndOneBadItemLeavesTheRest() throws {
        let list: MachineList<PlannerLabel> = try read(#"{"items":[{"id":"l1","name":"bug"},{"name":"no id"}],"seq":4182}"#)
        #expect(list.items.map(\.id) == ["l1"] && list.seq == 4182 && list.unreadable == 1)
        // A rule this build doesn't know is none, never another.
        #expect(try read(#"{"id":"r","rule":{"kind":"weekly","days":"all"}}"#, as: PlannerRecurrence.self).rule == nil)
        #expect(try read(#"{"id":"r","rule":{"kind":"lunar"}}"#, as: PlannerRecurrence.self).rule?.kind == .unknown)
    }

    @Test func itsPathsAreTheContracts() {
        #expect(MachineClient.PlannerPaths.list(.label).encoded == "/planner/label")
        #expect(MachineClient.PlannerPaths.item(.day, "2026-12-01").encoded == "/planner/day/2026-12-01")
    }
}

@Suite struct InboxContractTests {
    @Test func theInboxReads() throws {
        let inbox: MachineInbox = try read(#"{"items":[{"key":"task:t1","kind":"ticket","taskId":"t1","split":"approve","title":"T","why":"approve plan","since":"x","actions":[{"id":"approve","allowed":true,"reason":null,"confirm":null}],"rev":0},{"key":"k2","split":"later"},{"split":"pr"}],"counts":{"approve":1,"all":2},"seq":12}"#)
        #expect(inbox.items.map(\.split) == [.approve, .unknown] && inbox.unreadable == 1 && inbox.count(.approve) == 1 && inbox.count(.stale) == 0 && inbox.seq == 12)
        #expect(throws: DecodingError.self) { try read("{}", as: MachineInbox.self) }
    }

    @Test func approveAllNamesEachGateAsItWasShown() throws {
        #expect(try sent(InboxApproveAll(split: .approve, gates: [.init(taskId: "t1", gate: "g1")])) == .object(["split": "approve", "gates": [.object(["taskId": "t1", "gate": "g1"])]]))
        let answer: InboxApproved = try read(#"{"results":[{"taskId":"t1","ok":true},{"taskId":"t2","ok":false,"error":"stale_gate","message":"moved on"}]}"#)
        #expect(answer.results.map(\.ok) == [true, false] && answer.results[1].error == "stale_gate")
    }

    @Test func theDigestAndTheNoticesRead() throws {
        let digest: MachineDigest = try read(#"{"since":"x","groups":[{"group":"needs_you","taskIds":["t1"]},{"group":"mystery","taskIds":[]}]}"#)
        #expect(digest.groups.map(\.group) == [.needsYou, .unknown])
        let notices: MachineList<MachineNotice> = try read(#"{"notices":[{"id":"n1","kind":"gate_overdue","ref":{"entity":"task","id":"t1"},"at":"x","seenAt":null}]}"#)
        #expect(notices.items.first?.kind == .gateOverdue && notices.items.first?.ref.id == "t1")
        #expect(try sent(NoticesSeen(ids: ["n1"])) == .object(["ids": ["n1"]]))
        #expect(try sent(DigestSeen(at: "x")) == .object(["at": "x"]))
        #expect(MachineClient.InboxPaths.approveAll.encoded == "/inbox/approve-all")
    }
}

@Suite struct JiraSlackContractTests {
    @Test func aRefNamesItsSiteOrItsWorkspace() throws {
        #expect(try sent(JiraRef(site: "acme.atlassian.net", key: "PLAT-1")) == .object(["site": "acme.atlassian.net", "key": "PLAT-1"]))
        #expect(try read(#"{"site":"acme.atlassian.net","project":"PLAT"}"#, as: JiraRepoTarget.self).project == "PLAT")
    }

    @Test func eachSiteAndWorkspaceFailsByItself() throws {
        let sites: MachineList<JiraSiteState> = try read(#"{"sites":[{"site":"a","error":null,"polledAt":"x"},{"site":"b","error":"refused","polledAt":null}]}"#)
        #expect(sites.items.map(\.error) == [nil, "refused"])
    }

    @Test func theirPathsKeepAnIdWhole() {
        #expect(MachineClient.JiraPaths.create("t").encoded == "/tasks/t/jira/create")
        #expect(MachineClient.SlackPaths.reply("T1:C1:17.5").encoded == "/slack/items/T1:C1:17.5/reply")
    }
}

@Suite struct GitHubContractTests {
    @Test func theAccountsRead() throws {
        let list: GitHubAccountList = try read(#"{"accounts":[{"id":"c1","host":"github.com","login":"me","polledAt":"x","error":null},{"login":"no id"}],"owners":{"github.com/acme":"c1"},"repos":{}}"#)
        #expect(list.accounts.map(\.login) == ["me"] && list.owners == ["github.com/acme": "c1"])
        #expect(try sent(GitHubAccountPick(account: nil)) == .object(["account": .null]))
    }

    @Test func whatWasPostedAndRunAgainReadsWhateverItsIdsAre() throws {
        #expect(try read(#"{"id":5123456789,"url":"u"}"#, as: GitHubPosted.self).id.text == "5123456789")
        #expect(try read(#"{"id":"IC_x","url":"u"}"#, as: GitHubPosted.self).id.text == "IC_x")
        #expect(try read(#"{"rerun":[1,"2"]}"#, as: GitHubRerunAnswer.self).rerun.map(\.text) == ["1", "2"])
        #expect(try sent(GitHubRerun(runIds: ["77"])) == .object(["runIds": .array(["77"])]))
        #expect(try sent(GitHubRerun()) == .object([:]))
        let patch: GitHubFilePatch = try read(#"{"path":"a.swift","previousPath":null,"patch":"@@","truncated":true}"#)
        #expect(patch.truncated)
    }

    @Test func theNewFormsNameARepositoryAndNoPath() throws {
        #expect(try sent(GitHubOpenPR(repo: "github.com/acme/app", branch: "b", title: "t", draft: true)) == .object(["repo": "github.com/acme/app", "branch": "b", "title": "t", "draft": true]))
        #expect(try sent(GitHubClone(repo: "github.com/acme/app")) == .object(["repo": "github.com/acme/app"]))
    }

    @Test func itsPathsAreTheContracts() {
        typealias P = MachineClient.GitHubPaths
        #expect(P.comments("acme/app", 4).encoded == "/github/prs/acme/app/4/comments")
        #expect(P.resolve("github.com/acme/app", 4, thread: "PRRT_x").encoded == "/github/prs/acme/app/4/threads/PRRT_x/resolve")
        #expect(P.repoAccount(host: "github.com", owner: "acme", name: "app").encoded == "/github/accounts/repos/github.com/acme/app")
        #expect(!P.pull("app", 4).isUsable)
    }
}

@Suite struct OpsContractTests {
    @Test func aJobReads() throws {
        let job: MachineJob = try read(#"{"id":"j1","kind":"release_notes","state":"done","startedAt":"x","finishedAt":"y","error":null,"result":{"text":"notes"}}"#)
        #expect(job.kind == .releaseNotes && job.isOver && job.result == .object(["text": "notes"]))
        #expect(try read(#"{"id":"j2","kind":"dance","state":"resting"}"#, as: MachineJob.self).isOver == false)
        #expect(try sent(MachineJobRequest(kind: .economyImport, input: ["repo": "github.com/acme/app"])) == .object(["kind": "economy_import", "input": .object(["repo": "github.com/acme/app"])]))
    }

    @Test func aLogPageAndAnArtifactRead() throws {
        let page: RunLogPage = try read(#"{"lines":[{"n":7,"at":"x","text":"building"},{"n":"eight"}],"next":8}"#)
        #expect(page.lines.map(\.n) == [7] && page.next == 8)
        #expect(try read(#"{"lines":[],"next":null}"#, as: RunLogPage.self).next == nil)
        // `path` stays beside the new fields until B8; this build never reads it.
        #expect(try read(#"{"id":"a","path":"/host/x","name":"x.png","href":"/tasks/t/artifacts/a"}"#, as: MachineArtifact.self).name == "x.png")
    }

    @Test func itsPathsAreTheContracts() {
        typealias P = MachineClient.OpsPaths
        #expect([P.job("j"), P.logStream(task: "t", run: "r"), P.artifact(task: "t", "a"), P.ticket("PLAT-1", "approve")].map(\.encoded)
            == ["/jobs/j", "/tasks/t/runs/r/log/stream", "/tasks/t/artifacts/a", "/tickets/PLAT-1/approve"])
    }
}

@Suite struct SettingsContractTests {
    @Test func anAreaIsItsEnvelopeAndItsValuesAsTheyCame() throws {
        let area: MachineSettingsArea = try read(#"{"area":"jira","rev":7,"enabled":true,"values":{"repos":{"github.com/acme/app":{"site":"a","project":"PLAT"}}}}"#)
        let undecided: MachineSettingsArea = try read(#"{"area":"jira","rev":7,"enabled":false,"decided":false}"#)
        let older: MachineSettingsArea = try read(#"{"area":"jira","rev":0,"enabled":false}"#)
        #expect(area.isDecided && !undecided.isDecided && !older.isDecided, "one that doesn't say, at rev 0")
        #expect(try read(#"{"area":"jira","rev":0,"enabled":true,"decided":true}"#, as: MachineSettingsArea.self).isDecided)
        #expect(area.area == .jira && area.rev == 7 && area.enabled && area.values["repos"] != nil)
        #expect(MachineSettingsArea.Name.allCases.filter { $0 != .unknown }.map(\.rawValue) == ["github", "jira", "slack", "tickets", "planner", "budgets", "inbox", "machine", "docker"])
        // What says not whether it is on is never taken for off: two would write.
        #expect(throws: DecodingError.self) { try read(#"{"area":"jira","rev":7,"values":{}}"#, as: MachineSettingsArea.self) }
    }

    @Test func aPatchIsSentOnItsRevAndOnlyWhatItNames() async throws {
        let wire = Wire(200, #"{"area":"jira","rev":8,"enabled":true,"values":{}}"#)
        let area = try await wire.client.patch(.jira, MachineSettingsPatch(enabled: true), rev: 7)
        #expect(area.rev == 8 && wire.last?.httpMethod == "PATCH" && wire.last?.url?.path() == "/settings/jira")
        #expect(wire.last?.value(forHTTPHeaderField: "If-Match") == "7" && wire.lastBody == .object(["enabled": true]))
        let stale = Wire(409, #"{"error":"stale_rev","message":"m","current":{"area":"jira","rev":9,"enabled":false,"values":{}}}"#)
        await #expect {
            try await stale.client.patch(.jira, MachineSettingsPatch(values: ["a": 1]), rev: 7)
        } throws: { ($0 as? MachineError)?.current(as: MachineSettingsArea.self)?.rev == 9 }
    }

    @Test func aCredentialReadsAndHoldsNoSecret() async throws {
        let body = #"{"credentials":[{"id":"c1","kind":"jira","set":true,"last4":"9f2a","source":"store","host":"acme.atlassian.net","identity":{"site":"acme.atlassian.net","accountId":"5b","displayName":"Me","timeZone":"UTC"},"scopes":null,"updatedAt":"x","problem":null},{"id":"env-github","kind":"github","set":true,"last4":null,"source":"env","host":"github.com","identity":{"id":42,"login":"me"},"scopes":["repo"],"updatedAt":null,"problem":{"code":"missing_scope","message":"needs repo"}},{"id":"c3","kind":"fax","source":"moon"}]}"#
        let list = try await Wire(200, body).client.credentials()
        #expect(list.map(\.kind) == [.jira, .github, .unknown] && list.map(\.source) == [.store, .env, .unknown])
        #expect(list[0].identity?.accountId == "5b" && list[0].last4 == "9f2a" && list[1].identity?.id == "42" && list[1].problem?.code == .missingScope)
        #expect(list[2].isSet == false)
    }

    @Test func aSecretIsSentInItsOwnBodyAndNeverPrinted() async throws {
        let secret = MachineCredentialSecret.slack(userToken: "xoxp-very-secret", appToken: "xapp-very-secret")
        #expect(try sent(secret) == .object(["kind": "slack", "userToken": "xoxp-very-secret", "appToken": "xapp-very-secret"]))
        var dumped = ""
        dump(secret, to: &dumped)
        for text in ["\(secret)", String(reflecting: secret), String(describing: [secret]), dumped] { #expect(!text.contains("very-secret"), "\(text)") }
        #expect(try sent(MachineCredentialSecret.github(token: "t")) == .object(["kind": "github", "host": "github.com", "token": "t"]))
        #expect(try sent(MachineCredentialSecret.jira(site: "a", email: "e", token: "t", cloudId: "c")) == .object(["kind": "jira", "site": "a", "email": "e", "token": "t", "cloudId": "c"]))
        let wire = Wire(201, #"{"id":"c9","kind":"slack","set":true,"source":"store"}"#)
        #expect(try await wire.client.addCredential(secret).id == "c9")
        #expect(wire.last?.httpMethod == "POST" && wire.last?.url?.absoluteString == "http://127.0.0.1:4318/settings/credentials")
        #expect(wire.last?.value(forHTTPHeaderField: "Idempotency-Key") == nil)
        _ = try? await wire.client.replaceCredential("env-slack", with: secret)
        #expect(wire.last?.httpMethod == "PUT" && wire.last?.url?.path() == "/settings/credentials/env-slack")
    }

    @Test func aTestSaysYesOrWhyNotAndAConflictIsARefusal() async throws {
        let yes = try await Wire(200, #"{"ok":true,"identity":{"teamId":"T1","teamName":"Acme","userId":"U1","userName":"me"},"scopes":["chat:write"],"expiresAt":null}"#).client.testCredential("c1")
        #expect(yes.ok && yes.identity?.teamId == "T1")
        let no = try await Wire(200, #"{"ok":false,"error":"unauthorized","message":"it refused"}"#).client.testCredential("c1")
        #expect(!no.ok && no.error == .unauthorized && no.message == "it refused")
        await #expect { try await Wire(409, #"{"error":"identity_taken","message":"by c2"}"#).client.testCredential("c1") } throws: { ($0 as? MachineError)?.refusal == .identityTaken }
        let gone = Wire(204, "")
        try await gone.client.deleteCredential("c1")
        #expect(gone.last?.httpMethod == "DELETE")
    }

    @Test func theCapabilitiesReadWhateverNamesTheirSites() async throws {
        let caps = try await Wire(200, #"{"version":"2.6.0","areas":[{"id":"jira","enabled":true,"sites":["a.atlassian.net",{"id":"b.atlassian.net"}]},{"id":"tickets","enabled":false},{"enabled":true}]}"#).client.capabilities()
        #expect(caps.version == "2.6.0" && caps.areas.map(\.id) == ["jira", "tickets"])
        #expect(caps.area("jira")?.sites == ["a.atlassian.net", "b.atlassian.net"] && caps.area("tickets")?.enabled == false)
    }
}
