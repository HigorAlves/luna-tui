import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

@MainActor
@Suite struct MachineSlackTests {
    private let machine = FakeMachine()
    private let fake = FakeHost()
    private let says = NoticeBox()

    nonisolated private static let id = "T1:C1:1731000000.000100"
    nonisolated private static func item(_ id: String = id, workspace: String = "T1", split: String = "needs_reply", text: String = "it crashes on wake", done: String = "null", more: String = "") -> String {
        #"{"id":"\#(id)","workspace":"\#(workspace)","kind":"mention","channel":{"id":"C1","name":"incidents","kind":"channel"},"author":{"id":"U2","name":"Mika Kato","isBot":false},"text":"\#(text)","threadTs":null,"context":[],"permalink":"https://acme.slack.com/x","ts":"2026-12-01T10:00:00.000Z","matched":["me"],"count":1,"replies":0,"youReplied":false,"seenAt":null,"doneAt":\#(done),"snoozedUntil":null,"reopenedAt":null,"dueAt":"2026-12-01T10:30:00.000Z","overdue":false,"triage":{"priority":"P1","category":"question","expectsReply":true,"summary":"Crash on wake","why":"a VIP","draft":null,"by":"model","overridden":false},"split":"\#(split)","linked":{"pr":null,"taskId":null}\#(more)}"#
    }
    nonisolated private static func workspace(_ id: String = "T1", _ name: String = "Acme", error: String = "null") -> String {
        #"{"id":"\#(id)","name":"\#(name)","credential":"c1","me":{"id":"U1","name":"higor","isBot":false},"polledAt":"2026-12-01T10:05:00.000Z","error":\#(error),"backoffUntil":null,"socket":"connected","quiet":false,"sla":{},"scope":"all","optedIn":0}"#
    }
    nonisolated private static func snapshot(_ items: [String] = [item()], _ workspaces: [String] = [workspace()]) -> String {
        #"{"items":[\#(items.joined(separator: ","))],"watches":[],"me":null,"polledAt":null,"error":null,"socket":"off","sla":{},"quiet":false,"workspaces":[\#(workspaces.joined(separator: ","))]}"#
    }

    private struct Rig {
        let connection: MachineConnection
        let domain: MachineSlackDomain
        let inbox: SlackInbox
    }

    private func rig(enabled: Bool = true, values: [String: WireValue] = [:], machineSetUp: Bool = true) -> Rig {
        fake.on = machineSetUp
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"i1"}"#)
        machine.answer("GET /tasks", 200, "[]")
        machine.settings(.slack, rev: 4, enabled: enabled, values: values)
        machine.answer("GET /slack/items", 200, Self.snapshot())
        let inbox = SlackInbox(clock: { Date(timeIntervalSince1970: 1_796_119_800) })
        inbox.onNotices = { [says] in says.said.append($0) }
        let c = MachineConnection(client: MachineClient(transport: machine, tokens: fake.tokens), isTestHost: false, host: fake.host, running: { _ in [] },
                                  workspace: NotificationCenter(), now: { [fake] in fake.now }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let d = MachineSlackDomain(link: c.link, now: { [fake] in fake.now }, inbox: { inbox })
        c.register(d)
        return Rig(connection: c, domain: d, inbox: inbox)
    }

    private func live(_ rig: Rig) async {
        rig.connection.configurationChanged()
        await eventually("live") { rig.domain.status == .live && rig.domain.kept != nil && rig.domain.snapshot != nil }
    }
    /// The machine goes: the connection is told, and Luna holds nothing of it.
    private func stop(_ rig: Rig) {
        fake.on = false
        rig.connection.configurationChanged()
    }
    private func served() async -> Rig {
        let r = rig()
        await live(r)
        #expect(r.inbox.isSetUp)
        return r
    }

    // MARK: Who reads Slack

    /// No machine: nothing is asked and Luna says so; it reads no Slack itself.
    @Test func noMachineNothingIsAskedAndTheTabSaysToConnectOne() async throws {
        let r = rig(machineSetUp: false)
        r.connection.configurationChanged()
        try await Task.sleep(for: .milliseconds(40))
        #expect(machine.requests.isEmpty && !r.inbox.isSetUp && r.inbox.state == .notSetUp)
        #expect(InboxSlack.notice(state: r.inbox.state, sections: r.inbox.sections, reading: false) == .connect)
    }

    /// What the machine reads and sorts is what is drawn.
    @Test func theMachinesItemsAndSocketAreDrawn() async {
        let r = await served()
        #expect(r.inbox.socket == .connected && r.inbox.state == .connected)
        #expect(r.inbox.sections.needsReply.map(\.id) == [Self.id])
        stop(r)
        #expect(!r.inbox.isSetUp && r.inbox.items.isEmpty && r.inbox.state == .notSetUp, "the machine gone: nothing is held")
    }

    /// Turned off there by someone: it is said, and Luna doesn't read Slack instead.
    @Test func turnedOffThereIsSaid() async {
        let r = await served()
        machine.settings(.slack, rev: 9, enabled: false)
        machine.changed(.settings, #""area":"slack","rev":9"#)
        await eventually("said") { if case .failed(let why) = r.inbox.state { why.contains("turned off on the Harness") } else { false } }
        #expect(r.inbox.isSetUp)
        stop(r)
    }

    /// An area read before a change landed says nothing of it.
    @Test func anOlderAreaIsDropped() async {
        let r = await served()
        machine.settings(.slack, rev: 1, enabled: false)
        machine.changed(.settings, #""area":"slack","rev":1"#)
        await eventually("asked") { machine.count("GET /settings/slack") >= 2 }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(r.domain.kept?.enabled == true && r.inbox.state == .connected)
        stop(r)
    }

    // MARK: What is drawn

    @Test func oneWorkspaceThatFailsLeavesTheOthers() async {
        let r = await served()
        machine.answer("GET /slack/items", 200, Self.snapshot([Self.item(), Self.item("T2:C9:1.1", workspace: "T2")],
                                                              [Self.workspace(), Self.workspace("T2", "Globex", error: #""ratelimited""#)]))
        machine.changed(.slack, #""workspace":"T2""#)
        await eventually("both") { r.inbox.items.count == 2 }
        #expect(r.inbox.state == .connected && r.inbox.machineWorkspaces.map(\.error) == [nil, "ratelimited"])
        #expect(Set(r.inbox.items.values.map { $0.machine.workspace }) == ["T1", "T2"])
        machine.answer("GET /slack/items", 200, Self.snapshot([Self.item()], [Self.workspace(error: #""invalid_auth""#)]))
        machine.changed(.slack)
        await eventually("all failed") { r.inbox.state == .failed("invalid_auth") }
        stop(r)
    }

    /// The machine's split, clock and ticket; no rule of Luna's moves them.
    @Test func theMachinesSplitAndClockAreTheRows() throws {
        func item(_ split: String, more: String = "") throws -> SlackItem {
            SlackMachine.item(try JSONDecoder().decode(MachineSlackItem.self, from: Data(Self.item(split: split, more: more).utf8)), vips: ["@mika kato"])
        }
        let at = Date(timeIntervalSince1970: 1_796_121_060)   // 10:31
        for (split, shown) in [("needs_reply", ChatSplit.needsReply), ("waiting_on_them", .waitingOnOthers), ("decide", .decide), ("fyi", .fyi), ("snoozed", .snoozed), ("done", .done), ("later", .fyi)] {
            #expect(SlackItems.split(try item(split)) == shown, "\(split)")
        }
        let i = try item("needs_reply")
        #expect(SlackWords.dueRow(i, now: at) == "1 m over")
        #expect(i.machine.isVip == true && i.date == Date(timeIntervalSince1970: 1_796_119_200))
        for split in ["waiting_on_them", "fyi", "snoozed", "done"] { #expect(SlackItems.due(try item(split)) == nil, "\(split) doesn't wait on you") }
        #expect(InboxSlack.ticket(i, board: Board()) == .make(line: "→ the Harness's backlog, the thread linked"))
        let drafted = try item("needs_reply", more: #","draft":{"id":"d1","kind":"reply","text":"on it","hash":"h","expiresAt":"x"}"#)
        #expect(InboxSlack.suggestion(drafted) == "on it" && drafted.machine.draft == .init(id: "d1", text: "on it", hash: "h"))
    }

    @Test func itsRulesAreTheRows() async {
        let r = rig(values: ["quietHours": ["start": "21:00", "end": "07:00"], "markRead": true, "replyClocks": ["P0": 300], "intervalSeconds": 60])
        await live(r)
        #expect(r.inbox.settings.quietHours == ChatQuietHours(start: 1260, end: 420) && r.inbox.settings.markRead)
        #expect(r.inbox.settings.readEveryMinutes == 1)
        stop(r)
    }

    @Test func downItSaysSoAndKeepsWhatWasRead() async {
        let r = await served()
        machine.fail("GET /health", .cannotConnectToHost)
        machine.drop()
        await eventually("down") { if case .failed(let why) = r.inbox.state { why.contains("isn't running") } else { false } }
        #expect(r.inbox.sections.needsReply.count == 1, "the list shows what was read")
        machine.fail("PATCH /slack/items/\(Self.id)", .cannotConnectToHost)
        await r.inbox.done(Self.id)
        #expect(r.inbox.refusals[Self.id] != nil && r.inbox.item(Self.id)?.doneAt == nil)
        machine.fail("PATCH /slack/items/\(Self.id)", nil)
        machine.fail("GET /health", nil)
        await eventually("back") { r.inbox.state == .connected }
        #expect(machine.count("PATCH /slack/items/\(Self.id)") == 1, "nothing was queued")
        stop(r)
    }

    /// The first list is what was there; what changes after it is said.
    @Test func onlyWhatChangesIsSaid() async {
        let r = await served()
        #expect(says.said.isEmpty)
        machine.answer("GET /slack/items", 200, Self.snapshot([Self.item(), Self.item("T1:C1:9.9")]))
        machine.changed(.slack, #""workspace":"T1""#)
        await eventually("said") { says.said.flatMap { $0 }.map(\.itemId) == ["T1:C1:9.9"] }
        stop(r)
    }

    // MARK: What the user does

    @Test func eachActionGoesToTheMachineAndNothingToSlack() async {
        let r = await served(), at = "/slack/items/\(Self.id)"
        machine.answer("PATCH \(at)", 200, Self.item(split: "done", done: #""2026-12-01T10:06:00.000Z""#))
        await r.inbox.done(Self.id)
        #expect(machine.last("PATCH \(at)")?.json == ["done": true] && r.inbox.sections.done.count == 1)
        machine.answer("POST \(at)/undo", 200, Self.item())
        r.inbox.undoDone(Self.id)
        await eventually("undone") { r.inbox.sections.needsReply.count == 1 }
        machine.answer("PATCH \(at)", 200, Self.item(split: "snoozed"))
        r.inbox.snooze(Self.id, until: Date(timeIntervalSince1970: 1_796_122_800))
        await eventually("snoozed") { r.inbox.sections.snoozed.count == 1 }
        #expect(machine.last("PATCH \(at)")?.json == ["snoozedUntil": "2026-12-01T11:00:00Z"])
        r.inbox.setPriority(Self.id, .p0)
        await eventually("priority") { machine.last("PATCH \(at)")?.json == ["priority": "P0"] }
        machine.answer("POST /slack/refresh", 200, Self.snapshot())
        await r.inbox.refresh()
        #expect(machine.count("POST /slack/refresh") == 1)
        stop(r)
    }

    private static let replyPath = "POST /slack/items/\(id)/reply"
    private func thread(_ messages: String = "", error: String = "null") {
        machine.answer("GET /slack/items/\(Self.id)/thread", 200, #"{"messages":[\#(messages)],"truncated":false,"error":\#(error)}"#)
    }
    private var keys: [String?] { machine.calls.filter { $0.key == Self.replyPath }.map { $0.headers["Idempotency-Key"] } }

    /// No answer: it may be posted. It waits for the thread, read since, and the same key then posts it once.
    @Test func noAnswerWaitsForTheThreadAndTheSameKeyPostsItOnce() async throws {
        let r = await served()
        machine.fail(Self.replyPath, .timedOut)
        await #expect(throws: SlackError.self) { try await r.inbox.reply(Self.id, text: "on it ") }
        #expect(r.inbox.unsettled[Self.id]?.checked == false && r.inbox.unsettled[Self.id]?.words == "on it")
        machine.fail(Self.replyPath, nil)
        machine.answer(Self.replyPath, 200, Self.item(split: "done", done: #""2026-12-01T10:06:00.000Z""#))
        await #expect(throws: SlackError.self) { try await r.inbox.reply(Self.id, text: "on it") }
        #expect(machine.count(Self.replyPath) == 1, "not before the thread was read")
        thread()
        _ = try await r.inbox.readThread(Self.id)
        #expect(r.inbox.unsettled[Self.id]?.checked == true && r.inbox.unsettled[Self.id]?.isThere == false && machine.count(Self.replyPath) == 1, "reading sends nothing")
        try await r.inbox.reply(Self.id, text: "on it")
        #expect(keys.count == 2 && keys[0] != nil && keys[0] == keys[1] && r.inbox.unsettled[Self.id] == nil)
        stop(r)
    }

    /// The machine says it may have been sent: its key is spent, and only a press after the thread was read is a new one.
    @Test(arguments: [(502, "slack_unknown"), (502, "sent_not_recorded"), (500, "internal"), (409, "idempotency_pending")])
    func whatMayHaveBeenSentIsANewReplyOnlyOnAPress(status: Int, code: String) async throws {
        let r = await served()
        machine.refuse(Self.replyPath, status, code, message: "it may be there")
        await #expect(throws: SlackError.self) { try await r.inbox.reply(Self.id, text: "on it") }
        #expect(r.inbox.unsettled[Self.id]?.why.contains("it may be there") == true)
        thread()
        _ = try await r.inbox.readThread(Self.id)
        machine.answer(Self.replyPath, 200, Self.item())
        try await r.inbox.reply(Self.id, text: "on it")
        #expect(keys.count == 2 && keys[0] != keys[1])
        stop(r)
    }

    /// Nothing was sent: the same key may try again, with no thread to read.
    @Test(arguments: [(409, "slack_failed"), (429, "slack_rate_limited"), (409, "credential_changed")])
    func whatWasNotSentTriesAgainWithItsKey(status: Int, code: String) async throws {
        let r = await served()
        machine.refuse(Self.replyPath, status, code, message: "nothing was sent")
        await #expect(throws: SlackError.failed("nothing was sent")) { try await r.inbox.reply(Self.id, text: "on it") }
        #expect(r.inbox.unsettled[Self.id] == nil)
        machine.answer(Self.replyPath, 200, Self.item())
        try await r.inbox.reply(Self.id, text: "on it")
        #expect(keys.count == 2 && keys[0] == keys[1])
        stop(r)
    }

    /// A thread Slack didn't answer, or one asked before the reply, says nothing of it.
    @Test func onlyAThreadReadLiveSinceCounts() async throws {
        let r = await served()
        thread()
        machine.hold("GET /slack/items/\(Self.id)/thread")
        let early = Task { try await r.inbox.readThread(Self.id) }
        await eventually("asked") { machine.count("GET /slack/items/\(Self.id)/thread") == 1 }
        machine.refuse(Self.replyPath, 502, "slack_unknown", message: "x")
        await #expect(throws: SlackError.self) { try await r.inbox.reply(Self.id, text: "on it") }
        machine.release("GET /slack/items/\(Self.id)/thread")
        _ = try await early.value
        #expect(r.inbox.unsettled[Self.id]?.checked == false, "asked before it was sent")
        thread(error: #""timed out""#)
        _ = try await r.inbox.readThread(Self.id)
        #expect(r.inbox.unsettled[Self.id]?.checked == false, "the machine's stored copy isn't Slack's word")
        stop(r)
    }

    /// Yours, with those words, since: it looks sent, and it is still the person who decides.
    @Test func wordsFoundInTheThreadAreSaidToBeThere() async throws {
        let r = await served()
        machine.refuse(Self.replyPath, 502, "sent_not_recorded", message: "x")
        await #expect(throws: SlackError.self) { try await r.inbox.reply(Self.id, text: "on it") }
        func message(_ ts: String, _ text: String, mine: Bool) -> String { #"{"ts":"\#(ts)","author":{"id":"U1","name":"me","isBot":false},"text":"\#(text)","mine":\#(mine)}"# }
        thread([message("1796119800.1", "on it", mine: false), message("1796000000.1", "on it", mine: true)].joined(separator: ","))
        _ = try await r.inbox.readThread(Self.id)
        #expect(r.inbox.unsettled[Self.id]?.isThere == false, "someone else's, or long before")
        thread(message("1796119801.1", "@Mika on it", mine: true))
        _ = try await r.inbox.readThread(Self.id)
        #expect(r.inbox.unsettled[Self.id]?.isThere == true && machine.count(Self.replyPath) == 1)
        machine.answer("PATCH /slack/items/\(Self.id)", 200, Self.item(split: "done", done: #""2026-12-01T10:06:00.000Z""#))
        await r.inbox.done(Self.id)
        #expect(r.inbox.unsettled[Self.id] == nil, "done settles it")
        stop(r)
    }

    /// The pane reads the thread by itself after such an answer, and sends nothing by itself.
    @Test func thePaneReadsTheThreadAndNeverResends() async {
        let r = await served()
        let pane = InboxSlackPane(slack: r.inbox)
        pane.pick(Self.id)
        pane.setDraft(Self.id, "on it")
        thread()
        machine.refuse(Self.replyPath, 502, "slack_unknown", message: "Slack timed out")
        await pane.send(Self.id)
        #expect(machine.count("GET /slack/items/\(Self.id)/thread") == 1 && machine.count(Self.replyPath) == 1)
        #expect(pane.draft(Self.id) == "on it" && r.inbox.unsettled[Self.id]?.checked == true)
        #expect(InboxSlack.sendLabel(nudging: false, again: true) == "Send again")
        #expect(InboxSlack.unsettledLine(r.inbox.unsettled[Self.id]!).hasSuffix("It isn't in the thread as just read. Send again posts it again."))
        stop(r)
    }

    /// The stream moving on while it was out leaves it unknown too.
    @Test func aReplyWhoseAnswerNobodyHeardMayHaveBeenSent() async throws {
        let r = await served()
        machine.answer(Self.replyPath, 200, Self.item())
        machine.hold(Self.replyPath)
        let sending = Task { try await r.inbox.reply(Self.id, text: "on it") }
        await eventually("out") { machine.count(Self.replyPath) == 1 }
        r.connection.link.epoch += 1
        machine.release(Self.replyPath)
        await #expect(throws: SlackError.self) { try await sending.value }
        #expect(r.inbox.unsettled[Self.id]?.checked == false)
        stop(r)
    }

    @Test func aRefusedReplyIsAnotherOneNextTime() async {
        let r = await served(), at = "POST /slack/items/\(Self.id)/reply"
        machine.refuse(at, 409, "slack_refused", message: "it looks like a secret")
        await #expect(throws: SlackError.failed("it looks like a secret")) { try await r.inbox.reply(Self.id, text: "a") }
        await #expect(throws: SlackError.self) { try await r.inbox.reply(Self.id, text: "a") }
        let keys = machine.calls.filter { $0.key == at }.map { $0.headers["Idempotency-Key"] }
        #expect(keys.count == 2 && keys[0] != keys[1])
        stop(r)
    }

    /// A draft is the draft's own tap only while its words are exactly as shown.
    @Test func onlyAnUnchangedDraftIsTheDraftsTap() async throws {
        let r = rig(), at = "POST /slack/items/\(Self.id)/reply"
        let drafted = Self.item(more: #","draft":{"id":"d1","kind":"reply","text":"on it","hash":"h","expiresAt":"x"}"#)
        machine.answer("GET /slack/items", 200, Self.snapshot([drafted]))
        machine.answer(at, 200, drafted)
        await live(r)
        try await r.inbox.reply(Self.id, text: "on it")
        #expect(machine.body(at).isEmpty, "a body with a flag isn't flat")
        #expect(machine.last(at)?.json == ["text": "on it", "nudge": false, "draftId": "d1", "draftHash": "h"])
        try await r.inbox.reply(Self.id, text: "on it!", nudge: true)
        #expect(machine.last(at)?.json == ["text": "on it!", "nudge": true])
        stop(r)
    }

    /// The list that was on its way when a write landed is older than it.
    @Test func aListAskedBeforeAWriteIsAskedAgain() async {
        let r = await served(), at = "PATCH /slack/items/\(Self.id)"
        machine.hold("GET /slack/items")
        machine.changed(.slack, #""workspace":"T1""#)
        await eventually("asked") { machine.count("GET /slack/items") == 2 }
        machine.answer(at, 200, Self.item(split: "done", done: #""2026-12-01T10:06:00.000Z""#))
        await r.inbox.done(Self.id)
        machine.release("GET /slack/items")
        await eventually("asked again") { machine.count("GET /slack/items") == 3 }
        stop(r)
    }

    @Test func aThreadSlackDidntAnswerSaysItIsTheStoredOne() async throws {
        let r = await served()
        machine.answer("GET /slack/items/\(Self.id)/thread", 200, #"{"id":"a","workspace":"T1","channel":{"id":"C1","name":"x","kind":"channel"},"threadTs":"1.1","messages":[{"ts":"1.1","author":{"id":"U2","name":"Mika","isBot":false},"text":"hi","files":[{"id":"F","name":"log.txt","kind":"text"}]}],"truncated":false,"error":"timed out"}"#)
        let read = try await r.inbox.readThread(Self.id)
        #expect(read.messages.map(\.text) == ["hi"] && read.messages[0].files == ["log.txt"] && read.note?.contains("last stored") == true)
        stop(r)
    }

    // MARK: The one who says it

    // MARK: Workspaces, watches, kind and tickets

    @Test func aTagShowsOnlyWhereWorkspacesMix() async {
        let r = await served()
        #expect(r.inbox.workspaceTag(r.inbox.items[Self.id]!) == nil)
        machine.answer("GET /slack/items", 200, Self.snapshot([Self.item(), Self.item("T2:C9:1.1", workspace: "T2")],
                                                              [Self.workspace(), Self.workspace("T2", "Globex", error: #""ratelimited""#)]))
        machine.changed(.slack)
        await eventually("both") { r.inbox.items.count == 2 }
        #expect(r.inbox.workspaceTag(r.inbox.items[Self.id]!) == "Acme" && r.inbox.workspaceTag(r.inbox.items["T2:C9:1.1"]!) == "Globex")
        #expect(r.inbox.failingWorkspaces.map(\.team) == ["T2"])
        machine.answer("GET /slack/items", 200, Self.snapshot([Self.item()], [Self.workspace(error: #""invalid_auth""#)]))
        machine.changed(.slack)
        await eventually("all failed") { if case .failed = r.inbox.state { true } else { false } }
        #expect(r.inbox.failingWorkspaces.isEmpty, "the whole list's card says it")
        stop(r)
    }

    /// The machine's own words for why not, when it says; a VIP by its word over the names here.
    @Test func whatTheMachineSaysOfAnItemIsTheItems() throws {
        let i = SlackMachine.item(try JSONDecoder().decode(MachineSlackItem.self, from: Data(Self.item(more: #","vip":false,"actions":[{"id":"task","allowed":false,"reason":"already a ticket","confirm":null},{"id":"done","allowed":true,"reason":null,"confirm":null}]"#).utf8)), vips: ["Mika Kato"])
        #expect(i.machine.isVip == false && i.machine.off == [.task: "already a ticket"])
    }

    @Test func aMessagesFormattingIsDrawnAndNeverReadAsMarkdown() throws {
        let t = try JSONDecoder().decode(MachineSlackThread.self, from: Data(#"{"messages":[{"ts":"1.1","author":{"id":"U1","name":"me","isBot":false},"text":"x","runs":[{"text":"bold","style":["bold"]},{"text":" [a](https://evil.example) "},{"text":"site","link":"https://acme.com"}]}]}"#.utf8))
        let a = try #require(SlackMachine.attributed(t.messages[0].runs))
        #expect(String(a.characters) == "bold [a](https://evil.example) site")
        #expect(a.runs.compactMap(\.link).map(\.absoluteString) == ["https://acme.com"])
        #expect(SlackMachine.attributed([]) == nil)
    }

    @Test func aTicketIsMadeOnceAndItsIdIsTheBoards() async throws {
        let r = await served(), at = "POST /slack/items/\(Self.id)/task", ticket = UUID()
        machine.fail(at, .timedOut)
        await #expect(throws: SlackError.self) { _ = try await r.inbox.makeMachineTicket(Self.id, title: "Crash on wake") }
        machine.fail(at, nil)
        machine.answer(at, 201, #"{"id":"\#(ticket.uuidString)"}"#)
        #expect(try await r.inbox.makeMachineTicket(Self.id, title: "Crash on wake") == ticket)
        let keys = machine.calls.filter { $0.key == at }.map { $0.headers["Idempotency-Key"] }
        #expect(keys.count == 2 && keys[0] == keys[1] && machine.body(at) == ["title": "Crash on wake"])
        machine.refuse(at, 409, "already_task", message: "it is a ticket already")
        await #expect(throws: SlackError.failed("it is a ticket already")) { _ = try await r.inbox.makeMachineTicket(Self.id, title: "Crash") }
        stop(r)
    }

    @Test func kindAndRelationAreThePersonsWord() async {
        let r = await served()
        machine.answer("PATCH /slack/items/\(Self.id)", 200, Self.item(more: #","conversation":{"classification":{"kind":"bug","verdict":"ok"}}"#))
        await r.inbox.setKind(Self.id, "bug")
        #expect(r.inbox.item(Self.id)?.machine.kind == "bug" && machine.body("PATCH /slack/items/\(Self.id)") == ["kind": "bug"])
        machine.refuse("POST /slack/items/\(Self.id)/relation", 400, "bad_relation", message: "target is not among the thread's candidates")
        await r.inbox.relate(Self.id, .inProgress, target: "t1")
        #expect(r.inbox.refusals[Self.id] == "target is not among the thread's candidates")
        stop(r)
    }

    @Test func watchesChangeInPlaceAndARefusalIsSaid() async {
        let r = await served()
        func watch(_ enabled: Bool, _ floor: String = "null") -> String { #"{"id":"w1","workspace":"T1","kind":"keyword","value":"luna","label":"luna","channels":[],"enabled":\#(enabled),"builtin":false,"priority":\#(floor)}"# }
        machine.answer("POST /slack/watches", 201, watch(true))
        #expect(await r.inbox.watches { try await $0.addWatch(workspace: "T1", kind: .keyword, value: "luna", label: "luna", floor: nil, key: "k") } == nil)
        #expect(r.inbox.machineWatches.map(\.label) == ["luna"])
        machine.answer("PATCH /slack/watches/w1", 200, watch(false, #""P1""#))
        #expect(await r.inbox.watches { try await $0.changeWatch("w1", enabled: false, floor: nil) } == nil)
        #expect(r.inbox.machineWatches.first?.enabled == false && r.inbox.machineWatches.first?.priority == .p1)
        machine.refuse("DELETE /slack/watches/w1", 409, "builtin", message: "@here can only be switched off")
        #expect(await r.inbox.watches { try await $0.removeWatch("w1") } == "@here can only be switched off")
        #expect(r.inbox.machineWatches.count == 1)
        machine.answer("DELETE /slack/watches/w1", 204, "")
        #expect(await r.inbox.watches { try await $0.removeWatch("w1") } == nil && r.inbox.machineWatches.isEmpty)
        stop(r)
        #expect(await r.inbox.watches { try await $0.removeWatch("w1") } != nil, "no machine: nothing is sent")
    }

    // MARK: The tab's words

    @Test func snoozedAndDoneFoldAtTheEnd() throws {
        func item(_ id: String, _ split: String) throws -> SlackItem { SlackMachine.item(try JSONDecoder().decode(MachineSlackItem.self, from: Data(Self.item(id, split: split).utf8))) }
        let all = [try item("T1:C1:1.1", "needs_reply"), try item("T1:C1:2.1", "snoozed"), try item("T1:C1:3.1", "done")]
        let sections = SlackItems.sections(all, now: Date(timeIntervalSince1970: 1_796_119_800))
        let shut = InboxSlack.groups(sections, open: [])
        #expect(shut.map(\.title) == ["Needs a reply", "Snoozed · 1", "Done · 1"] && InboxSlack.ids(shut) == ["T1:C1:1.1"])
        #expect(InboxSlack.ids(InboxSlack.groups(sections, open: ["done"])) == ["T1:C1:1.1", "T1:C1:3.1"])
    }

    @Test func whatIsOffSaysTheMachinesReason() throws {
        let i = SlackMachine.item(try JSONDecoder().decode(MachineSlackItem.self, from: Data(Self.item(split: "waiting_on_them", more: #","actions":[{"id":"reply","allowed":false,"reason":"no token","confirm":null},{"id":"nudge","allowed":false,"reason":"no token","confirm":null},{"id":"task","allowed":false,"reason":"already a ticket","confirm":null}]"#).utf8)))
        #expect(InboxSlack.replyBlocker(setUp: true, text: "hi", sending: false, off: InboxSlack.off(i, .reply)) == "Off: no token")
        #expect(!InboxSlack.offersNudge(i, now: Date()) && InboxSlack.off(i, .task) == "already a ticket" && InboxSlack.off(nil, .task) == nil)
    }

    @Test func aWorkspaceThatFailsSaysItsOwnAge() throws {
        let w = try JSONDecoder().decode(MachineSlackWorkspace.self, from: Data(Self.workspace("T2", "Globex", error: #""ratelimited""#).utf8))
        #expect(InboxSlack.failingLine(w, now: Date(timeIntervalSince1970: 1_796_119_500 + 720)) == "Globex can't be read: ratelimited. Read 12 m ago.")
    }

    /// Only a candidate of the machine's is a target, and a closed ticket isn't one it takes.
    @Test func aRelationIsOneOfTheMachinesCandidates() throws {
        let i = SlackMachine.item(try JSONDecoder().decode(MachineSlackItem.self, from: Data(Self.item(more: #","conversation":{"shortlist":[{"id":"t1","kind":"open","title":"Crash"},{"id":"t2","kind":"closed","title":"Old"},{"id":"b1","kind":"backlog","title":"Later"}],"relation":{"type":"related_to_backlog","target":"b1"}}"#).utf8)))
        #expect(InboxSlack.relationRows(i.machine).map(\.id) == ["c:t1", "c:b1", "new", "none"] && InboxSlack.relationLabel(i.machine) == "About Later")
        #expect(InboxSlack.relation("c:t1", i.machine)?.0 == .inProgress && InboxSlack.relation("c:b1", i.machine)?.0 == .backlog)
        #expect(InboxSlack.relation("c:made-up", i.machine) == nil && InboxSlack.relation("none", i.machine)?.1 == nil)
    }

    @Test func tIsTheMachinesTicketAndOffWhenItSaysSo() async {
        let r = await served()
        let pane = InboxSlackPane(slack: r.inbox)
        #expect(pane.makeTicket(Self.id) && pane.ticketing == Self.id)
        pane.ticketing = nil
        machine.answer("GET /slack/items", 200, Self.snapshot([Self.item(more: #","actions":[{"id":"task","allowed":false,"reason":"already a ticket","confirm":null}]"#)]))
        machine.changed(.slack)
        await eventually("off") { InboxSlack.off(r.inbox.item(Self.id), .task) != nil }
        #expect(!pane.makeTicket(Self.id) && pane.ticketing == nil)
        stop(r)
    }
}
