import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// Jira read and written by the machine, over `FakeMachine` speaking luna-tui's shapes.
@MainActor
struct MachineJiraDomainTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()
    private let acme = JiraRef(site: "acme.atlassian.net", key: "PLAT-412")

    private nonisolated static func row(_ key: String, site: String = "acme.atlassian.net", task: String? = nil, refused: String? = nil) -> String {
        let reason = refused.map { "\"\($0)\"" } ?? "null"
        return #"{"id":"\#(site)/\#(key)","site":"\#(site)","key":"\#(key)","url":"https://\#(site)/browse/\#(key)","project":"PLAT","summary":"\#(key) words","status":"To Do","statusCategory":"new","issueType":"Bug","priority":"High","dueAt":null,"labels":["a"],"updated":"x","assignee":null,"reporter":null,"taskId":\#(task.map { "\"\($0)\"" } ?? "null"),"actions":[{"id":"comment","allowed":\#(refused == nil),"reason":\#(reason),"confirm":null}]}"#
    }
    private nonisolated static func page(_ rows: [String], _ sites: String = #"{"site":"acme.atlassian.net","error":null,"problem":null,"readAt":"2026-12-01T10:00:00Z","stale":false}"#) -> String {
        #"{"issues":[\#(rows.joined(separator: ","))],"sites":[\#(sites)],"cursor":null}"#
    }
    private nonisolated static func site(_ name: String, problem: String = "null") -> String {
        #"{"site":"\#(name)","url":"https://\#(name)","credential":"c-\#(name)","identity":{"accountId":"A1","displayName":"Higor","timeZone":"America/Sao_Paulo"},"tokenExpiresAt":"2026-12-12T00:00:00Z","polledAt":null,"error":null,"problem":\#(problem),"backoffUntil":null}"#
    }
    private nonisolated static func status(_ sites: String...) -> String { #"{"configured":true,"site":null,"tokenExpiresAt":null,"error":null,"sites":[\#(sites.joined(separator: ","))]}"# }

    private func script(sites: String = status(site("acme.atlassian.net"))) {
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"i1"}"#)
        machine.answer("GET /tasks", 200, "[]")
                machine.answer("GET /jira/status", 200, sites)
        machine.respond("GET /jira/issues") { call in
            switch call.query["view"] {
            case "mine": (200, Self.page([Self.row("PLAT-412", task: "6F1B7E10-0000-4000-8000-000000000001"), Self.row("PLAT-1", refused: "acme is limiting")]))
            case "done": (200, Self.page([Self.row("PLAT-9")]))
            default: (200, Self.page([Self.row("PLAT-50")]))
            }
        }
        machine.answer("GET /projects/6f1b7e10-0000-4000-8000-0000000000aa/settings", 200, #"{"rev":1,"source":"person","importedAt":null,"values":{},"effective":{"jira":{"site":"acme.atlassian.net","project":"PLAT","intake":{"jql":"project = PLAT"},"on":{"implementing":"In Progress","awaiting_approval":"Ready"},"comments":"gates","branch":"{type}/{key}-{slug}"}},"secrets":[]}"#)
        machine.answer("GET /planner/project", 200, #"{"items":[{"id":"6f1b7e10-0000-4000-8000-0000000000aa","seq":1,"name":"app","prefix":"LUNA","repo":"github.com/acme/app"}],"seq":1}"#)
    }

    private func make() -> (MachineConnection, MachineJiraDomain) {
        let c = MachineConnection(client: MachineClient(transport: machine, tokens: fake.tokens), isTestHost: false, host: fake.host, running: { _ in [] },
                                  workspace: NotificationCenter(), now: { [fake] in fake.now }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let d = MachineJiraDomain(link: c.link, now: { [fake] in fake.now }, pause: { _ in })
        c.register(d)
        return (c, d)
    }

    private func started(_ what: (MachineConnection, MachineJiraDomain) async throws -> Void) async rethrows {
        let (c, d) = make()
        c.configurationChanged()
        await eventually("live") { d.status == .live }
        try await what(c, d)
        fake.on = false
        c.configurationChanged()
    }

    // MARK: Reading

    @Test func everySiteIsReadAndEachIssueSaysWhoseItIs() async {
        script()
        await started { _, d in
            let r = d.reads
            #expect(r.assigned.map(\.id) == ["acme.atlassian.net/PLAT-412", "acme.atlassian.net/PLAT-1"] && r.doneThisWeek.count == 1 && r.intake.count == 1)
            #expect(r.assigned[0].ticketId == UUID(uuidString: "6F1B7E10-0000-4000-8000-000000000001") && r.assigned[1].off["comment"] == "acme is limiting")
            #expect(r.sites.map(\.site) == ["acme.atlassian.net"] && r.sites[0].account?.timeZone == "America/Sao_Paulo" && r.sites[0].tokenExpires != nil)
            let p = try? #require(r.projects[UUID(uuidString: "6f1b7e10-0000-4000-8000-0000000000aa")!])
            #expect(p?.projectKey == "PLAT" && p?.site == "acme.atlassian.net" && p?.status(for: .build) == "In Progress" && p?.status(for: .approved) == "Ready" && p?.intakeJQL == "project = PLAT" && p?.branch == "{type}/{key}-{slug}")
        }
    }

    @Test func whatItReadsIsTheStores() async {
        script()
        let store = JiraStore()
        let (c, d) = make()
        d.onReads = { store.take($0) }
        c.configurationChanged()
        await eventually("connected") { store.state == .connected && store.assigned.count == 2 }
        #expect(store.lastRead == fake.now && store.canRead)
        machine.fail("GET /health", .cannotConnectToHost)
        machine.drop()
        await eventually("down") { if case .failed(let why) = store.state { why.contains("isn't running") } else { false } }
        #expect(store.assigned.count == 2, "what was read stays")
        machine.fail("GET /health", nil)
        fake.on = false
        c.configurationChanged()
        store.forget()
        #expect(store.assigned.isEmpty && !store.canRead, "off, nothing of it is kept")
    }

    /// One that fails says so, and its rows and the other's stay.
    @Test func aSiteThatFailsBlanksNoOther() async {
        script(sites: Self.status(Self.site("acme.atlassian.net"), Self.site("home.atlassian.net", problem: #"{"code":"unauthorized","message":"home refused the token"}"#)))
        machine.respond("GET /jira/issues") { _ in
            (200, Self.page([Self.row("PLAT-412"), Self.row("PLAT-412", site: "home.atlassian.net")],
                            #"{"site":"acme.atlassian.net","error":null,"problem":null,"readAt":"x","stale":false},{"site":"home.atlassian.net","error":"home refused the token","problem":null,"readAt":null,"stale":true}"#))
        }
        await started { _, d in
            #expect(Set(d.reads.assigned.map(\.id)).count == 2 && d.reads.mixes)
            #expect(d.reads.sites.map(\.problem) == [nil, "home refused the token"] && d.reads.sites[1].isRefused)
        }
    }

    @Test func noSiteIsNotSetUpAndAsksForNoList() async {
        script(sites: #"{"configured":false,"site":null,"tokenExpiresAt":null,"error":null,"sites":[]}"#)
        var last: JiraMachineReads?
        let (c, d) = make()
        d.onReads = { last = $0 }
        c.configurationChanged()
        await eventually("live") { d.status == .live }
        #expect(last?.state == .notSetUp && machine.count("GET /jira/issues") == 0)
        fake.on = false
        c.configurationChanged()
    }

    @Test func aWordOfTheMachinesReadsItAgainOnce() async {
        script()
        await started { _, d in
            let before = machine.count("GET /jira/status")
            machine.changed(.jira, #""site":"acme.atlassian.net""#)
            machine.changed(.settings, #""area":"jira","rev":2"#)
            machine.changed(.settings, #""area":"slack","rev":2"#)
            await eventually("again") { machine.count("GET /jira/status") > before }
            try? await Task.sleep(for: .milliseconds(80))
            #expect(machine.count("GET /jira/status") <= before + 2)
        }
    }

    @Test func aPingReadsYourIssuesOnceTheyAreFiveMinutesOld() async {
        script()
        await started { _, d in
            let before = machine.count("GET /jira/status")
            await d.pinged()
            #expect(machine.count("GET /jira/status") == before)
            fake.now += 301
            await d.pinged()
            #expect(machine.count("GET /jira/status") == before + 1 && d.reads.readAt == fake.now)
        }
    }

    /// A read again that fails leaves the list and says why.
    @Test func aReadAgainThatFailsKeepsTheList() async {
        script()
        await started { _, d in
            var last: JiraMachineReads?
            d.onReads = { last = $0 }
            machine.answer("GET /jira/status", 502, #"{"error":"jira_failed","message":"Jira answered 500"}"#)
            await d.refresh()
            #expect(d.reads.assigned.count == 2 && last?.state == .failed("Jira answered 500"))
            script()
            await d.refresh()
            #expect(last?.state == .connected)
        }
    }

    @Test func aProjectsWordChangedReadsItsJiraAgain() async {
        script()
        await started { _, d in
            let before = machine.count("GET /projects/6f1b7e10-0000-4000-8000-0000000000aa/settings")
            machine.changed(.project, #""id":"6f1b7e10-0000-4000-8000-0000000000aa""#)
            await eventually("again") { machine.count("GET /projects/6f1b7e10-0000-4000-8000-0000000000aa/settings") > before }
        }
    }

    // MARK: Writing

    @Test func eachWriteNamesItsSiteAndCarriesItsKey() async throws {
        script()
        machine.answer("POST /jira/issues/acme.atlassian.net/PLAT-412/comments", 201, #"{"id":"1","url":"u"}"#)
        machine.answer("POST /jira/issues/acme.atlassian.net/PLAT-412/transitions", 200, String(Self.row("PLAT-412").dropLast()) + #","description":"d","components":[],"comments":[]}"#)
        machine.answer("POST /tasks/6f1b7e10-0000-4000-8000-000000000001/jira", 200, #"{"id":"t","title":"x","state":"draft"}"#)
        try await started { _, d in
            try await d.comment("seen", on: acme, key: "k1")
            #expect(machine.last("POST /jira/issues/acme.atlassian.net/PLAT-412/comments")?.headers["Idempotency-Key"] == "k1")
            let moved = try await d.move(acme, transition: "31", fields: ["resolution": "Fixed"], key: "k2")
            #expect(moved.id == acme.id && moved.description == "d")
            try await d.link(acme, ticket: UUID(uuidString: "6F1B7E10-0000-4000-8000-000000000001")!)
            #expect(machine.last("POST /tasks/6f1b7e10-0000-4000-8000-000000000001/jira")?.json == ["key": "PLAT-412", "site": "acme.atlassian.net"])
        }
    }

    /// Nothing is queued: what can't be sent is refused in words, and nothing goes when the machine is back.
    @Test func offlineNothingIsSentNorKept() async {
        script()
        let (c, d) = make()
        c.configurationChanged()
        await eventually("live") { d.status == .live }
        machine.fail("GET /health", .cannotConnectToHost)
        machine.drop()
        await eventually("down") { if case .down = d.status { true } else { false } }
        let sent = machine.count("POST /jira/issues/acme.atlassian.net/PLAT-412/comments")
        await #expect(throws: JiraMachineRefusal.self) { try await d.comment("late", on: acme, key: "k") }
        #expect(d.offline?.contains("isn't running") == true)
        machine.fail("GET /health", nil)
        await eventually("back") { d.status == .live }
        #expect(machine.count("POST /jira/issues/acme.atlassian.net/PLAT-412/comments") == sent)
        fake.on = false
        c.configurationChanged()
    }

    @Test func theMachinesRefusalsAreSaidInItsWords() async {
        script()
        machine.refuse("POST /jira/issues", 409, "site_required", message: "several Jira sites are configured: name one")
        machine.refuse("POST /jira/issues/acme.atlassian.net/PLAT-412/comments", 409, "idempotency_pending", message: "it may have been sent")
        await started { _, d in
            do { _ = try await d.create(MachineJiraNewIssue(site: "a", project: "P", issueType: "Task", summary: "s", description: ""), key: "k"); Issue.record("made") }
            catch { #expect(JiraMachineWords.words(error) == "several Jira sites are configured: name one") }
            do { try await d.comment("x", on: acme, key: "k"); Issue.record("sent") } catch { #expect(JiraMachineWords.mayHaveGone(error)) }
        }
    }

    // MARK: Import

    private let edit = JiraImportEdit(title: "Mine", description: "d", criteria: [])

    @Test func anImportMakesTheTicketThenPutsTheSheetOnItThenStarts() async throws {
        script()
        machine.answer("POST /jira/import", 201, #"{"results":[{"site":"acme.atlassian.net","key":"PLAT-412","ok":true,"taskId":"6f1b7e10-0000-4000-8000-000000000001","created":true,"start":null}]}"#)
        let at = "/tasks/6f1b7e10-0000-4000-8000-000000000001"
        machine.answer("GET \(at)", 200, #"{"task":{"id":"t","title":"PLAT-412 words","description":"d","state":"draft","column":"Intake","number":52,"projectId":"6f1b7e10-0000-4000-8000-0000000000aa","seq":3}}"#)
        machine.answer("PATCH \(at)", 200, #"{"id":"t","title":"Mine","description":"d","state":"draft","column":"Intake","number":52,"projectId":"6f1b7e10-0000-4000-8000-0000000000aa","seq":4}"#)
        machine.answer("POST \(at)/start", 200, #"{"id":"t","title":"Mine","state":"triage","column":"Triage","number":52,"projectId":"6f1b7e10-0000-4000-8000-0000000000aa","seq":5}"#)
        try await started { _, d in
            let made = try await d.importIssue(acme, edit: edit, start: true, key: "k")
            #expect(made.created && made.started && made.name == "LUNA-52" && made.column == "Triage" && made.problem == nil)
            #expect(machine.last("PATCH \(at)")?.json == ["title": "Mine"] && machine.last("POST /jira/import")?.headers["Idempotency-Key"] == "k")
        }
    }

    /// The ticket is there: what didn't go is said, and only that is tried again.
    @Test func editsTheMachineRefusedAreSaidAndTriedAgainAlone() async throws {
        script()
        machine.answer("POST /jira/import", 201, #"{"results":[{"site":"acme.atlassian.net","key":"PLAT-412","ok":true,"taskId":"6f1b7e10-0000-4000-8000-000000000001","created":true,"start":null}]}"#)
        let at = "/tasks/6f1b7e10-0000-4000-8000-000000000001"
        machine.answer("GET \(at)", 200, #"{"task":{"id":"t","title":"PLAT-412 words","description":"d","state":"draft","column":"Intake","number":52,"seq":3}}"#)
        machine.refuse("PATCH \(at)", 409, "stale_seq", message: "the title changed")
        try await started { _, d in
            let made = try await d.importIssue(acme, edit: edit, start: true, key: "k")
            #expect(made.problem == "the title changed" && !made.started)
            machine.answer("PATCH \(at)", 200, #"{"id":"t","title":"Mine","state":"draft","column":"Intake","number":52,"seq":4}"#)
            machine.answer("POST \(at)/start", 200, #"{"id":"t","title":"Mine","state":"triage","column":"Triage","number":52,"seq":5}"#)
            let again = await d.finish(made, edit: edit, start: true)
            #expect(again.problem == nil && again.started && machine.count("POST /jira/import") == 1)
        }
    }

    @Test func anIssueAnOpenTicketHoldsIsThatTicketsAndNothingOfTheSheetsIsPutOnIt() async throws {
        script()
        machine.answer("POST /jira/import", 201, #"{"results":[{"site":"acme.atlassian.net","key":"PLAT-412","ok":true,"taskId":"6f1b7e10-0000-4000-8000-000000000001","created":false,"start":null}]}"#)
        try await started { _, d in
            let made = try await d.importIssue(acme, edit: edit, start: true, key: "k")
            #expect(!made.created && !made.started && !machine.requests.contains { $0.hasPrefix("PATCH /tasks") || $0.hasSuffix("/start") })
        }
    }

    @Test func anIssueTheMachineCouldntImportIsSaid() async {
        script()
        machine.answer("POST /jira/import", 201, #"{"results":[{"site":"acme.atlassian.net","key":"PLAT-412","ok":false,"error":"no_issue","message":"Jira has no issue PLAT-412"}]}"#)
        await started { _, d in
            do { _ = try await d.importIssue(acme, edit: edit, start: false, key: "k"); Issue.record("made") }
            catch { #expect(JiraMachineWords.words(error) == "Jira has no issue PLAT-412") }
        }
    }
}

/// Why a comment can't be posted: no machine, the machine's reason, else the issue's own.
@MainActor
struct JiraCommentOffTests {
    @Test func noMachineTheMachinesReasonThenTheIssuesOwn() {
        #expect(JiraMachineWords.commentOff(machine: nil, issue: nil) == "Off: the Harness can't be reached")
        let machine = StubJiraMachine()
        #expect(JiraMachineWords.commentOff(machine: machine, issue: nil) == nil)
        #expect(JiraMachineWords.commentOff(machine: machine, issue: "Jira doesn't let you comment here.") == "Off: jira doesn't let you comment here")
        machine.offline = "The Harness isn't running."
        #expect(JiraMachineWords.commentOff(machine: machine, issue: "Jira doesn't let you comment here.") == "Off: the Harness isn't running")
    }
}
