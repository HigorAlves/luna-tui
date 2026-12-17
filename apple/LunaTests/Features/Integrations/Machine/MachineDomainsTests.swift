import AppKit
import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// A domain the test drives: what it is asked to do, kept in order.
@MainActor
private final class StubDomain: MachineDomain {
    let link: MachineLink
    var did: [String] = []
    var statuses: [MachineConnection.Status] = []
    var fails = 0

    init(_ connection: MachineConnection) {
        link = connection.link
        connection.register(self)
    }

    /// What the first read was handed, by its ids; nil when it was to read its own.
    var handed: [[String]?] = []

    func readAfterReady(_ listed: MachineClient.TaskList?) async throws {
        did.append("read")
        handed.append(listed?.tasks.map(\.id))
        if fails > 0 { fails -= 1; throw MachineError.api(status: 500, code: "broken", message: "the list is broken") }
        // A route of its own, so a test can hold it.
        _ = try await link.client.lookup(repo: "stub/stub", branch: "b")
        did.append("read done")
    }
    func heard(_ message: StreamMessage) { did.append("heard \(message.seq.map(String.init) ?? "-")") }
    func pinged() async { did.append("ping") }
    func forget() { did.append("forget") }
    func statusChanged(_ status: MachineConnection.Status) { statuses.append(status) }
}

private func update(_ seq: Int, id: String = "t1", title: String = "r") -> String {
    #"{"type":"task.updated","task":{"id":"\#(id)","title":"\#(title)","state":"reviewing","route":"review","updatedAt":"x","seq":\#(seq)},"seq":\#(seq)}"#
}

private func listed(_ seq: Int, id: String = "t1", title: String = "list") -> String {
    #"{"id":"\#(id)","title":"\#(title)","state":"reviewing","route":"review","updatedAt":"x","seq":\#(seq)}"#
}

/// Records each wait; a wait lets the test go on.
private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [TimeInterval] = []
    var all: [TimeInterval] { lock.withLock { kept } }
    func pause(_ t: TimeInterval) async throws { lock.withLock { kept.append(t) }; try await Task.sleep(for: .milliseconds(5)) }
}

/// One transport loop, several domains.
@MainActor
struct MachineDomainsTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()
    private let waits = Waits()
    /// The Mac's sleep and wake, the test's own.
    private let workspace = NotificationCenter()
    private let stubRead = "GET /github/prs/lookup"

    private func connection(github: Bool = true, quiet: TimeInterval = 45, watchdog: ManualSleeper? = nil, listLimit: Duration = .seconds(5), endpoint: @escaping @MainActor () -> Result<MachineEndpoint, MachineEndpoint.Problem> = { .success(.default) }) -> MachineConnection {
        machine.answer("GET /health", 200, #"{"ok":true,"reposDir":"/r"}"#)
        machine.answer("GET /github/prs", 200, #"{"prs":[],"polledAt":"2026-11-27T10:01:00Z","error":null}"#)
        machine.answer("GET /jira/status", 200, #"{"configured":false,"site":null,"tokenExpiresAt":null,"error":null,"sites":[]}"#)
        machine.answer("GET /github/prs/all", 200, #"{"prs":[],"polledAt":"2026-11-27T10:01:00Z","error":null}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.answer(stubRead, 200, #"{"pr":null}"#)
        let waits = waits
        let watch: @Sendable (TimeInterval) async throws -> Void = { seconds in
            if let watchdog { await watchdog.sleep(.seconds(seconds)) } else { try await Task.sleep(for: .seconds(seconds)) }
        }
        return MachineConnection(client: MachineClient(transport: machine, tokens: fake.labelledTokens), isTestHost: false, host: fake.host, running: { github ? [$0.github] : [] },
                                 endpoint: endpoint, quietLimit: quiet, listLimit: listLimit, workspace: workspace, now: { [fake] in fake.now }, pause: { try await waits.pause($0) }, watch: watch)
    }

    private func stop(_ c: MachineConnection, _ others: StubDomain...) {
        fake.on = false
        c.configurationChanged()
    }

    // MARK: One socket

    // MARK: Failures stay in their domain

    @Test func aDomainsFailedReadDropsNeitherTheStreamNorAnotherDomain() async {
        let c = connection()
        machine.answer("GET /github/prs", 502, #"{"error":"github_failed","message":"GitHub is down"}"#)
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("said") { c.github.status == .down("GitHub is down") && other.statuses.last == .live }
        await eventually("tried again, waiting longer") { Array(waits.all.prefix(3)) == [1, 2, 4] }
        #expect(machine.streams == 1 && c.status == .live)
        #expect(other.did.filter { $0 == "read" }.count == 1)
        machine.send("task.updated", update(3))
        await eventually("still heard") { other.did.last == "heard 3" }
        machine.answer("GET /github/prs", 200, #"{"prs":[],"polledAt":"2026-11-27T10:01:00Z","error":null}"#)
        await eventually("read in the end") { c.github.status == .live }
        #expect(machine.streams == 1)
        stop(c, other)
    }

    @Test func anotherDomainsFailedReadLeavesGitHubLive() async {
        let c = connection()
        let other = StubDomain(c)
        other.fails = 2
        c.configurationChanged()
        await eventually("live") { c.github.status == .live && other.statuses.contains(.down("the list is broken")) }
        await eventually("recovered") { other.statuses.last == .live }
        #expect(machine.streams == 1 && !fake.errors.contains("the list is broken"))
        stop(c, other)
    }

    @Test func refreshWhileItsReadFailsTriesItAgainOnTheSameStream() async {
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.answer("GET /github/prs", 502, #"{"error":"github_failed","message":"GitHub is down"}"#)
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: fake.token), isTestHost: false, host: fake.host, running: { [$0.github] },
                                  pause: { _ in try await Task.sleep(for: .seconds(60)) })
        c.configurationChanged()
        await eventually("down") { c.github.status == .down("GitHub is down") }
        machine.answer("GET /github/prs", 200, #"{"prs":[],"polledAt":"2026-11-27T10:01:00Z","error":null}"#)
        #expect(await c.github.refresh() == .reconnecting)
        await eventually("live") { c.github.status == .live }
        #expect(machine.streams == 1)
        stop(c)
    }

    // MARK: Order

    @Test func whatTheStreamSaysDuringADomainsReadIsHeardAfterIt() async {
        let c = connection(github: false)
        machine.hold(stubRead)
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("reading") { machine.count(stubRead) == 1 }
        machine.send("task.updated", update(1))
        machine.send("ping")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(other.did == ["read"])
        machine.release(stubRead)
        await eventually("heard after") { other.did == ["read", "read done", "heard 1"] }
        machine.send("ping")
        await eventually("pinged") { other.did.last == "ping" }
        stop(c, other)
    }

    /// The seq was counted as heard, so no replay says it again; activity is never replayed at all.
    @Test func aStreamThatEndsDuringAReadLosesNothingThatWaited() async {
        let c = connection()
        machine.hold(stubRead)
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("reading") { machine.count(stubRead) == 1 && c.github.status == .live }
        machine.send("task.updated", update(7))
        machine.send("github.activity", #"{"type":"github.activity","activity":[]}"#)
        machine.send("task.updated", update(8))
        await eventually("on the stream") { c.github.tasks["t1"]?.seq == 8 }
        #expect(other.did == ["read"])
        machine.answer("GET /tasks", 200, "[\(listed(8))]")
        machine.drop()
        await eventually("handed on, and reading again") { machine.streams == 2 && other.did.count >= 5 }
        #expect(Array(other.did.prefix(5)) == ["read", "heard 7", "heard -", "heard 8", "read"])
        #expect(machine.streamCalls.last?.query == ["since": "8"])
        stop(c, other)
    }

    @Test func aSleepDuringAReadKeepsWhatWaitedForTheWake() async {
        let c = connection()
        machine.hold(stubRead)
        let other = StubDomain(c)
        c.start()
        await eventually("reading") { machine.count(stubRead) == 1 && c.github.status == .live }
        machine.send("task.updated", update(7))
        await eventually("on the stream") { c.github.tasks["t1"]?.seq == 7 }
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(other.did == ["read"])
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(other.did == ["read", "heard 7"])
        stop(c, other)
    }

    /// What slept with the Mac is gone when the machine is another one, by the wake.
    @Test func whatWaitedThroughSleepIsDroppedWithTheEndpoint() async throws {
        var at: Result<MachineEndpoint, MachineEndpoint.Problem> = .success(.default)
        let c = connection(endpoint: { at })
        machine.hold(stubRead)
        let other = StubDomain(c), reads = machine.count(stubRead)
        c.start()
        await eventually("reading") { machine.count(stubRead) == reads + 1 && c.github.status == .live }
        machine.send("task.updated", update(7))
        await eventually("on the stream") { c.github.tasks["t1"]?.seq == 7 }
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        at = .success(try MachineEndpoint("https://machine.example.com"))
        c.endpointChanged()
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        #expect(!other.did.contains { $0.hasPrefix("heard") })
        stop(c, other)
    }

    /// Nothing is sent while the Mac is asleep, by what was under way or what waited; nothing is lost at wake.
    @Test func sleepingDuringAPingsReadSendsNothingUntilTheWake() async {
        let c = connection()
        let other = StubDomain(c)
        c.start()
        await eventually("live") { c.github.status == .live && other.statuses.last == .live }
        fake.now += 121
        machine.answer("GET /tasks/t9", 200, #"{"task":\#(listed(60, id: "t9"))}"#)
        machine.hold("GET /github/prs")
        machine.send("ping")
        await eventually("reading again") { machine.count("GET /github/prs") == 2 }
        machine.send("github.prs", #"{"type":"github.prs","snapshot":{"prs":[\#(Self.pull(naming: "t9"))],"polledAt":"2026-11-27T10:05:00Z","error":null}}"#)
        machine.send("task.updated", update(50, id: "marker"))
        await eventually("past it") { other.did.contains("heard 50") }
        let sent = machine.calls.count, inboxes = fake.inboxes.count
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(80))
        #expect(machine.calls.count == sent, "\(machine.requests.suffix(3))")
        #expect(fake.inboxes.count == inboxes && c.github.inbox?.prs.isEmpty == true)
        machine.release("GET /github/prs")
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        // Heard first, then the reads on the new stream.
        #expect(fake.inboxes.count == inboxes + 1 && fake.inboxes.last?.snapshot.myPullRequests.map(\.number) == [28])
        await eventually("its task is read") { machine.count("GET /tasks/t9") == 1 }
        await eventually("awake") { c.github.status == .live && machine.streams == 2 }
        #expect(c.github.tasks["marker"] == nil || c.github.tasks["marker"]?.seq == 50)
        stop(c, other)
    }

    @Test func aPingsReadCutShortByADroppedStreamAsksNothingMore() async {
        let c = connection()
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        fake.now += 121
        machine.hold("GET /github/prs")
        machine.send("ping")
        await eventually("reading again") { machine.count("GET /github/prs") == 2 }
        machine.drop()
        // The new stream's own read, held too: what was asked of every repo was asked once, at first.
        await eventually("reading on the new stream") { machine.count("GET /github/prs") == 3 }
        #expect(machine.count("GET /github/prs/all") == 1)
        machine.release("GET /github/prs")
        stop(c)
    }

    private static func pull(naming task: String) -> String {
        #"{"repo":"acme/web","number":28,"title":"PR","url":"https://github.com/acme/web/pull/28","author":"me","mine":true,"reviewRequested":false,"isDraft":false,"headRef":"f","baseRef":"main","fromFork":false,"reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","checks":{"state":"success","passed":1,"total":1,"failed":[],"all":[]},"unresolvedThreads":0,"split":"mine","localPath":null,"task":{"id":"\#(task)","state":"reviewing","route":"review"},"updatedAt":"2026-11-27T10:00:00Z"}"#
    }

    /// What waited for a machine that went, or came from another machine, is not handed on.
    @Test func whatWaitedIsDroppedWithTheMachineAndTheEndpoint() async throws {
        var at: Result<MachineEndpoint, MachineEndpoint.Problem> = .success(.default)
        let c = connection(endpoint: { at })
        machine.hold(stubRead)
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("reading") { machine.count(stubRead) == 1 && c.github.status == .live }
        machine.send("task.updated", update(7))
        await eventually("on the stream") { c.github.tasks["t1"]?.seq == 7 }
        fake.on = false
        c.configurationChanged()
        #expect(other.did == ["read", "forget"])
        fake.on = true
        c.configurationChanged()
        await eventually("reading again") { machine.count(stubRead) == 2 }
        machine.send("task.updated", update(8))
        await eventually("on the stream") { c.github.tasks["t1"]?.seq == 8 }
        at = .success(try MachineEndpoint("https://machine.example.com"))
        c.endpointChanged()
        #expect(!other.did.contains { $0.hasPrefix("heard") })
        stop(c, other)
    }

    // MARK: A hung read

    @Test func aHungReadDoesntKeepAQuietStream() async {
        let dog = ManualSleeper()
        let c = connection(quiet: 0.3, watchdog: dog)
        machine.hold(stubRead)
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("live, the read held") { c.status == .live && dog.waitingCount == 1 }
        fake.now += 1
        dog.fire()
        await eventually("dropped and opened again, the read still held") { machine.streams >= 2 }
        stop(c, other)
    }

    @Test func aPingKeepsTheStreamWhileAReadHangs() async {
        let dog = ManualSleeper()
        let c = connection(quiet: 2, watchdog: dog)
        machine.hold(stubRead)
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("live, the read held") { c.status == .live && dog.waitingCount == 1 }
        // Each step is shorter than the limit; together they are three times it.
        for _ in 0..<4 {
            fake.now += 1.5
            machine.send("ping")
            for _ in 0..<20 { await Task.yield() }
            dog.fire()
            await eventually("watching again") { dog.waitingCount == 1 }
        }
        #expect(machine.streams == 1 && other.did == ["read"])
        stop(c, other)
    }

    // MARK: Resume

    @Test func aReconnectResumesAfterTheLastTaskHeard() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(40))]")
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        // The first one from the list just read: replayed, so in seq order.
        #expect(machine.streamCalls.first?.query == ["since": "40"])
        machine.send("task.updated", update(41))
        await eventually("held") { c.github.tasks["t1"]?.seq == 41 }
        machine.answer("GET /tasks", 200, "[\(listed(44))]")
        machine.replay([("task.updated", update(43, id: "t2"))])
        machine.drop()
        await eventually("again") { machine.streams == 2 && c.github.status == .live && c.github.tasks["t1"]?.seq == 44 }
        #expect(machine.streamCalls.last?.query == ["since": "41"])
        machine.drop()
        await eventually("third") { machine.streams == 3 }
        #expect(machine.streamCalls.last?.query == ["since": "43"])
        stop(c)
    }

    @Test func aListThatCantBeReadStreamsFromNowAndMovesNothing() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(40))]")
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        machine.answer("GET /tasks", 500, #"{"error":"broken","message":"no"}"#)
        machine.drop()
        await eventually("again") { machine.streams == 2 && c.github.status == .live }
        #expect(machine.streamCalls.last?.query == [:])
        // On the bus 60 comes before 55, and the stream drops between the two.
        machine.send("task.updated", update(60))
        await eventually("heard") { c.github.tasks["t1"]?.seq == 60 }
        machine.answer("GET /tasks", 200, "[\(listed(60))]")
        machine.drop()
        await eventually("third") { machine.streams == 3 }
        #expect(machine.streamCalls.last?.query == ["since": "40"])
        stop(c)
    }

    // MARK: The list read before the stream

    @Test func theListReadBeforeTheStreamIsHandedToTheFirstReadAndNotReadTwice() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(40)),\(listed(30, id: "t2"))]")
        // Said between that list and `ready`: newer than it.
        machine.replay([("task.updated", update(41, title: "replayed")), ("task.deleted", #"{"type":"task.deleted","id":"t2","seq":42}"#)])
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("live") { c.github.status == .live && other.statuses.last == .live }
        #expect(machine.count("GET /tasks") == 1)
        #expect(other.handed == [["t1", "t2"]])
        #expect(c.github.tasks.mapValues(\.title) == ["t1": "replayed"])
        stop(c, other)
    }

    @Test func aReadTriedAgainReadsItsOwnTasks() async {
        let c = connection()
        let other = StubDomain(c)
        other.fails = 1
        c.configurationChanged()
        await eventually("read in the end") { other.statuses.last == .live && other.handed.count == 2 }
        #expect(other.handed == [[], nil])
        stop(c, other)
    }

    @Test func aListThatTakesTooLongLeavesTheStreamToOpenFromNow() async {
        let c = connection(listLimit: .milliseconds(60))
        machine.answer("GET /tasks", 200, "[\(listed(40))]")
        machine.hold("GET /tasks")
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("open without it") { machine.streams == 1 && other.statuses.last == .live }
        #expect(machine.streamCalls.last?.query == [:] && other.handed == [nil])
        // GitHub reads its own, with a request's usual limit.
        await eventually("asked again") { machine.count("GET /tasks") == 2 }
        machine.release("GET /tasks")
        await eventually("live") { c.github.status == .live && c.github.tasks["t1"] != nil }
        stop(c, other)
    }

    @Test func aReplayedDeleteIsHeardBeforeTheReads() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(40)),\(listed(38, id: "t2"))]")
        let other = StubDomain(c)
        c.configurationChanged()
        await eventually("live") { c.github.status == .live && other.did.last == "read done" }
        machine.answer("GET /tasks", 200, "[\(listed(38, id: "t2"))]")
        machine.replay([("task.deleted", #"{"type":"task.deleted","id":"t1","seq":41}"#)])
        machine.drop()
        await eventually("again") { machine.streams == 2 && c.github.status == .live && other.did.count == 5 }
        #expect(other.did == ["read", "read done", "heard 41", "read", "read done"])
        #expect(c.github.tasks.keys.sorted() == ["t2"])
        stop(c, other)
    }

    @Test func sleepAndWakeResumeAndKeepWhatWasHeld() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(40))]")
        c.start()
        await eventually("live") { c.github.status == .live }
        machine.send("task.updated", update(41))
        await eventually("held") { c.github.tasks["t1"]?.seq == 41 }
        workspace.post(name: NSWorkspace.willSleepNotification, object: nil)
        #expect(c.status == .off && c.github.status == .off && c.github.tasks["t1"]?.seq == 41 && fake.forgot == 0)
        machine.answer("GET /tasks", 200, "[\(listed(44))]")
        workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
        await eventually("awake") { c.github.status == .live && c.github.tasks["t1"]?.seq == 44 }
        #expect(machine.streamCalls.map(\.query) == [["since": "40"], ["since": "41"]])
        stop(c)
    }

    @Test func offForgetsAndOnAgainResumes() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(40))]")
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        machine.send("task.updated", update(41))
        await eventually("held") { c.github.tasks["t1"]?.seq == 41 }
        stop(c)
        #expect(c.github.tasks.isEmpty)
        machine.answer("GET /tasks", 200, "[\(listed(44))]")
        fake.on = true
        c.configurationChanged()
        await eventually("on again") { c.github.status == .live && c.github.tasks["t1"]?.seq == 44 }
        #expect(machine.streamCalls.map(\.query) == [["since": "40"], ["since": "41"]])
        stop(c)
    }

    @Test func anOlderTaskNeverReplacesTheOneHeld() async {
        let c = connection()
        machine.answer("GET /tasks", 200, "[\(listed(9, title: "nine"))]")
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        machine.send("task.updated", update(8, title: "eight"))
        machine.send("task.updated", update(10, id: "t2"))
        await eventually("heard both") { c.github.tasks["t2"] != nil }
        #expect(c.github.tasks["t1"]?.title == "nine")
        // A decision's late answer, older than what the stream said since.
        machine.answer("POST /tasks/t1/decision", 200, listed(7, title: "late"))
        _ = await c.github.decide(c.github.tasks["t1"]!, .sentBack)
        #expect(c.github.tasks["t1"]?.title == "nine")
        stop(c)
    }

    /// Whichever domains run: here none that reads the tasks.
    @Test func aMachineThatStartedOverIsAskedFromItsOwnNewest() async {
        let c = connection(github: false)
        let other = StubDomain(c)
        machine.answer("GET /tasks", 200, "[\(listed(88))]")
        c.configurationChanged()
        await eventually("live") { other.statuses.last == .live }
        machine.send("task.updated", update(90))
        await eventually("heard") { other.did.last == "heard 90" }
        machine.answer("GET /tasks", 200, "[\(listed(2))]")
        machine.drop()
        await eventually("again") { machine.streams == 2 && other.statuses.last == .live }
        machine.send("task.updated", update(3))
        await eventually("heard") { other.did.last == "heard 3" }
        machine.answer("GET /tasks", 200, "[\(listed(5))]")
        machine.drop()
        await eventually("third") { machine.streams == 3 }
        #expect(machine.streamCalls.map(\.query) == [["since": "88"], ["since": "2"], ["since": "3"]])
        stop(c, other)
    }

    // MARK: The endpoint

    @Test func anotherEndpointForgetsEveryDomainAndAsksForItsOwnToken() async throws {
        var at: Result<MachineEndpoint, MachineEndpoint.Problem> = .success(.default)
        let c = connection(endpoint: { at })
        let other = StubDomain(c)
        machine.answer("GET /tasks", 200, "[\(listed(9))]")
        c.configurationChanged()
        await eventually("live") { c.github.status == .live && other.did.contains("read done") }
        machine.send("task.updated", update(50))
        await eventually("held") { c.github.tasks["t1"]?.seq == 50 }
        #expect(machine.calls.allSatisfy { $0.headers["Authorization"] == "Bearer for 127.0.0.1:4318" })
        c.endpointChanged()
        #expect(!other.did.contains("forget"))
        at = .success(try MachineEndpoint("https://machine.example.com"))
        let sent = machine.calls.count
        #expect(c.address == "127.0.0.1:4318")
        c.endpointChanged()
        #expect(c.address == "machine.example.com")
        #expect(other.did.contains("forget") && c.github.tasks.isEmpty && c.github.inbox == nil && c.reposDir == nil)
        await eventually("live there") { machine.streams == 2 && c.github.status == .live }
        let after = machine.calls.dropFirst(sent) + machine.streamCalls.suffix(1)
        #expect(after.allSatisfy { $0.url.host() == "machine.example.com" && $0.headers["Authorization"] == "Bearer for machine.example.com" })
        // Its sequence is its own.
        #expect(machine.streamCalls.last?.query == ["since": "9"])
        stop(c, other)
    }

    @Test func anAnswerFromTheEndpointBeforeBringsNothing() async throws {
        var at: Result<MachineEndpoint, MachineEndpoint.Problem> = .success(.default)
        let c = connection(endpoint: { at })
        machine.answer("GET /tasks", 200, "[\(listed(9))]")
        c.configurationChanged()
        await eventually("live") { c.github.status == .live }
        let shown = try #require(c.github.tasks["t1"])
        machine.answer("POST /tasks/t1/decision", 200, listed(10, title: "theirs"))
        machine.answer("POST /github/prs/refresh", 200, #"{"prs":[],"polledAt":"2026-11-27T11:00:00Z","error":null}"#)
        machine.answer("POST /github/prs/o/a/1/actions", 201, listed(11, id: "t9"))
        let held = ["POST /tasks/t1/decision", "POST /github/prs/refresh", "POST /github/prs/o/a/1/actions"]
        held.forEach { machine.hold($0) }
        let one = Task { await c.github.decide(shown, .sentBack) }, two = Task { await c.github.refresh() }
        let three = Task { try? await c.github.startTask(repo: "o/a", number: 1, route: .review) }
        await eventually("asked") { held.allSatisfy { machine.count($0) == 1 } }
        // There, nothing answers: what is held is only what the one before said.
        at = .success(try MachineEndpoint("https://machine.example.com"))
        machine.answer("GET /health", 503, #"{"nope":1}"#)
        c.endpointChanged()
        let had = fake.inboxes.count
        held.forEach { machine.release($0) }
        _ = await one.value; #expect(await two.value == .off); _ = await three.value
        #expect(c.github.tasks.isEmpty && c.github.inbox == nil && fake.inboxes.count == had)
        stop(c)
    }

    @Test func anAddressThatCantBeUsedSendsNothingAndSaysWhy() async {
        let c = connection(endpoint: { .failure(.needsHTTPS(host: "machine.example.com")) })
        c.configurationChanged()
        await eventually("said") { c.github.status == .down(MachineEndpoint.Problem.needsHTTPS(host: "machine.example.com").message) }
        #expect(machine.calls.isEmpty && machine.streams == 0)
        stop(c)
    }

    @Test func theSettingIsTheDefaultUntilOneIsKept() throws {
        let defaults = TestTemporaries().defaults()
        #expect(MachineEndpointSetting.read(from: defaults) == .success(.default))
        defaults.set("  ", forKey: Preference.machineEndpoint.rawValue)
        #expect(MachineEndpointSetting.read(from: defaults) == .success(.default))
        defaults.set("http://example.com", forKey: Preference.machineEndpoint.rawValue)
        #expect(MachineEndpointSetting.read(from: defaults) == .failure(.needsHTTPS(host: "example.com")))
        defaults.set("https://example.com", forKey: Preference.machineEndpoint.rawValue)
        #expect(MachineEndpointSetting.read(from: defaults) == .success(try MachineEndpoint("https://example.com")))
        // The test host reads nothing: its defaults are the user's own.
        #expect(MachineEndpointSetting.read(from: nil) == .success(.default))
        #expect(MachineEndpointSetting.live() == .success(.default))
    }

    // MARK: Registered later

    @Test func aDomainRegisteredAfterLaunchReadsOnTheStreamThatIsOpen() async {
        let c = connection()
        c.start()
        await eventually("live") { c.github.status == .live }
        let other = StubDomain(c)
        await eventually("read") { other.statuses.last == .live }
        #expect(machine.streams == 1)
        stop(c, other)
    }

    @Test func reconnectingNowOpensAStreamWithoutTheWaitAndOffOpensNone() async {
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.fail("GET /health", .cannotConnectToHost)
        let c = MachineConnection(client: MachineClient(transport: machine, tokenPath: "/tmp/t", token: fake.token), isTestHost: false, host: fake.host, running: { [$0.github] },
                                  pause: { _ in try await Task.sleep(for: .seconds(60)) })
        c.reconnect()
        #expect(machine.calls.isEmpty)
        c.configurationChanged()
        await eventually("down") { if case .down = c.github.status { true } else { false } }
        machine.fail("GET /health", nil)
        c.reconnect()
        await eventually("open") { machine.streams == 1 }
        stop(c)
    }

    /// The same token on a stream that is open: nothing is dropped for it.
    @Test func reconnectingWithTheSameTokenKeepsAHealthyStream() async {
        final class Held: @unchecked Sendable { var token = "one" }
        let held = Held()
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        let c = MachineConnection(client: MachineClient(transport: machine, tokens: { _ in held.token }), isTestHost: false, host: fake.host, running: { [$0.github] }, pause: { _ in await Task.yield() })
        c.configurationChanged()
        await eventually("open") { machine.streams == 1 && c.status == .live }
        c.reconnect()
        try? await Task.sleep(for: .milliseconds(60))
        #expect(machine.streams == 1 && c.status == .live)
        held.token = "two"
        c.reconnect()
        await eventually("with the new one") { machine.streams == 2 }
        stop(c)
    }

    // MARK: Health

    @Test func itsHealthIsKeptWhileItIsConnectedAndReadAgain() async {
        let c = connection()
        machine.answer("GET /health", 503, #"{"ok":false,"problems":["no GitHub token"],"version":"1.4.0"}"#)
        c.configurationChanged()
        await eventually("live") { c.status == .live }
        #expect(c.health?.problems == ["no GitHub token"] && c.health?.version == "1.4.0" && c.reach == .answers)
        machine.answer("GET /health", 200, #"{"ok":true}"#)
        machine.send("ping")
        try? await Task.sleep(for: .milliseconds(40))
        #expect(c.health?.problems == ["no GitHub token"])
        fake.now += 121
        machine.send("ping")
        await eventually("read again") { c.health?.ok == true && c.health?.problems == nil }
        stop(c)
        #expect(c.health == nil && c.reach == .unknown)
    }

    @Test func aMachineThatRefusesIsThereAndOneThatIsntIsnt() async {
        let c = connection()
        machine.answer("GET /health", 401, #"{"error":"unauthorized","message":"no"}"#)
        c.configurationChanged()
        await eventually("refused") { c.reach == .answers && c.health == nil }
        if case .down = c.status {} else { await eventually("down") { if case .down = c.status { true } else { false } } }
        machine.fail("GET /health", .cannotConnectToHost)
        await eventually("gone") { c.reach == .silent }
        stop(c)
        let unusable = connection(endpoint: { .failure(.empty) })
        fake.on = true
        unusable.configurationChanged()
        await eventually("said") { if case .down = unusable.status { true } else { false } }
        #expect(unusable.reach == .unknown)
        stop(unusable)
    }

    // MARK: Off

    @Test func everythingOffSendsNothing() async {
        let c = connection()
        fake.on = false
        let other = StubDomain(c)
        c.configurationChanged()
        try? await Task.sleep(for: .milliseconds(40))
        #expect(machine.calls.isEmpty && machine.streams == 0 && c.status == .off)
        #expect(await c.github.refresh() == .off)
        stop(c, other)
    }
}
