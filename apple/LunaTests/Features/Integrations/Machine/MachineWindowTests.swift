import AppKit
import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Machine mode's keys end to end: a press on the desk's table, what it asks, what reaches the machine.
@MainActor
struct MachineWindowTests {
    let machine = FakeMachine()
    let fake = FakeHost()
    /// The token of the machine this Mac has set up: taken away, the machine is gone.
    final class Token: @unchecked Sendable { var kept = true }
    let token = Token()

    func up(running: [MachineTicket] = [], _ answer: (FakeMachine) -> Void = { _ in }) async -> (MachineConnection, MachineWindow) {
        machine.answer("GET /health", 200, #"{"ok":true,"instanceId":"i1","slots":{"max":3,"active":1,"draining":false}}"#)
        machine.answer("GET /tasks", 200, #"[{"id":"t1","title":"Build it","state":"implementing","route":"build","updatedAt":"x","running":true,"seq":1}]"#)
        machine.answer("GET /backlog", 200, MachineOpsDomainTests.backlog)
        machine.answer("GET /tickets", 200, MachineOpsDomainTests.tickets)
        machine.answer("GET /compliance/drafts", 200, #"{"drafts":[{"id":"q:acme/api","kind":"questionnaire","repo":"acme/api","title":"Vendor form","text":"x","status":"waiting","hash":"h1","targets":[{"kind":"wiki","repo":"acme/api","path":"Compliance/x.md"}]}]}"#)
        machine.answer("GET /repos", 200, MachineOpsDomainTests.repos)
        machine.answer("GET /engines", 200, "[]")
        machine.answer("GET /metrics", 200, #"{"since":"x","until":"y","byRepo":[],"byEngine":[]}"#)
        machine.answer("GET /economy", 200, #"{"facts":[{"id":"f1","state":"active","text":"CI=1"}],"tools":{"build":{"mask":[],"proposal":[{"unit":"agent","unusedRuns":8,"cards":5}]}}}"#)
        answer(machine)
        let c = MachineConnection(client: MachineClient(transport: machine, tokens: { [token] _ in token.kept ? "t" : nil }), isTestHost: false, host: fake.host, running: { _ in [] },
                                  workspace: NotificationCenter(), now: { [fake] in fake.now }, pause: { _ in try await Task.sleep(for: .milliseconds(5)) })
        let d = MachineOpsDomain(link: c.link, now: { [fake] in fake.now }, wait: { _ in try await Task.sleep(for: .milliseconds(2)) })
        c.register(d)
        c.configurationChanged()
        await eventually("live") { d.status == .live }
        let nav = BoardNavigator()
        let w = MachineWindow(ops: d, nav: nav, now: { [fake] in fake.now }, running: { running })
        w.appear()
        return (c, w)
    }

    func stop(_ c: MachineConnection) {
        token.kept = false
        c.configurationChanged()
    }

    /// The row a key presses now; a press of it, answered "yes" when it asks.
    @discardableResult
    func press(_ w: MachineWindow, _ key: Character) -> KeyPrompt? {
        guard case .run(let row) = w.source.table.resolve(KeyInput(KeyStroke(key))) else { return nil }
        guard row.risk == .none else { return w.source.prompt(row.id) }
        w.source.run(row.id, KeyStroke(key))
        return nil
    }

    @Test func theBacklogsKeys() async throws {
        let (c, w) = await up()
        w.view = .backlog
        await eventually("read") { w.item?.id == "b1" }
        machine.answer("POST /backlog/b1/bump", 200, "{}")
        press(w, "b")
        await eventually("bumped") { w.said == "One more report of “Fix the webhook”" }
        let ask = try #require(press(w, "d"))
        #expect(ask.accepts == .yOnly && ask.tone == .red && machine.count("POST /backlog/b1/decline") == 0)
        machine.answer("POST /backlog/b1/decline", 200, #"{"id":"b1"}"#)
        machine.answer("GET /backlog", 200, "[]")
        #expect(ask.send(.yes) == nil)
        await eventually("gone") { w.ops.backlog.value == [] }
        #expect(machine.count("POST /backlog/b1/decline") == 1 && ask.send(.yes)?.contains("moved on") == true)
        stop(c)
    }

    @Test func aDraftIsPostedAsItWasReadAndOnlyAfterAYes() async throws {
        let (c, w) = await up()
        w.view = .tickets
        await eventually("read") { w.ticket != nil }
        let ask = try #require(press(w, "a"))
        #expect(ask.question == "Post this draft to PAY-1?" && ask.accepts == .yOnly && ask.facts.contains(.init(label: "Text", value: "t")) && ask.facts.last?.label == "As")
        machine.answer("POST /tickets/PAY-1/approve", 200, "{}")
        #expect(ask.send(.yes) == nil)
        await eventually("posted") { w.said == "Posted to PAY-1" }
        #expect(machine.body("POST /tickets/PAY-1/approve") == ["draft": "d1", "hash": "h1"])
        // Another text since: what was read isn't what would be posted.
        let stale = try #require(press(w, "a"))
        machine.answer("GET /tickets", 200, MachineOpsDomainTests.tickets.replacingOccurrences(of: "\"h1\"", with: "\"h2\""))
        machine.changed(.tickets)
        await eventually("changed") { w.ticketDraft?.hash == "h2" }
        #expect(stale.send(.yes) == "PAY-1 moved on; nothing was sent" && machine.count("POST /tickets/PAY-1/approve") == 1)
        // x is ignore there, at once.
        machine.answer("POST /tickets/PAY-1/ignore", 200, "{}")
        press(w, "x")
        await eventually("ignored") { w.said == "Ignored: kept, not posted" }
        press(w, "e")
        if case .editTicket(let t, _)? = w.sheet { #expect(t.key == "PAY-1") } else { Issue.record("no sheet") }
        stop(c)
    }

    @Test func compliancesApproveNamesItsTarget() async throws {
        let (c, w) = await up()
        w.view = .compliance
        await eventually("read") { w.draft != nil }
        let ask = try #require(press(w, "a"))
        #expect(ask.question == "Post to acme/api wiki › Compliance/x.md?" && ask.facts.prefix(2).map(\.value) == ["Vendor form", "acme/api wiki › Compliance/x.md"] && ask.accepts == .yOnly)
        machine.refuse("POST /compliance/drafts/q:acme%2Fapi/approve", 409, "stale_draft", message: "The draft changed; read it again.")
        _ = ask.send(.yes)
        await eventually("refused") { w.said == "The draft changed; read it again." }
        #expect(w.ops.refusals["q:acme/api"] == w.said)
        let before = w.scrolled
        press(w, "J"); press(w, "J"); press(w, "K")
        #expect(w.scrolled == before + 1)
        machine.answer("GET /compliance/repos", 200, #"{"repos":["acme/api","acme/web"]}"#)
        let pick = try #require(press(w, "p"))
        guard case .pick = pick.body else { Issue.record("no list"); return stop(c) }
        machine.answer("POST /compliance/drafts/q:acme%2Fapi/repo", 200, #"{"id":"q:acme/api","kind":"questionnaire","repo":"acme/web","title":"Vendor form","text":"y","status":"waiting","hash":"h2"}"#)
        #expect(pick.send(.pick("acme/web")) == nil)
        await eventually("answered") { w.said == "Answered again from acme/web" }
        #expect(machine.body("POST /compliance/drafts/q:acme%2Fapi/repo") == ["repo": "acme/web"])
        stop(c)
    }

    @Test func theEconomyDropsApprovesAndRestores() async throws {
        let (c, w) = await up()
        w.view = .economy
        await eventually("read") { w.row?.id == "fact:f1" }
        let drop = try #require(press(w, "d"))
        #expect(drop.accepts == .yOnly && drop.tone == .red)
        machine.answer("POST /economy/facts/f1/drop", 200, #"{"dropped":false}"#)
        _ = drop.send(.yes)
        await eventually("said") { w.said == "The Harness doesn't hold that fact." }
        #expect(press(w, "a") == nil, "off on a fact")
        w.pick("proposal:build:agent")
        let mask = try #require(press(w, "a"))
        #expect(mask.question == "Leave agent out of build's runs?")
        machine.answer("POST /economy/mask/approve", 200, #"{"approved":true}"#)
        _ = mask.send(.yes)
        await eventually("approved") { machine.count("POST /economy/mask/approve") == 1 && w.ops.busy.isEmpty }
        #expect(machine.body("POST /economy/mask/approve") == ["repo": "/w/shop", "pack": "build"])
        machine.answer("POST /economy/mask/restore", 200, #"{"restored":true}"#)
        press(w, "r")
        await eventually("restored") { machine.body("POST /economy/mask/restore") == ["repo": "/w/shop", "pack": "build", "unit": "agent"] }
        machine.answer("POST /economy/import", 200, #"{"runs":4}"#)
        press(w, "I")
        await eventually("imported") { w.ops.jobs.first?.state == .done }
        stop(c)
    }

    @Test func theFloorsBaseIsApprovedByNameAndImage() async throws {
        let (c, w) = await up()
        await eventually("read") { w.ops.floor.value != nil && w.ops.repos.value != nil }
        #expect(w.floorFacts.repos == 1 && w.floorPick == nil)
        w.run(FloorKeys.Action.next)
        #expect(w.floorPick?.name == "shop")
        let ask = try #require(press(w, "A"))
        #expect(ask.question == "Approve shop's base image?" && ask.facts.first?.value == "ghcr.io/acme/base:2" && ask.accepts == .yOnly)
        machine.answer("POST /repos/base/approve", 200, "{}")
        #expect(ask.send(.yes) == nil)
        await eventually("approved") { machine.body("POST /repos/base/approve") == ["repo": "/w/shop", "base": "ghcr.io/acme/base:2"] }
        w.run(FloorKeys.Action.next)
        #expect(w.floorPick == nil)
        stop(c)
    }

    @Test func slotsAndDrainAskAndResumeDoesNot() async throws {
        let (c, w) = await up()
        await eventually("read") { w.ops.floor.value?.health != nil }
        machine.answer("PATCH /slots", 200, #"{"max":4,"active":1,"draining":false}"#)
        let slots = try #require(try? w.ask(.slots(4)).get())
        #expect(slots.question == "Run 4 stages at once?" && machine.count("PATCH /slots") == 0)
        #expect(slots.send(.yes) == nil)
        // The pool is one row to the desk: the next act is refused while this one reads the floor again.
        await eventually("set") { machine.count("PATCH /slots") == 1 && w.ops.busy.isEmpty }
        machine.answer("POST /drain", 200, #"{"max":4,"active":1,"draining":true}"#)
        #expect(try #require(try? w.ask(.drain).get()).send(.yes) == nil)
        await eventually("drained") { machine.count("POST /drain") == 1 && w.ops.busy.isEmpty }
        machine.answer("POST /resume", 200, #"{"max":4,"active":1,"draining":false}"#)
        #expect(w.command(.resume) == nil)
        await eventually("resumed") { machine.count("POST /resume") == 1 }
        stop(c)
    }

    @Test func commandsOpenViewsAndSayWhereTheRestIs() async throws {
        let (c, w) = await up()
        await eventually("repos") { !w.repos.isEmpty }
        #expect(w.command(.view(.economy)) == nil && w.view == .economy)
        #expect(w.command(.new("x"))?.message == "That is the board's: open it there.")
        #expect(w.command(.report)?.message == "No report is waiting.")
        #expect(w.command(.design(.spec("https://www.figma.com/design/x"))) == nil)
        #expect(w.sheet == .job(.init(kind: .designSpec, text: "https://www.figma.com/design/x", repo: OpsRepo("/w/shop"))))
        if case .success(let p) = w.ask(.setup("shop")) { #expect(p.question == "Set up shop?") } else { Issue.record("no prompt") }
        if case .failure(let p) = w.ask(.setup("zebra")) { #expect(p.message == "The Harness knows no repository named zebra.") } else { Issue.record("a prompt") }
        w.view = .backlog
        #expect(w.command(.filter("hook")) == nil && w.query == "hook")
        w.view = .floor
        #expect(w.query.isEmpty && w.command(.filter("x")) != nil)
        stop(c)
    }

    @Test func theRowsWalkAndLetGo() async {
        let (c, w) = await up { $0.answer("GET /backlog", 200, #"[{"id":"a","title":"A"},{"id":"b","title":"B"},{"id":"c","title":"C"}]"#) }
        w.view = .backlog
        await eventually("read") { w.rows == ["a", "b", "c"] }
        #expect(w.pick == "a")
        press(w, "j"); #expect(w.pick == "b")
        press(w, "G"); #expect(w.pick == "c")
        press(w, "j"); #expect(w.pick == "c")
        press(w, "k"); #expect(w.pick == "b")
        w.run(MachineListKeys.Action.clear)
        #expect(w.pick == nil && !MachineModeView.inspects(w))
        press(w, "j"); #expect(w.pick == "a")
        press(w, "l"); #expect(w.view == .tickets)
        press(w, "h"); #expect(w.view == .backlog)
        press(w, "F"); #expect(w.view == .floor)
        stop(c)
    }

    @Test func runningWalksWhatRunsLongestFirstAndOpensItsLog() async throws {
        func ticket(_ id: String, _ title: String, since: String?) throws -> MachineTicket {
            let start = since.map { #","runningSince":"\#($0)""# } ?? ""
            return try JSONDecoder().decode(MachineTicket.self, from: Data(#"{"id":"\#(id)","title":"\#(title)","state":"implementing","column":"Build","route":"feature","running":true,"waitingOnYou":false,"updatedAt":"x"\#(start)}"#.utf8))
        }
        let (c, w) = await up(running: [try ticket("new", "Newer", since: "2026-12-01T10:30:00.000Z"), try ticket("old", "Older", since: "2026-12-01T09:00:00.000Z"), try ticket("none", "Unknown start", since: nil)])
        press(w, "U")
        #expect(w.view == .running && w.runningCount == 3)
        #expect(w.rows == ["old", "new", "none"] && w.pick == "old" && MachineModeView.inspects(w))
        press(w, "j"); #expect(w.runningPick?.title == "Newer")
        w.run(MachineListKeys.Action.open)
        #expect(w.sheet == .log(task: "new", title: "Newer"))
        w.sheet = nil
        press(w, "L"); #expect(w.sheet == .log(task: "new", title: "Newer"))
        w.query = "unknown"
        #expect(w.rows == ["none"])
        w.view = .floor
        #expect(w.rows.isEmpty && w.pick == nil && w.listFacts.opens == nil)
        stop(c)
    }

    @Test func theFormSaysWhatItLacks() {
        var f = MachineJobForm(kind: .designSpec)
        #expect(f.missing == "Pick a repository")
        f.repo = OpsRepo("acme/app")
        #expect(f.missing == "Figma link is empty")
        f.text = "https://evil.example/figma.com"
        #expect(f.missing == "That isn't a Figma link")
        f.text = " https://www.figma.com/design/x "
        #expect(f.missing == nil && f.input == ["link": "https://www.figma.com/design/x"])
        #expect(MachineJobForm(kind: .statusReport).missing == nil && MachineJobForm(kind: .statusReport).input.isEmpty)
        #expect(MachineEditSheet.off("a", original: "a", unchanged: "same") == "same" && MachineEditSheet.off(" ", original: "a", unchanged: "same") == "There is no text")
        #expect(ConfigProposeSheet.candidates("[1]") == nil && ConfigProposeSheet.candidates(#"{"plan":[]}"#) != nil)
    }

    @Test func theFootAndTheCardSayHowItStands() {
        let now = Date(timeIntervalSince1970: 10_000)
        #expect(MachineOpsFoot.words(.live) == "Harness · live")
        #expect(MachineOpsFoot.words(.down("x")) == "Harness · not reachable")
        #expect(MachineAwayCard.line("It isn't running", readAt: now - 7200, now: now) == "It isn't running. What shows was read 2 h ago.")
    }
}

/// The window's keys, with a real window: it needs the screen, so it runs apart from the rest.
@MainActor
@Suite(.tags(.ui))
struct MachineWindowKeysTests {
    /// Real key events, in a window: what destroys takes y, ↩ answers nothing, and a letter typed in a field does nothing.
    @Test func theKeysAreHeardInAWindow() async throws {
        let rig = MachineWindowTests()
        let (c, w) = await rig.up()
        w.view = .backlog
        await eventually("read") { w.item != nil }
        let window = KeyWindow(MachineModeView(window: w), width: 900, height: 600)
        defer { window.close() }
        await window.settle { w.desk.hears && window.window.firstResponder is KeyCatcherView }
        rig.machine.answer("POST /backlog/b1/bump", 200, "{}")
        rig.machine.answer("POST /backlog/b1/decline", 200, "{}")
        await window.press("b")
        await eventually("bumped") { rig.machine.count("POST /backlog/b1/bump") == 1 && w.ops.busy.isEmpty }
        await window.press("d")
        await eventually("asked") { w.desk.prompt != nil }
        await window.press("enter")
        await window.rest()
        #expect(w.desk.prompt != nil && rig.machine.count("POST /backlog/b1/decline") == 0)
        await window.press("n")
        await eventually("let go") { w.desk.prompt == nil }
        await window.press("d", "y")
        await eventually("declined") { rig.machine.count("POST /backlog/b1/decline") == 1 }
        rig.stop(c)
    }
}
