#if !APPSTORE
import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The inbox as the machine answers it.
enum InboxJSON {
    static func item(_ key: String, kind: String = "ticket", split: String = "approve", task: String? = TicketJSON.id.uuidString.lowercased(), title: String = "Resume sessions", why: String = "approve plan",
                     since: String = "2026-12-01T10:00:00.000Z", gate: String? = "g1", together: Bool = true, priority: String? = nil, overdue: Bool = false, actions: [WireValue] = [TicketJSON.action("approve")],
                     rev: Int = 0, seen: String? = nil, done: String? = nil, snoozed: String? = nil) -> WireValue {
        func text(_ s: String?) -> WireValue { s.map(WireValue.string) ?? .null }
        let g: WireValue = gate.map { ["id": .string($0), "auto": .null, "autoOff": .null, "together": .bool(together)] } ?? .null
        return ["key": .string(key), "kind": .string(kind), "taskId": text(task), "split": .string(split), "title": .string(title), "why": .string(why), "since": .string(since), "overdue": .bool(overdue),
                "priority": text(priority), "gate": g, "actions": .array(actions), "rev": .int(rev), "seenAt": text(seen), "snoozedUntil": text(snoozed), "doneAt": text(done)]
    }
    static func view(_ items: [WireValue]) -> String { TicketJSON.text(["items": .array(items), "counts": ["all": .int(items.count)], "seq": 100]) }
    static func read(_ value: WireValue) -> MachineInbox.Item { try! value.decoded() }
    static func notice(_ id: String, _ kind: String = "needs_you", entity: String = "task", ref: String = TicketJSON.id.uuidString.lowercased(), at: String = "2026-12-01T10:00:00.000Z", seen: String? = nil) -> WireValue {
        ["id": .string(id), "kind": .string(kind), "ref": ["entity": .string(entity), "id": .string(ref)], "at": .string(at), "seenAt": seen.map(WireValue.string) ?? .null]
    }
    static func notices(_ all: [WireValue]) -> String { TicketJSON.text(["notices": .array(all)]) }
    static let taskKey = "task:" + TicketJSON.id.uuidString.lowercased()
    static let pr = item("pr:acme/app#7", kind: "pr", split: "pr", task: nil, title: "acme/app#7 Fix", why: "CI failed", since: "2026-12-01T09:00:00.000Z", gate: nil, actions: [])
    static let p0 = item("slack:T1:C1:1.2", kind: "slack", split: "reply", task: nil, title: "#incidents @mika", why: "beta crashes", since: "2026-12-01T08:00:00.000Z", gate: nil, priority: "P0", actions: [])
}

@MainActor
struct MachineInboxTests {
    private let machine = FakeMachine()
    private final class Heard { var notices: [[String]] = []; var says = true }
    private let heard = Heard()

    private func rig(_ items: [WireValue] = [InboxJSON.item(InboxJSON.taskKey)], enabled: Bool = true, ledgers: MachineInboxDomain.Ledgers = .init(defaults: nil)) -> (domain: MachineInboxDomain, inbox: InboxMachine) {
        machine.answer("GET /settings/inbox", 200, #"{"area":"inbox","rev":2,"enabled":\#(enabled),"values":{"muted":["pr"]}}"#)
        machine.answer("GET /inbox", 200, InboxJSON.view(items))
        machine.answer("GET /digest", 200, #"{"since":"2026-11-30T18:40:00.000Z","groups":[{"group":"shipped","taskIds":["a"]}]}"#)
        machine.answer("GET /notices", 200, InboxJSON.notices([]))
        machine.answer("POST /notices/seen", 204, "")
        machine.answer("POST /digest/seen", 204, "")
        let inbox = InboxMachine(reads: { .init(tickets: true, github: true, slack: true) })
        let link = MachineLink(client: MachineClient(transport: machine, tokens: { _ in "t" }), isTestHost: false)
        let domain = MachineInboxDomain(link: link, ledgers: ledgers, inbox: { inbox }, say: { [heard] notices in
            heard.notices.append(notices.map(\.id))
            return heard.says ? notices.map(\.id) : []
        })
        return (domain, inbox)
    }

    private func live(_ domain: MachineInboxDomain) async throws {
        domain.statusChanged(.live)
        try await domain.readAfterReady(nil)
    }

    private func settled(_ what: String, _ done: () -> Bool) async { await eventually(what) { done() } }
    private func changed(_ domain: MachineInboxDomain, _ name: String) { domain.heard(StreamMessage.read(ServerSentEvent(event: "\(name).changed", data: #"{"type":"\#(name).changed"}"#))) }

    @Test func itIsReadAndDrawnAndForgotten() async throws {
        let r = rig()
        #expect(r.inbox.items == nil && machine.requests.isEmpty, "nothing is asked before it is on the stream")
        try await live(r.domain)
        #expect(r.inbox.items?.map(\.key) == [InboxJSON.taskKey] && r.inbox.digestLine == "1 shipped" && !r.inbox.makesNoNotices)
        r.domain.statusChanged(.down("The Luna machine isn't running."))
        #expect(r.inbox.items?.count == 1 && r.domain.refusal == "The Luna machine isn't running.", "what was read stays, and nothing local comes back")
        r.domain.forget()
        #expect(r.inbox.items == nil && !r.inbox.isOn)
    }

    /// Down from the start, it is the machine's all the same: empty, with why.
    @Test func downFromTheStartItSaysWhy() {
        let r = rig()
        r.domain.statusChanged(.down("no"))
        #expect(r.inbox.isOn && r.inbox.items == [] && r.inbox.source?.refusal == "no" && r.inbox.source?.readAt == nil)
    }

    @Test func itIsReadAgainWhenItMoves() async throws {
        let r = rig()
        try await live(r.domain)
        machine.answer("GET /inbox", 200, InboxJSON.view([InboxJSON.item(InboxJSON.taskKey, why: "choose ship"), InboxJSON.pr]))
        changed(r.domain, "inbox")
        await settled("read again") { r.inbox.items?.count == 2 }
        #expect(r.inbox.items?.first { $0.kind == .ticket }?.why == "choose ship")
    }

    @Test func aMarkIsMadeOnItsRevAndLeavesAtOnce() async throws {
        let r = rig([InboxJSON.item(InboxJSON.taskKey, rev: 4), InboxJSON.pr])
        try await live(r.domain)
        let path = "PATCH /inbox/pr:acme%2Fapp%237"
        machine.answer(path, 200, TicketJSON.text(InboxJSON.item("pr:acme/app#7", kind: "pr", split: "pr", task: nil, gate: nil, rev: 1, done: "2026-12-01T11:00:00.000Z")))
        machine.hold(path)
        let sent = Task { await r.inbox.mark("pr:acme/app#7", .done(true)) }
        await settled("gone") { r.inbox.items?.map(\.key) == [InboxJSON.taskKey] }
        machine.release(path)
        #expect(await sent.value == nil && r.inbox.items?.map(\.key) == [InboxJSON.taskKey])
        #expect(machine.last(path)?.headers["If-Match"] == "0")
    }

    /// Undone after the list let go of it: on the rev its mark left it at, and read again.
    @Test func aDoneIsTakenBack() async throws {
        let r = rig([InboxJSON.pr])
        try await live(r.domain)
        let path = "PATCH /inbox/pr:acme%2Fapp%237"
        machine.answer(path, 200, TicketJSON.text(InboxJSON.item("pr:acme/app#7", kind: "pr", split: "pr", task: nil, gate: nil, rev: 1, done: "2026-12-01T11:00:00.000Z")))
        #expect(await r.inbox.done(r.inbox.items![0], name: "x") == nil && r.inbox.lastDone?.rev == 1)
        machine.answer("GET /inbox", 200, InboxJSON.view([]))
        changed(r.domain, "inbox")
        await settled("gone") { machine.count("GET /inbox") == 2 && r.domain.rev(of: "pr:acme/app#7") == nil }
        machine.answer("GET /inbox", 200, InboxJSON.view([InboxJSON.pr]))
        machine.answer(path, 200, TicketJSON.text(InboxJSON.item("pr:acme/app#7", kind: "pr", split: "pr", task: nil, gate: nil, rev: 2)))
        #expect(await r.inbox.undoDone() == nil && machine.last(path)?.headers["If-Match"] == "1" && machine.last(path)?.json == ["done": false])
        await settled("back") { r.inbox.items?.count == 1 }
    }

    /// 409: the machine's item is taken, shown as it is, and it is said.
    @Test func aStaleMarkAdoptsTheMachines() async throws {
        let r = rig([InboxJSON.item(InboxJSON.taskKey, rev: 1)])
        try await live(r.domain)
        let now = TicketJSON.text(["error": "stale_rev", "message": "it changed", "current": InboxJSON.item(InboxJSON.taskKey, why: "choose ship", gate: "g2", rev: 5)])
        let path = "PATCH /inbox/task:\(TicketJSON.id.uuidString.lowercased())"
        machine.answer(path, 409, now)
        #expect(await r.inbox.mark(InboxJSON.taskKey, .snooze(until: Date().addingTimeInterval(3600))) == "It changed meanwhile: this is how it is now.")
        #expect(r.inbox.items?.first?.rev == 5 && r.inbox.items?.first?.why == "choose ship" && r.inbox.items?.first?.gate?.id == "g2")
    }

    @Test func downNothingIsSentAndItIsSaid() async throws {
        let r = rig()
        try await live(r.domain)
        r.domain.statusChanged(.down("gone"))
        #expect(await r.inbox.mark(InboxJSON.taskKey, .done(true)) == "gone" && machine.requests.allSatisfy { !$0.hasPrefix("PATCH") })
        #expect(await r.inbox.digestSeen() == "gone" && machine.count("POST /digest/seen") == 0)
    }

    @Test func approveAllNamesEachGateAndShowsEachAnswer() async throws {
        let r = rig([InboxJSON.item("task:t1", task: "t1", gate: "g1"), InboxJSON.item("task:t2", task: "t2", gate: "g2"), InboxJSON.item("task:t3", task: "t3", gate: "g3", together: false),
                     InboxJSON.item("task:t4", split: "review", task: "t4", gate: "g4")])
        try await live(r.domain)
        machine.answer("POST /inbox/approve-all", 200, #"{"results":[{"taskId":"t1","ok":true},{"taskId":"t2","ok":false,"error":"stale_gate","message":"the gate is not the open one"}]}"#)
        let gates = InboxMachine.together(r.inbox.items ?? []) { $0.key }
        #expect(gates.map(\.ticket.id) == ["t1", "t2"], "only what one yes answers")
        await r.inbox.approveAll(gates)
        #expect(machine.last("POST /inbox/approve-all")?.json == ["split": "approve", "gates": [["taskId": "t1", "gate": "g1"], ["taskId": "t2", "gate": "g2"]]])
        #expect(r.inbox.results.map(\.why) == [nil, "the gate is not the open one"] && InboxResultsCard.title(r.inbox.results) == "Approved 1 of 2")
    }

    @Test func theDigestIsSeenUpToWhenItWasRead() async throws {
        let r = rig()
        try await live(r.domain)
        machine.answer("GET /digest", 200, #"{"since":"2026-12-01T12:00:00.000Z","groups":[]}"#)
        #expect(await r.inbox.digestSeen() == nil && machine.count("POST /digest/seen") == 1 && r.inbox.digestLine == nil)
        #expect(MachineDate.read(machine.last("POST /digest/seen")?.json?["at"]?.string).map { $0 <= Date() } == true)
    }

    // MARK: Notices

    /// What already waited the first time is heard, never said; a page is read to its end.
    @Test func theFirstStartIsSilentAndThenEachIsSaidOnce() async throws {
        let r = rig()
        let pages = [InboxJSON.notices([InboxJSON.notice("n1"), InboxJSON.notice("n2", ref: "t2")]), InboxJSON.notices([InboxJSON.notice("n3", ref: "t3", at: "2026-12-01T10:01:00.000Z")])]
        machine.respond("GET /notices") { call in
            switch call.query["after"] {
            case nil: (200, pages[0])
            case "n2": (200, pages[1])
            default: (200, InboxJSON.notices([]))
            }
        }
        try await live(r.domain)
        await settled("caught up") { machine.count("GET /notices") == 3 }
        #expect(heard.notices.isEmpty && machine.count("POST /notices/seen") == 0)

        machine.respond("GET /notices") { call in (200, call.query["after"] == "n3" ? InboxJSON.notices([InboxJSON.notice("n4", at: "2026-12-01T10:02:00.000Z"), InboxJSON.notice("n5", "gate_overdue", at: "2026-12-01T10:02:00.000Z")]) : InboxJSON.notices([])) }
        changed(r.domain, "notices")
        await settled("said") { machine.count("POST /notices/seen") == 1 }
        #expect(heard.notices == [["n4"]], "both are about one ticket: one line")
        #expect(machine.last("POST /notices/seen")?.json == ["ids": ["n4", "n5"]])
        changed(r.domain, "notices")
        let asked = machine.count("GET /notices")
        await settled("asked again") { machine.count("GET /notices") > asked }
        #expect(heard.notices.count == 1)
    }

    /// What isn't said (Slack read here, say) isn't marked seen: another Mac may say it.
    @Test func whatIsNotSaidIsNotMarkedSeen() async throws {
        let r = rig()
        heard.says = false
        try await live(r.domain)
        await settled("caught up") { machine.count("GET /notices") == 1 }
        machine.respond("GET /notices") { call in (200, call.query["after"] == nil ? InboxJSON.notices([InboxJSON.notice("n1")]) : InboxJSON.notices([])) }
        changed(r.domain, "notices")
        await settled("heard") { heard.notices.count == 1 }
        await Task.yield()
        #expect(machine.count("POST /notices/seen") == 0)
    }

    /// A relaunch starts from the last one heard.
    @Test func whereItStoppedIsKept() async throws {
        // Kept as it is written, in memory: no file of preferences is left behind.
        let ledgers = MachineInboxDomain.Ledgers(defaults: nil)
        let r = rig(ledgers: ledgers)
        machine.respond("GET /notices") { call in (200, call.query["after"] == nil ? InboxJSON.notices([InboxJSON.notice("n1")]) : InboxJSON.notices([])) }
        try await live(r.domain)
        await settled("caught up") { machine.count("GET /notices") == 2 }
        let again = rig(ledgers: ledgers)
        machine.respond("GET /notices") { call in (200, call.query["after"] == "n1" ? InboxJSON.notices([InboxJSON.notice("n2")]) : InboxJSON.notices([])) }
        try await live(again.domain)
        await settled("the new one alone") { heard.notices == [["n2"]] }
    }

    // MARK: Settings

    @Test func itsSettingsAreSentFromAClickOnTheRev() async throws {
        let r = rig(enabled: false)
        try await live(r.domain)
        #expect(r.inbox.makesNoNotices && r.domain.muted == [.pr])
        machine.answer("PATCH /settings/inbox", 200, #"{"area":"inbox","rev":3,"enabled":true,"values":{"muted":["pr"]}}"#)
        #expect(await r.domain.change(enabled: true) == nil && !r.inbox.makesNoNotices)
        #expect(machine.last("PATCH /settings/inbox")?.headers["If-Match"] == "2" && machine.last("PATCH /settings/inbox")?.json == ["enabled": true])
        machine.answer("PATCH /settings/inbox", 409, #"{"error":"stale_rev","message":"no"}"#)
        #expect(await r.domain.change(muted: [.slack])?.contains("changed meanwhile") == true)
    }
}
#endif
