import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

private func task(_ id: String, state: String = "awaiting_ship", gate: String = "g1") -> String {
    #"{"id":"\#(id)","title":"Review","state":"\#(state)","route":"review","waitingOnYou":true,"updatedAt":"x","source":{"kind":"github_pr","repo":"acme/web","number":28},"gate":{"id":"\#(gate)","state":"\#(state)","requested":{"actions":[{"kind":"pr_review_post","target":"u","payload":{"event":"APPROVE","body":"\#(gate)","comments":[]}}]}}}"#
}

private func pr(_ n: Int = 28, task: String = "null") -> String {
    #"{"repo":"acme/web","number":\#(n),"title":"PR","url":"https://github.com/acme/web/pull/\#(n)","author":"me","mine":true,"reviewRequested":false,"isDraft":false,"headRef":"f","baseRef":"main","fromFork":false,"reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"success","passed":1,"total":1,"failed":[],"all":[]},"unresolvedThreads":0,"split":"mine","localPath":null,"task":\#(task),"updatedAt":"2026-11-27T10:00:00Z"}"#
}

private func snapshot(_ prs: [String] = [pr()], polledAt: String? = "2026-11-27T10:01:00Z", error: String? = nil) -> String {
    #"{"prs":[\#(prs.joined(separator: ","))],"polledAt":\#(polledAt.map { "\"\($0)\"" } ?? "null"),"error":\#(error.map { "\"\($0)\"" } ?? "null")}"#
}

/// The connection's loop against a scripted machine.
@MainActor
struct MachineConnectionLoopTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()

    /// `watchdog` steps the quiet watchdog and reads the host's clock, so a quiet stream needs no real time.
    private func connection(quiet: TimeInterval = 45, watchdog: ManualSleeper? = nil) -> MachineConnection {
        machine.answer("GET /health", 200, #"{"ok":true,"reposDir":"/Users/me/Developer"}"#)
        machine.answer("GET /github/prs", 200, snapshot())
        machine.answer("GET /jira/status", 200, #"{"configured":false,"site":null,"tokenExpiresAt":null,"error":null,"sites":[]}"#)
        machine.answer("GET /github/prs/all", 200, snapshot([pr(), pr(29)]))
        machine.answer("GET /tasks", 200, "[\(task("t1"))]")
        let client = MachineClient(transport: machine, tokenPath: "/tmp/t", token: fake.token)
        let fake = fake
        let watch: @Sendable (TimeInterval) async throws -> Void = { seconds in
            if let watchdog { await watchdog.sleep(.seconds(seconds)) } else { try await Task.sleep(for: .seconds(seconds)) }
        }
        return MachineConnection(client: client, isTestHost: false, host: fake.host, running: { [$0.github, $0.jira] }, quietLimit: quiet,
                                 now: watchdog == nil ? { Date() } : { fake.now }, pause: { _ in await Task.yield() }, watch: watch)
    }

    private func live(_ c: MachineConnection) async {
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
    }

    private func stop(_ c: MachineConnection) {
        fake.on = false
        c.configurationChanged()
    }

    @Test func onConnectItReadsTheListsAndTheTasksAfterTheStreamIsOpen() async {
        let c = connection()
        await live(c)
        // Where to resume, then the stream, then the reads: nothing falls between them. These tasks name no
        // seq (an older machine's), so nothing can resume after that list and the tasks are read again.
        #expect(machine.streams == 1)
        // The two domains read at once, so the Jira read may land anywhere among the GitHub reads; each keeps its own order.
        let requests = machine.requests
        #expect(Array(requests.prefix(2)) == ["GET /health", "GET /tasks"])
        #expect(requests.dropFirst(2).filter { $0 != "GET /jira/status" } == ["GET /settings/github", "GET /github/accounts", "GET /github/prs", "GET /github/prs/all", "GET /tasks"])
        #expect(requests.filter { $0 == "GET /jira/status" }.count == 1)
        #expect(c.github.tasks.keys.sorted() == ["t1"])
        #expect(c.reposDir == "/Users/me/Developer")
        // "Read … ago" is the machine's poll, not the moment it was heard.
        #expect(fake.inboxes.last?.readAt == MachineGitHub.date("2026-11-27T10:01:00Z"))
        stop(c)
    }

    @Test func aReconnectClearsTheTasksTheMachineNoLongerHas() async {
        let c = connection()
        await live(c)
        machine.answer("GET /tasks", 200, "[]")
        machine.drop()
        await eventually("reconnected") { machine.streams == 2 && c.github.status == .live }
        #expect(c.github.tasks.isEmpty)
        stop(c)
    }

    @Test func aDeletedOrEndedTaskLeavesAndAnUnreadableOneIsLoggedByTypeAndIdAlone() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(task("t1")),\(task("t2")),\(task("t3")),\(task("old", state: "archived"))]")
        await live(c)
        #expect(c.github.tasks.keys.sorted() == ["t1", "t2", "t3"])
        machine.send("task.deleted", #"{"type":"task.deleted","id":"t1","seq":2}"#)
        machine.send("task.updated", #"{"type":"task.updated","task":\#(task("t2", state: "closed")),"seq":3}"#)
        machine.send("task.updated", #"{"type":"task.updated","task":{"id":"t3","title":"secret words"},"seq":4}"#)
        await eventually("all gone") { c.github.tasks.isEmpty }
        #expect(fake.logged.contains("Harness: couldn't read task.updated t3"))
        #expect(!fake.logged.joined().contains("secret words"))
        stop(c)
    }

    @Test func aRowNamingATaskItDoesntHoldReadsIt() async {
        let c = connection()
        machine.answer("GET /tasks/t9", 200, #"{"task":\#(task("t9")),"stageRuns":[]}"#)
        await live(c)
        machine.send("github.prs", #"{"type":"github.prs","snapshot":\#(snapshot([pr(28, task: #"{"id":"t9","state":"reviewing","route":"review"}"#)]))}"#)
        await eventually("t9") { c.github.tasks["t9"] != nil }
        #expect(machine.count("GET /tasks/t9") == 1)
        stop(c)
    }

    @Test func aSnapshotThatNeverPolledReplacesNothing() async {
        let c = connection()
        await live(c)
        let had = fake.inboxes.count, all = fake.alls.count
        c.heard(.githubPRs(PrSnapshot(prs: [], polledAt: nil, error: "GitHub refused the token")))
        c.heard(.githubAllPRs(PrSnapshot(prs: [], polledAt: nil, error: nil)))
        #expect(fake.inboxes.count == had && fake.alls.count == all)
        #expect(fake.errors == ["GitHub refused the token"])
        #expect(c.github.inbox?.prs.count == 1 && c.github.all?.prs.count == 2)
        stop(c)
    }

    @Test func aPingReadsTheListsAgainOnceTheIntervalHasPassed() async {
        let c = connection()
        await live(c)
        machine.send("ping")
        try? await Task.sleep(for: .milliseconds(60))
        #expect(machine.count("GET /github/prs") == 1)
        fake.now += 121
        machine.send("ping")
        await eventually("read again") { machine.count("GET /github/prs") == 2 && fake.inboxes.count == 2 }
        stop(c)
    }

    @Test func aReadLandingAfterTheFlagGoesOffBringsNothingBack() async {
        let c = connection()
        await live(c)
        machine.answer("POST /github/prs/refresh", 200, snapshot())
        machine.answer("POST /github/prs/all/refresh", 202, snapshot())
        machine.hold("POST /github/prs/refresh")
        machine.hold("POST /github/prs/all/refresh")
        let one = Task { await c.github.refresh() }, two = Task { await c.github.refreshAll() }
        await eventually("asked") { machine.count("POST /github/prs/refresh") == 1 && machine.count("POST /github/prs/all/refresh") == 1 }
        stop(c)
        let had = fake.inboxes.count, alls = fake.alls.count
        machine.release("POST /github/prs/refresh")
        machine.release("POST /github/prs/all/refresh")
        _ = await one.value; _ = await two.value
        #expect(c.github.inbox == nil && c.github.all == nil && c.github.tasks.isEmpty)
        #expect(fake.inboxes.count == had && fake.alls.count == alls)
    }

    @Test func aFailedAllReadKeepsTheOldOne() async {
        let c = connection()
        await live(c)
        machine.answer("GET /github/prs/all", 502, #"{"error":"github_failed","message":"no"}"#)
        machine.drop()
        await eventually("reconnected") { machine.streams == 2 && c.github.status == .live }
        #expect(c.github.all?.prs.count == 2)
        stop(c)
    }

    @Test func aStreamThatGoesQuietIsDroppedAndOpenedAgain() async {
        let dog = ManualSleeper()
        let c = connection(quiet: 45, watchdog: dog)
        await live(c)
        await eventually("watching") { dog.waitingCount == 1 }
        fake.now += 46
        dog.fire()
        await eventually("opened again") { machine.streams >= 2 }
        stop(c)
    }

    @Test func itKeepsWhatCameBackUntilItIsLiveAgain() async {
        let c = connection()
        machine.answer("GET /health", 401, #"{"error":"unauthorized","message":"no"}"#)
        let slow = MachineConnection(client: c.client, isTestHost: false, host: fake.host, running: { [$0.github, $0.jira] }, pause: { _ in try await Task.sleep(for: .seconds(60)) })
        #expect(slow.problem == nil)
        slow.configurationChanged()
        await eventually("down") { slow.status == .down("The Harness refused Luna's token.") }
        #expect(slow.problem == .tokenRefused("The Harness refused Luna's token."))
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        slow.reconnect()
        await eventually("live") { slow.status == .live }
        #expect(slow.problem == nil)
        stop(slow)
    }

    @Test func eachMachineErrorIsOneKindOfProblem() {
        typealias P = HarnessUnavailable.Problem
        #expect(P(.unreachable("refused", at: "127.0.0.1:4318")) == .unreachable("The Harness isn't running at 127.0.0.1:4318."))
        #expect(P(.unauthorized) == .tokenRefused("The Harness refused Luna's token."))
        #expect(P(.noToken(path: "/t")) == .noToken(MachineError.noToken(path: "/t").message))
        #expect(P(.noRemoteToken(at: "h")) == .noToken("Luna has no token for the Harness at h."))
        #expect(P(.unsendable) == .badAddress(MachineError.unsendable.message))
        #expect(P(.noAnswer) == .other(MachineError.noAnswer.message))
        #expect(P(.undecodable("x")) == .other("The Harness answered something Luna can't read (x)."))
        #expect(P(.api(status: 503, code: "not_ready", message: "Starting.")) == .other("Starting."))
    }

    @Test func refreshSaysTheMachinesRefusalAndWhileDownTriesTheConnectionAgain() async {
        let c = connection()
        machine.answer("GET /health", 401, #"{"error":"unauthorized","message":"no"}"#)
        let slow = MachineConnection(client: c.client, isTestHost: false, host: fake.host, running: { [$0.github, $0.jira] }, pause: { _ in try await Task.sleep(for: .seconds(60)) })
        slow.configurationChanged()
        await eventually("down") { slow.github.status == .down("The Harness refused Luna's token.") }
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        #expect(await slow.github.refresh() == .reconnecting)
        await eventually("live") { slow.github.status == .live }
        machine.answer("POST /github/prs/refresh", 429, #"{"error":"github_rate_limited","message":"GitHub's limit: try at 14:00"}"#)
        #expect(await slow.github.refresh() == .refused("GitHub's limit: try at 14:00"))
        machine.answer("POST /github/prs/refresh", 200, snapshot(error: "GitHub said no"))
        #expect(await slow.github.refresh() == .refused("GitHub said no"))
        machine.answer("POST /github/prs/refresh", 200, snapshot())
        #expect(await slow.github.refresh() == .read)
        stop(slow)
    }

    @Test func aDecisionSendsItsGateAndAStaleOneReadsTheNewDraft() async throws {
        let c = connection()
        await live(c)
        let shown = try #require(c.github.tasks["t1"])
        machine.answer("POST /tasks/t1/decision", 409, #"{"error":"stale_gate","message":"the gate moved on"}"#)
        machine.answer("GET /tasks/t1", 200, #"{"task":\#(task("t1", gate: "g2"))}"#)
        #expect(await c.github.decide(shown, .approved) == .stale)
        #expect(machine.body("POST /tasks/t1/decision") == ["decision": "approved", "gate": "g1"])
        #expect(c.github.tasks["t1"]?.gate?.id == "g2")
        stop(c)
    }

    /// The machine went away, or the Mac slept, before it answered: nothing was learned, so it is asked again.
    /// Five that use up their whole wait never keep the three behind them from being asked.
    @Test func aNamedTaskWhoseReadHadntBegunAtSleepIsNotAsked() async {
        let c = connection()
        await live(c)
        let named = try! JSONDecoder().decode(PrSnapshot.self, from: Data(snapshot([pr(28, task: #"{"id":"t9","state":"reviewing","route":"review"}"#)]).utf8))
        c.github.heard(.githubPRs(named))
        // As sleep, in the same turn: the read is only a task yet.
        c.link.epoch += 1
        try? await Task.sleep(for: .milliseconds(60))
        #expect(machine.count("GET /tasks/t9") == 0)
        stop(c)
    }

    @Test func anOlderListNeverReplacesANewerOneUntilTheStreamIsReadAgain() async {
        let c = connection()
        fake.now = MachineGitHub.date("2026-11-27T12:00:00Z")!
        await live(c)
        let at = { (time: String, n: Int) in snapshot([pr(n)], polledAt: "2026-11-27T\(time)Z") }
        machine.answer("POST /github/prs/refresh", 200, at("10:02:00", 2))
        machine.hold("POST /github/prs/refresh")
        let asked = Task { await c.github.refresh() }
        await eventually("asked") { machine.count("POST /github/prs/refresh") == 1 }
        machine.send("github.prs", #"{"type":"github.prs","snapshot":\#(at("10:03:00", 3))}"#)
        await eventually("pushed") { c.github.inbox?.prs.map(\.number) == [3] }
        machine.send("github.prs", #"{"type":"github.prs","snapshot":\#(at("10:02:30", 4))}"#)
        machine.send("task.updated", #"{"task":\#(task("later"))}"#)
        await eventually("heard") { c.github.tasks["later"] != nil }
        #expect(c.github.inbox?.prs.map(\.number) == [3])
        // What the user asked for always counts.
        machine.release("POST /github/prs/refresh")
        #expect(await asked.value == .read)
        #expect(c.github.inbox?.prs.map(\.number) == [2])
        // All repos the same.
        machine.send("github.prs.all", #"{"type":"github.prs.all","snapshot":\#(at("10:03:00", 3))}"#)
        machine.send("github.prs.all", #"{"type":"github.prs.all","snapshot":\#(at("10:02:00", 2))}"#)
        machine.send("task.updated", #"{"task":\#(task("after"))}"#)
        await eventually("heard") { c.github.tasks["after"] != nil }
        #expect(c.github.all?.prs.map(\.number) == [3])
        machine.answer("POST /github/prs/all/refresh", 202, at("09:30:00", 5))
        #expect(await c.github.refreshAll() == .read)
        #expect(c.github.all?.prs.map(\.number) == [5])
        // Read again on a new stream, its word counts whatever its clock says.
        machine.answer("GET /github/prs", 200, at("09:00:00", 9))
        machine.drop()
        await eventually("read again") { c.github.inbox?.prs.map(\.number) == [9] }
        stop(c)
    }

    /// The machine's clock was ahead and went back: the list held says it was read in the future.
    @Test func aListFromTheFutureKeepsNoLaterOneOut() async {
        let c = connection()
        // Held at 10:01:00, a minute and a half ahead: two clocks apart, not one that went back.
        fake.now = MachineGitHub.date("2026-11-27T09:59:30Z")!
        await live(c)
        c.github.heard(.githubPRs(try! JSONDecoder().decode(PrSnapshot.self, from: Data(snapshot([pr(4)], polledAt: "2026-11-27T10:00:20Z").utf8))))
        #expect(c.github.inbox?.prs.map(\.number) == [28])
        fake.now = MachineGitHub.date("2026-11-27T09:57:00Z")!
        c.github.heard(.githubPRs(try! JSONDecoder().decode(PrSnapshot.self, from: Data(snapshot([pr(5)], polledAt: "2026-11-27T10:00:20Z").utf8))))
        #expect(c.github.inbox?.prs.map(\.number) == [5])
        fake.now = MachineGitHub.date("2026-11-27T10:00:00Z")!
        c.github.heard(.githubPRs(try! JSONDecoder().decode(PrSnapshot.self, from: Data(snapshot([pr(6)], polledAt: "2026-11-27T10:00:10Z").utf8))))
        #expect(c.github.inbox?.prs.map(\.number) == [5])
        stop(c)
    }
}
