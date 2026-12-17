import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What stands for the machine's inbox, in a test.
@MainActor
@Observable
final class FakeInboxSource: InboxMachineSource {
    var items: [MachineInbox.Item] = []
    var digest: MachineDigest?
    var refusal: String?
    var readAt: Date? = Date()
    var makesNotices: Bool? = true
    var marks: [(String, InboxMark)] = []
    var seen = 0
    init(_ items: [WireValue] = []) { self.items = items.map(InboxJSON.read) }
    func mark(_ key: String, _ mark: InboxMark, rev: Int?) async -> String? { marks.append((key, mark)); return nil }
    func rev(of key: String) -> Int? { 3 }
    func approveAll(_ gates: InboxApproveAll) async throws -> [InboxApproved.Result] { [] }
    func digestSeen() async -> String? { seen += 1; return nil }
    func refresh() {}
}

@MainActor
struct InboxMachineTests {
    private let now = Date()
    private func inbox(_ items: [WireValue], reads: InboxMachine.Reads = .init(tickets: true, github: true, slack: true)) -> (InboxMachine, FakeInboxSource) {
        let m = InboxMachine(reads: { reads }), source = FakeInboxSource(items)
        m.take(source)
        return (m, source)
    }
    private static let all = [InboxJSON.item(InboxJSON.taskKey), InboxJSON.pr, InboxJSON.p0, InboxJSON.item("base:acme/app:base", kind: "base", split: "machine", task: nil, gate: nil)]

    // MARK: Who lists what

    /// What this Mac still reads itself it still derives itself: never both.
    @Test func onlyWhatTheMachineReadsComesFromIt() {
        func kinds(_ reads: InboxMachine.Reads) -> [MachineInbox.Kind] { inbox(Self.all, reads: reads).0.items!.map(\.kind) }
        #expect(kinds(.init(tickets: true, github: true, slack: true)) == [.ticket, .pr, .slack, .base])
        #expect(kinds(.init(tickets: true)) == [.ticket, .base] && kinds(.init(github: true)) == [.pr, .base] && kinds(.init()) == [.base])
        #expect(InboxMachine(reads: { .init(tickets: true) }).items == nil, "off, it has no say")
    }

    // MARK: Chips and lanes

    @Test func theChipsAddUpAndTheStreamPutsWhatIsLateAndPressingOnTop() {
        let rows = InboxMachine.rows(asks: [], items: Self.all.map(InboxJSON.read) + [InboxJSON.read(InboxJSON.item("task:x", split: "failed"))])
        let slack = Inbox.Tab(id: InboxSlack.tabId, label: "Slack", count: 2)
        let chips = InboxMachine.chips(rows, more: [slack])
        #expect(chips[0].id == "all" && chips[0].count == chips.dropFirst().reduce(0) { $0 + $1.count }, "one count: All is the sum of the chips")
        #expect(InboxMachine.chip("stale", more: []) == "all" && InboxMachine.chip(InboxSlack.tabId, more: []) == "all" && InboxMachine.chip(InboxSlack.tabId, more: [slack]) == InboxSlack.tabId)
        #expect(InboxMachine.step(chips.map(\.id), from: "all", -1) == InboxSlack.tabId && InboxMachine.step(chips.map(\.id), from: "all", 1) == chips[1].id)
        let groups = InboxMachine.stream(rows, source: .all)
        #expect(groups.first?.lane == .needsYou && groups.flatMap(\.rows).count == rows.count)
        #expect(InboxMachine.walk(["a", "b"], from: "b", 1) == "b" && InboxMachine.walk(["a", "b"], from: nil, 1) == "a" && InboxMachine.walk([], from: nil, 1) == nil)
    }

    /// HookServer's come first, and are answered under Review.
    @Test func whatThisMacHoldsComesFirst() {
        let ask = Inbox.Item(kind: .question, taskId: UUID(), since: now, ticket: "LUNA-9", text: "asks")
        let rows = InboxMachine.rows(asks: [ask], items: Self.all.map(InboxJSON.read))
        #expect(rows.first == .local(ask) && InboxMachine.stream(rows, source: .tickets).flatMap(\.rows).contains(.local(ask)) && InboxMachine.stream(rows, source: .all).flatMap(\.rows).count == rows.count)
    }

    @Test func eachKindOpensWhereItIsActedOn() {
        func place(_ v: WireValue) -> InboxMachine.Place { InboxMachine.place(InboxJSON.read(v)) }
        #expect(place(InboxJSON.item(InboxJSON.taskKey)) == .ticket(TicketJSON.id) && place(InboxJSON.item("budget:x", kind: "budget", split: "machine")) == .ticket(TicketJSON.id))
        #expect(place(InboxJSON.pr) == .pull(URL(string: "https://github.com/acme/app/pull/7")!) && place(InboxJSON.p0) == .slack("T1:C1:1.2"))
        #expect(place(InboxJSON.item("ticket_draft:d", kind: "ticket_draft", task: nil)) == .machine(.tickets) && place(InboxJSON.item("compliance_draft:d", kind: "compliance_draft", task: nil)) == .machine(.compliance))
        #expect(place(InboxJSON.item("base:a:base", kind: "base", task: nil)) == .machine(.repos) && place(InboxJSON.item("mcp:linear", kind: "mcp", task: nil)) == .machineSettings)
        #expect(place(InboxJSON.item("new:1", kind: "later", task: nil)) == .nowhere)
        for bad in ["pr:acme/app", "pr:acme#7", "pr:../app#7", "pr:a/b/c/d#7", "pr:acme/app?x#7", "pr:acme/app#-1", "pr:evil.com/acme/app#7", "x"] { #expect(InboxMachine.pullURL(bad) == nil, "\(bad)") }
    }

    // MARK: What is asked

    @Test func approveAllListsEachAndWarnsOfAMerge() throws {
        let two = "0f8c1d1e-0000-4000-8000-000000000015"
        let (m, source) = inbox([InboxJSON.item(InboxJSON.taskKey), InboxJSON.item("task:\(two)", task: two, title: "Cut 1.2", why: "choose ship", gate: "g2", actions: [TicketJSON.action("approve", confirm: "This merges the pull request.")])])
        let prompt = try #require(InboxMachineVerbs(inbox: m, refuse: { _ in }).approveAll(m.items!, board: Board()))
        #expect(prompt.accepts == .yOnly && prompt.question == "Approve all 2?" && prompt.facts.contains { $0.value.contains("Cut 1.2") })
        #expect(prompt.facts.contains { $0.value == "This merges the pull request." })
        // One moved on before the answer: only the other goes.
        source.items = [InboxJSON.read(InboxJSON.item(InboxJSON.taskKey))]
        #expect(prompt.send(.yes)?.contains("1 of 2") == true)
        #expect(InboxMachineVerbs(inbox: m, refuse: { _ in }).approveAll([], board: Board()) == nil)
    }

    /// The board knows it is at the ship gate, whatever the item says.
    @Test func aReleaseIsWarnedOfByItsState() {
        var board = Board()
        var t = BoardTask(id: TicketJSON.id, number: 14, title: "Cut 1.2", columnId: BoardStage.ship.rawValue, order: 0)
        t.machine = BoardMachineFacts(ticketId: "t", state: "awaiting_ship", words: "ship")
        board.tasks = [t]
        let items = [InboxJSON.read(InboxJSON.item(InboxJSON.taskKey))]
        let facts = InboxMachineVerbs.facts(InboxMachine.together(items) { _ in "LUNA-14" }, items: items, board: board)
        #expect(facts.contains { $0.value == InboxMachineVerbs.release })
    }

    @Test func snoozeAsksUntilWhenAndDoneAsksNothing() async throws {
        let (m, source) = inbox([InboxJSON.pr])
        let verbs = InboxMachineVerbs(inbox: m, refuse: { _ in })
        let prompt = verbs.snooze(m.items![0], name: "acme/app#7", now: now)
        guard case .pick(let pick) = prompt.body else { Issue.record("no list"); return }
        #expect(pick.options.map(\.title).first == "1 hour" && pick.options.count == 4)
        #expect(prompt.send(.pick("1 hour")) == nil)
        await eventually("sent") { source.marks.count == 1 }
        #expect(source.marks[0].0 == "pr:acme/app#7" && source.marks[0].1 == .snooze(until: now.addingTimeInterval(3600)))
        verbs.done(m.items![0], name: "acme/app#7")
        await eventually("done") { source.marks.count == 2 && source.marks[1].1 == .done(true) && m.lastDone?.rev == 3 }
        verbs.undo()
        await eventually("undone") { source.marks.count == 3 && source.marks[2].1 == .done(false) && m.lastDone == nil }
    }

    @Test func anActionThatIsOffSaysTheMachinesReason() {
        let item = InboxJSON.read(InboxJSON.item(InboxJSON.taskKey, actions: [TicketJSON.action("approve", "Two people approve this one."), TicketJSON.action("request_changes")]))
        #expect(InboxMachineView.offReasons(item) == "Approve: Two people approve this one." && InboxMachineView.details(item, now: now).hasSuffix("Two people approve this one."))
        #expect(InboxMachine.together([item]) { _ in "" }.isEmpty)
    }

    // MARK: The digest

    @Test func theDigestIsOneLineBesideThisMacsOwn() throws {
        let (m, source) = inbox([])
        source.digest = try JSONDecoder().decode(MachineDigest.self, from: Data(#"{"since":"2026-11-30T18:40:00.000Z","groups":[{"group":"needs_you","taskIds":["a","b"]}]}"#.utf8))
        #expect(m.digestLine == "2 need you")
        #expect(InboxMachine.away(machine: m.digestLine, local: "While you were away: luna finished") == "While you were away: 2 need you · luna finished")
        #expect(InboxMachine.away(machine: nil, local: "x") == "x" && InboxMachine.away(machine: nil, local: nil) == nil)
        source.digest = try JSONDecoder().decode(MachineDigest.self, from: Data(#"{"since":null,"groups":[{"group":"needs_you","taskIds":["a"]}]}"#.utf8))
        #expect(m.digestLine == nil, "before it was looked at once it is the whole history")
    }

    @Test func itsGroupsAreTheTicketsByName() {
        var board = Board()
        board.projects = [BoardProject(name: "Luna", prefix: "LUNA")]
        var t = BoardTask(id: TicketJSON.id, number: 14, title: "Resume", columnId: BoardStage.triage.rawValue, order: 0)
        t.projectId = board.projects[0].id
        t.machine = BoardMachineFacts(ticketId: "t", state: "awaiting_approval", words: "waits", question: "Approve the plan?")
        board.tasks = [t]
        let digest = try! JSONDecoder().decode(MachineDigest.self, from: Data(#"{"since":"x","groups":[{"group":"shipped","taskIds":["gone"]},{"group":"needs_you","taskIds":["\#(TicketJSON.id.uuidString.lowercased())"]}]}"#.utf8))
        let groups = InboxDigestView.groups(digest, board: board)
        #expect(groups.map(\.name) == [.needsYou, .shipped] && groups[0].rows[0].name == "LUNA-14" && groups[0].rows[0].text == "Resume · Approve the plan?")
        #expect(InboxDigestView.headline(groups) == "1 shipped, 1 needs you." && InboxDigestView.headline([]) == "Nothing changed.")
        let monday = Date(timeIntervalSince1970: 1_790_000_000)
        #expect(InboxMachineView.since(nil, now: monday) == "So far" && InboxMachineView.since(monday.addingTimeInterval(-86_400 * 2), now: monday).split(separator: " ").count == 3)
    }

    // MARK: What is said

    private func sayer(_ m: InboxMachine, on: Bool = true, busy: Bool = false, _ said: @escaping (String) -> Void) -> InboxSay {
        return InboxSay(inbox: m, name: { $0 == TicketJSON.id.uuidString.lowercased() ? "LUNA-14" : nil }, canSay: { _ in !busy }, perform: { said($0.text) })
    }
    private func notice(_ v: WireValue) -> MachineNotice { try! v.decoded() }

    @Test func aNoticeIsSaidFromItsItem() {
        let (m, _) = inbox(Self.all)
        var lines: [String] = []
        let say = sayer(m) { lines.append($0) }
        #expect(say.hear([notice(InboxJSON.notice("n1"))]) == ["n1"] && lines == ["LUNA-14 needs you: approve plan"] && say.line == lines.last)
        #expect(say.hear([notice(InboxJSON.notice("n2", "pr", entity: "pr", ref: "acme/app#7")), notice(InboxJSON.notice("n3", "slack", entity: "slack", ref: "T1:C1:1.2"))]) == ["n2", "n3"])
        #expect(lines.last == "#incidents @mika: beta crashes — and 1 more", "the P0 leads")
        #expect(say.hear([notice(InboxJSON.notice("n4", ref: "gone"))]).isEmpty && lines.count == 2, "its item is gone: it needs nobody")
        #expect(say.hear([notice(InboxJSON.notice("n5", "jira_moved"))]) == ["n5"] && lines.last == "LUNA-14's issue was moved in Jira")
    }

    /// What this Mac reads itself it says itself, and what the machine makes no notices of is said as before: never twice.
    @Test func eachIsSaidByOneAlone() {
        let slack = notice(InboxJSON.notice("n", "slack", entity: "slack", ref: "T1:C1:1.2"))
        for (reads, on, makes) in [(InboxMachine.Reads(tickets: true, github: true, slack: true), true, true), (.init(tickets: true), true, true), (.init(tickets: true, slack: true), false, true), (.init(tickets: true, slack: true), true, false)] {
            let (m, source) = inbox(Self.all, reads: reads)
            source.makesNotices = makes
            var said = 0
            let mine = !sayer(m, on: on) { _ in said += 1 }.hear([slack]).isEmpty
            let slacks = ChatSay.saysOwn(byMachine: reads.slack, noNotices: m.makesNoNotices)
            #expect(mine != slacks && said == (mine ? 1 : 0), "\(reads) \(on) \(makes)")
        }
    }

    @Test func aLineIsHeldAndSaidOnlyWhileItStillWaits() {
        let (m, source) = inbox(Self.all)
        var lines: [String] = [], busy = true
        let say = InboxSay(inbox: m, name: { _ in "LUNA-14" }, canSay: { _ in !busy }, perform: { lines.append($0.text) })
        #expect(say.hear([notice(InboxJSON.notice("n1"))]) == ["n1"] && lines.isEmpty)
        busy = false
        source.items = []
        say.sayHeld()
        #expect(lines.isEmpty, "answered meanwhile")
        source.items = Self.all.map(InboxJSON.read)
        busy = true
        _ = say.hear([notice(InboxJSON.notice("n2"))])
        busy = false
        say.sayHeld()
        #expect(lines == ["LUNA-14 needs you: approve plan"])
        #expect(!InboxSay.logLine(say.said!, held: false).contains("approve plan"))
    }

    // MARK: The notch's queue

    private func queue(_ items: [WireValue]) -> [InboxQueue.Entry] {
        var s = InboxQueue.Sources(now: now)
        s.machine = items.map { InboxQueue.MachineCard(item: InboxJSON.read($0)) }
        return InboxQueue.entries(s)
    }

    @Test func theQueueTakesEachKindAndTheGateOpensItsTicket() throws {
        let es = queue([InboxJSON.item(InboxJSON.taskKey), InboxJSON.pr, InboxJSON.item("mcp:linear", kind: "mcp", split: "machine", task: nil, gate: nil),
                        InboxJSON.item("task:f", split: "failed"), InboxJSON.item("task:r", split: "review")])
        #expect(es.map(\.kind) == [.plan, .machine, .failed, .waiting, .checks], "what is yours before the pull requests")
        for e in es {
            #expect(InboxQueue.primary(e) == .openMachine && InboxQueue.snoozes(e) && !InboxQueue.buttons(e).contains { $0.action == .allow }, "\(e.id)")
        }
        #expect(InboxQueue.refusal(es[0]) == .openMachine && InboxQueue.refusal(es[2]) == nil)
        #expect(InboxQueue.label(es[0]) == "APPROVE" && InboxQueue.label(es[1]) == "SIGN IN" && InboxQueue.title(es[0]) == "Resume sessions" && InboxQueue.machineNotes(es[0].machine!) == ["approve plan"])
        #expect(NeedsYou(entries: es).count == es.count, "the header and the queue are one list")
    }

    /// A P0 rides along under what doesn't block an agent.
    @Test func aP0RidesAlong() {
        var s = InboxQueue.Sources(now: now)
        s.machine = [InboxQueue.MachineCard(item: InboxJSON.read(InboxJSON.item(InboxJSON.taskKey)))]
        s.messages = InboxDeck.machineMessages([InboxJSON.read(InboxJSON.p0), InboxJSON.read(InboxJSON.item("slack:x", kind: "slack", split: "reply", task: nil, gate: nil, priority: "P2"))])
        let es = InboxQueue.entries(s)
        #expect(s.messages.map(\.itemId) == ["T1:C1:1.2"] && s.messages[0].author == "mika" && s.messages[0].place == "#incidents")
        #expect(InboxIslandView.rider(for: es[0], in: es)?.message?.text == "beta crashes")
    }

    @Test func anOverdueOneAndAReasonAreOnItsCard() {
        let e = queue([InboxJSON.item(InboxJSON.taskKey, overdue: true, actions: [TicketJSON.action("approve", "Two people approve this one.")])])[0]
        #expect(InboxQueue.label(e) == "APPROVE · OVERDUE" && InboxQueue.machineNotes(e.machine!) == ["approve plan", "Two people approve this one."])
    }

    // MARK: Home

    @Test func upNextOpensTheTicketAndNeverApproves() {
        var i = UpNext.Inputs(now: now)
        i.inbox = (2, "Resume sessions", "approve plan")
        i.inboxMachine = .init(name: "LUNA-14", why: "approve plan", since: now.addingTimeInterval(-3120), ticket: TicketJSON.id)
        let line = UpNext.lines(i).first { $0.kind == .waitingTicket }
        #expect(line?.text == "LUNA-14" && line?.detail == "approve plan · 2 in Inbox" && line?.lead == "52 m" && line?.destination == .board(TicketJSON.id) && line?.action == .go("Open ↗"))
    }
}
