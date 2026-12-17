import AppKit
import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

@MainActor
struct MachineOpsDomainTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()
    /// The token of the machine this Mac has set up: taken away, the machine is gone and what was read goes.
    private final class Token: @unchecked Sendable { var kept = true }
    private let token = Token()

    static let backlog = #"[{"id":"b1","title":"Fix the webhook","repo":"/w/shop","size":"M","demand":3,"score":1,"stale":false,"addedAt":"x"}]"#
    static let drafts = #"{"drafts":[{"id":"q:acme/api","kind":"questionnaire","repo":"acme/api","title":"t","text":"x","status":"waiting","hash":"h1","targets":[]}]}"#
    static let tickets = #"[{"key":"PAY-1","canonical":{"tool":"jira","title":"x"},"drafts":[{"id":"d1","kind":"needs_info","status":"waiting","text":"t","hash":"h1"}]}]"#
    static let repos = #"[{"repo":"/w/shop","image":{"inUse":"x","pendingBase":"ghcr.io/acme/base:2"},"graph":{"on":false}}]"#

    private func answerAll() {
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"i1","slots":{"max":3,"active":1,"draining":false}}"#)
        machine.answer("GET /tasks", 200, #"[{"id":"t1","title":"Build it","state":"implementing","route":"build","updatedAt":"x","running":true,"seq":1},{"id":"t2","title":"Idle","state":"draft","route":"build","updatedAt":"x","running":false,"seq":2}]"#)
        machine.answer("GET /backlog", 200, Self.backlog)
        machine.answer("GET /tickets", 200, Self.tickets)
        machine.answer("GET /compliance/drafts", 200, Self.drafts)
        machine.answer("GET /repos", 200, Self.repos)
        machine.answer("GET /engines", 200, "[]")
        machine.answer("GET /metrics", 200, #"{"since":"x","until":"y","byRepo":[],"byEngine":[]}"#)
        machine.answer("GET /economy", 200, #"{"facts":[{"id":"f1","state":"active","text":"CI=1"}]}"#)
    }

    private func up() async -> (MachineConnection, MachineOpsDomain) {
        fake.on = false
        answerAll()
        let c = MachineConnection(client: MachineClient(transport: machine, tokens: { [token] _ in token.kept ? "t" : nil }), isTestHost: false, host: fake.host, running: { _ in [] },
                                  workspace: NotificationCenter(), now: { [fake] in fake.now }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let d = MachineOpsDomain(link: c.link, now: { [fake] in fake.now }, wait: { _ in try await Task.sleep(for: .milliseconds(2)) })
        c.register(d)
        c.configurationChanged()
        await eventually("live") { d.status == .live }
        return (c, d)
    }

    private func stop(_ c: MachineConnection) {
        token.kept = false
        c.configurationChanged()
    }

    @Test func nothingIsReadWhileTheModeIsNotShown() async {
        let (c, d) = await up()
        machine.changed(.backlog); machine.changed(.tickets); machine.changed(.floor)
        machine.entityDeleted(.label, "l1", seq: 9)
        await eventually("heard") { d.stale.contains(.backlog) && d.stale.contains(.tickets) }
        #expect(Set(machine.requests) == ["GET /health", "GET /tasks"])
        stop(c)
    }

    @Test func shownItReadsTheViewAndWhatTheSidebarCounts() async {
        let (c, d) = await up()
        d.show(.backlog)
        await eventually("read") { d.backlog.value?.count == 1 && d.tickets.value != nil && d.drafts.value != nil && d.repos.value != nil }
        #expect(machine.count("GET /metrics") == 0 && machine.count("GET /economy") == 0)
        #expect(d.count(.backlog) == 1 && d.count(.tickets) == 1 && d.count(.compliance) == 1 && d.waits(.tickets) && !d.waits(.backlog))
        let before = machine.count("GET /backlog")
        machine.answer("GET /backlog", 200, "[]")
        machine.changed(.backlog)
        await eventually("again") { d.backlog.value == [] }
        #expect(machine.count("GET /backlog") == before + 1 && machine.count("GET /tickets") == 1, "only what changed")
        d.show(nil)
        machine.changed(.backlog)
        await eventually("stale") { d.stale.contains(.backlog) }
        #expect(machine.count("GET /backlog") == before + 1)
        d.show(.backlog)
        await eventually("on showing") { machine.count("GET /backlog") == before + 2 }
        stop(c)
    }

    @Test func theFloorIsItsWindowsAndItsHealth() async {
        let (c, d) = await up()
        d.show(.floor)
        await eventually("read") { d.floor.value != nil }
        #expect(d.floor.value?.health?.pool?.max == 3 && d.floor.value?.week != nil && d.floor.value?.month != nil)
        // One repository's numbers: its own windows, and still a row for each.
        let before = machine.calls.filter { $0.key == "GET /metrics" }.count
        d.focusFloor(OpsRepo("/w/shop"))
        await eventually("focused") { machine.calls.filter { $0.key == "GET /metrics" }.count >= before + 4 }
        #expect(machine.calls.suffix(8).contains { $0.query == ["since": "30d", "repo": "/w/shop"] })
        stop(c)
    }

    /// A machine without one of the areas says so in that one alone.
    @Test func oneAreaFailingLeavesTheOthers() async {
        let (c, d) = await up()
        machine.refuse("GET /compliance/drafts", 503, "compliance_off", message: "Compliance is off on this machine.")
        machine.refuse("GET /metrics", 500, "boom", message: "No numbers.")
        d.show(.compliance)
        await eventually("read") { d.drafts.problem != nil && d.backlog.value != nil }
        #expect(d.drafts.problem == "Compliance is off on this machine." && d.drafts.value == nil && d.problem == nil)
        d.show(.floor)
        await eventually("floor") { d.floor.value != nil }
        #expect(d.floor.value?.week == nil && d.floor.value?.health != nil && d.floor.problem == "No numbers.")
        d.showEconomy(OpsRepo("/w/shop"))
        d.show(.economy)
        await eventually("economy") { d.economy.value != nil }
        machine.refuse("GET /economy", 404, "not_found", message: "no")
        d.refresh(.economy)
        await eventually("off") { d.economyOff }
        stop(c)
    }

    @Test func aWriteIsSentOnceAndItsListIsReadAgain() async {
        let (c, d) = await up()
        d.show(.backlog)
        await eventually("read") { d.backlog.value != nil }
        machine.answer("POST /backlog/b1/bump", 200, "{}")
        #expect(await d.act(on: "b1", .backlog) { try await $0.backlog(.bump, "b1") } == nil)
        #expect(machine.count("POST /backlog/b1/bump") == 1 && machine.count("GET /backlog") == 2)
        machine.refuse("POST /backlog/b1/promote", 409, "not_schedulable", message: "It waits for b2.")
        #expect(await d.act(on: "b1", .backlog) { try await $0.backlog(.promote, "b1") } == "It waits for b2.")
        #expect(d.refusals["b1"] == "It waits for b2." && d.busy.isEmpty)
        machine.hold("POST /backlog/b1/bump")
        let pending = Task { await d.act(on: "b1", .backlog) { try await $0.backlog(.bump, "b1") } }
        await eventually("busy") { d.busy == ["b1"] }
        #expect(await d.act(on: "b1", .backlog) { try await $0.backlog(.bump, "b1") } == "The Harness is still answering", "twice is once")
        machine.release("POST /backlog/b1/bump")
        _ = await pending.value
        #expect(machine.count("POST /backlog/b1/bump") == 2 && d.refusals["b1"] == nil)
        stop(c)
    }

    @Test func offlineNothingIsSentAndWhatWasReadStays() async {
        let (c, d) = await up()
        d.show(.backlog)
        await eventually("read") { d.backlog.value != nil }
        machine.fail("GET /health", .cannotConnectToHost)
        machine.drop()
        await eventually("down") { d.away != nil }
        for _ in 0..<40 { #expect(d.away?.contains("isn't running") == true && d.offline == "the Harness can't be reached", "each try included"); try? await Task.sleep(for: .milliseconds(1)) }
        #expect(d.backlog.value?.count == 1 && d.offline == "the Harness can't be reached")
        #expect(await d.act(on: "b1", .backlog) { try await $0.backlog(.bump, "b1") } == "The Harness can't be reached; nothing was sent")
        #expect(machine.count("POST /backlog/b1/bump") == 0)
        stop(c)
        #expect(d.backlog.value == nil && d.offline != nil && d.away == nil)
    }

    // MARK: Jobs

    private static let spec = #"{"kind":"spec","spec":{"frames":[{"id":"1:2","name":"Home","states":[]}]}}"#

    @Test func aJobIsStartedOnceAndItsReportComesWhenItIsDone() async {
        let (c, d) = await up()
        d.show(.design)
        machine.answer("POST /jobs", 202, #"{"id":"j1","kind":"design_spec","state":"running","startedAt":"x"}"#)
        #expect(await d.start(.designSpec, input: ["link": "https://figma.com/x"], repo: OpsRepo("github.com/acme/app"), about: "https://figma.com/x") == nil)
        #expect(machine.last("POST /jobs")?.json == .object(["kind": "design_spec", "input": .object(["repo": "github.com/acme/app", "link": "https://figma.com/x"])]))
        #expect(machine.last("POST /jobs")?.headers["Idempotency-Key"]?.isEmpty == false)
        #expect(d.jobs.map(\.state) == [.running] && d.reports.isEmpty)
        machine.answer("GET /jobs/j1", 200, #"{"id":"j1","kind":"design_spec","state":"done","startedAt":"x","finishedAt":"y","result":\#(Self.spec)}"#)
        machine.changed(.job, #""id":"j1","state":"done""#)
        await eventually("report") { d.reports.count == 1 }
        #expect(d.reports.first?.report.title == "Design spec · 1 frame" && d.reports.first?.link == "https://figma.com/x" && d.jobs.first?.state == .done)
        stop(c)
        #expect(d.reports.isEmpty && d.jobs.isEmpty)
    }

    @Test func aMachineWithoutJobsIsAskedTheRouteItself() async {
        let (c, d) = await up()
        machine.answer("POST /design/audit", 200, #"{"kind":"audit","target":"staging","level":"AA","mode":"gate","findings":[]}"#)
        #expect(await d.start(.designAudit, input: ["target": "staging"], repo: OpsRepo("/w/shop"), about: "staging") == nil)
        await eventually("report") { d.reports.count == 1 }
        #expect(machine.last("POST /design/audit")?.json == .object(["repo": "/w/shop", "target": "staging"]) && d.jobs.first?.state == .done)
        machine.refuse("POST /design/audit", 422, "no_target", message: "No target named prod.")
        _ = await d.start(.designAudit, input: ["target": "prod"], repo: OpsRepo("/w/shop"), about: "prod")
        await eventually("failed") { d.jobs.first?.state == .failed }
        #expect(d.jobs.first?.problem == "No target named prod.")
        stop(c)
    }

    @Test func aJobStoppedByThePersonIsCancelled() async {
        let (c, d) = await up()
        machine.hold("POST /design/audit")
        _ = await d.start(.designAudit, input: ["target": "staging"], repo: OpsRepo("/w/shop"), about: "staging")
        await eventually("asked") { machine.count("POST /design/audit") == 1 }
        await d.cancel(d.jobs[0])
        #expect(d.jobs.first?.state == .cancelled)
        machine.answer("POST /jobs", 202, #"{"id":"j2","kind":"economy_import","state":"queued"}"#)
        machine.answer("DELETE /jobs/j2", 204, "")
        _ = await d.start(.economyImport, input: [:], repo: OpsRepo("acme/app"), about: "acme/app")
        await d.cancel(d.jobs[0])
        #expect(machine.count("DELETE /jobs/j2") == 1)
        stop(c)
    }

    /// Nothing tells when a proof ends: it is asked while it runs and Repos is shown, and at no other time.
    @Test func aProofIsAskedOnlyWhileItRunsAndReposIsShown() async {
        let (c, d) = await up()
        d.show(.repos)
        await eventually("read") { d.repos.value != nil }
        machine.answer("POST /repos/config/prove", 202, #"{"id":"p1","repoPath":"/w/shop","state":"running"}"#)
        machine.answer("GET /repos/config/prove/p1", 200, #"{"id":"p1","state":"running"}"#)
        #expect(await d.prove(OpsRepo("/w/shop")) == nil)
        #expect(machine.last("POST /repos/config/prove")?.json == .object(["repoPath": "/w/shop"]))
        await eventually("asked") { machine.count("GET /repos/config/prove/p1") > 1 }
        d.show(.floor)
        try? await Task.sleep(for: .milliseconds(20))
        let resting = machine.count("GET /repos/config/prove/p1")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(machine.count("GET /repos/config/prove/p1") == resting)
        machine.answer("GET /repos/config/prove/p1", 200, #"{"id":"p1","state":"failed","error":"no luna.yaml"}"#)
        d.show(.repos)
        await eventually("done") { d.proofs["/w/shop"]?.summary == "no luna.yaml" }
        let done = machine.count("GET /repos/config/prove/p1")
        try? await Task.sleep(for: .milliseconds(30))
        #expect(machine.count("GET /repos/config/prove/p1") == done)
        stop(c)
    }
}
