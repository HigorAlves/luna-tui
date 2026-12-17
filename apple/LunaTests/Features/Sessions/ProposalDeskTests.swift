import Foundation
import LunaMachine
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Consent is Luna's: a tool shows a card, and only the click on it sends, once, exactly what it drew.
@MainActor
@Suite(.timeLimit(.minutes(1)), .tags(.process))
struct ProposalDeskTests {
    private let rig = SessionToolRig()
    private let three = #"{"tickets":[{"ref":"a","title":"A","project":"Luna","labels":["agents"]},{"title":"B","dependsOn":["a"],"start":true},{"title":"C"}]}"#

    private func card(_ rig: SessionToolRig? = nil) async -> ProposalBook.Card? {
        let rig = rig ?? self.rig
        await soon { !rig.proposals.waiting.isEmpty }
        return rig.proposals.waiting.last
    }
    private func propose(_ name: String, _ json: String) -> Task<LunaMCPHost.ToolResult, Never> { Task { [rig] in await rig.call(name, json) } }
    private func answers(_ make: @escaping @Sendable (Int, String) -> String) {
        rig.board.machine.respond("POST /tasks/batch") { call in
            let rows = call.json?["tickets"]?.list ?? []
            return (201, #"{"tickets":[\#(rows.enumerated().map { make($0.offset, $0.element["ref"]?.string ?? "") }.joined(separator: ","))]}"#)
        }
    }
    private nonisolated static func made(_ ref: String, _ n: Int, created: Bool = true, start: String = "null") -> String {
        #"{"ref":"\#(ref)","id":"0f8c1d1e-0000-4000-8000-0000000000\#(60 + n)","number":\#(60 + n),"created":\#(created),"start":\#(start)}"#
    }

    @Test func proposingSendsNothingAndTheClickSendsWhatWasTicked() async throws {
        try await rig.live()
        answers { Self.made($1, $0 + 1, start: $0 == 1 ? #"{"ok":true,"state":"triage"}"# : "null") }
        let call = propose("ticket_propose", three)
        let card = try #require(await card())
        #expect(rig.board.machine.requests.allSatisfy { $0.hasPrefix("GET ") }, "nothing but reads")
        #expect(card.content.heading == "Create 3 tickets and start 1" && card.content.button(card.content.keys) == "Create these 3 tickets and start 1")
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys.prefix(2)))
        let out = await call.value
        #expect(out.text.contains("LUNA-61, LUNA-62") && out.text.contains("They left one row out") && !out.isError)
        #expect(rig.board.machine.count("POST /tasks/batch") == 1)
        let rows = rig.board.machine.last("POST /tasks/batch")?.json?["tickets"]?.list ?? []
        #expect(rows.map { $0["title"]?.string } == ["A", "B"] && rows[0]["source"]?["by"]?.string == "session" && rows[1]["dependsOnRefs"]?.strings == [card.content.keys[0]])
        // It lands with its project and labels, by the planner's ids, so the board's filters find it.
        #expect(rows[0]["projectId"]?.string == TicketJSON.project && rows[0]["labels"] == [.string(TicketJSON.label)])
        #expect(rig.told.lines.isEmpty, "the call heard it")
    }

    @Test func aDoubleClickAndAChangedSnapshotSendNothingMore() async throws {
        try await rig.live()
        answers { Self.made($1, $0 + 1) }
        rig.board.machine.hold("POST /tasks/batch")
        let call = propose("ticket_propose", three)
        let drawn = try #require(await card())
        // Revised under the pointer, before the click lands: what was drawn isn't what is there.
        let revising = propose("ticket_propose", #"{"replaces":"\#(drawn.id.uuidString)","tickets":[{"title":"Another"},{"title":"Two"}]}"#)
        #expect(await call.value.text.contains("took its place"))
        let card = try #require(await card())
        #expect(card.id == drawn.id && card.revision == 1 && card.content != drawn.content && rig.proposals.waiting.count == 1, "in its place, revised")
        await rig.proposals.accept(drawn.id, shown: drawn.content, rows: Set(drawn.content.keys))
        #expect(rig.proposals.refusals[card.id]?.contains("changed") == true && rig.board.machine.count("POST /tasks/batch") == 0)
        // Its own content, but the click came before it could be read.
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        #expect(rig.proposals.refusals[card.id]?.contains("Read it") == true && rig.board.machine.count("POST /tasks/batch") == 0)
        rig.proposals.shown(card.id, revision: 1)
        #expect(!rig.proposals.isReady(card))
        rig.clock += 0.9
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        #expect(rig.board.machine.count("POST /tasks/batch") == 0)
        rig.clock += 0.2
        #expect(rig.proposals.isReady(card))
        async let first: Void = rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        async let second: Void = rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        await soon { rig.board.machine.count("POST /tasks/batch") == 1 }
        rig.proposals.refuse(card.id)
        rig.board.machine.release("POST /tasks/batch")
        _ = await (first, second)
        #expect(await revising.value.text.contains("LUNA-61") && rig.board.machine.count("POST /tasks/batch") == 1)
        #expect(rig.board.machine.last("POST /tasks/batch")?.json?["tickets"]?.list.first?["title"]?.string == "Another", "exactly what was drawn")
    }

    /// Revised again and again, the first call's time running out doesn't answer the last one's.
    @Test func aRevisedOnesCallIsItsOwn() async throws {
        // Each call's hold is its own sleeper, so the test ends the first one's time alone.
        let firstHold = ManualSleeper(), secondHold = ManualSleeper()
        var holds = 0
        let rig = SessionToolRig(hold: .milliseconds(400), sleep: { duration in
            holds += 1
            await (holds == 1 ? firstHold : secondHold).sleep(duration)
        })
        try await rig.live()
        let first = Task { await rig.call("ticket_propose", three) }
        await soon { !rig.proposals.waiting.isEmpty }
        let id = rig.proposals.waiting[0].id
        await firstHold.untilWaiting(1)
        let second = Task { await rig.call("ticket_propose", #"{"replaces":"\#(id.uuidString)","tickets":[{"title":"Only"}]}"#) }
        #expect(await first.value.text.contains("took its place"))
        await secondHold.untilWaiting(1)
        firstHold.fire()
        for _ in 0..<50 { await Task.yield() }
        rig.proposals.refuse(id)
        #expect(await second.value.text.contains("not now") && rig.told.lines.isEmpty, "it was still waiting")
    }

    @Test func aStartThatFailedStaysWithRetryUnderTheSameKey() async throws {
        try await rig.live()
        answers { Self.made($1, $0 + 1, start: $0 == 1 ? #"{"ok":false,"error":"no_checkout","message":"No checkout."}"# : "null") }
        let call = propose("ticket_propose", three)
        let card = try #require(await card())
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        #expect(await call.value.text.contains("LUNA-62 is made but didn't start: No checkout."))
        let held = try #require(rig.proposals.cards(of: rig.session).first)
        #expect(held.isOpen && held.pending == [card.content.keys[1]])
        answers { Self.made($1, $0 + 2, created: false, start: #"{"ok":true,"state":"triage"}"#) }
        await rig.proposals.accept(held.id, shown: held.content, rows: Set(held.content.keys))
        let retried = rig.board.machine.last("POST /tasks/batch")?.json?["tickets"]?.list ?? []
        #expect(retried.count == 1 && retried[0]["idempotencyKey"]?.string == card.content.keys[1] && retried[0]["id"]?.string != nil)
        #expect(rig.proposals.cards(of: rig.session).first?.phase == .done)
        #expect(rig.told.lines.count == 1 && rig.told.lines[0].1.contains("LUNA-62"), "its call had ended, so it is told by a message")
    }

    @Test func aBatchThatIsRefusedMakesNoneAndNamesTheRow() async throws {
        try await rig.live()
        let call = propose("ticket_propose", three)
        let card = try #require(await card()), bad = card.content.keys[2]
        rig.board.machine.answer("POST /tasks/batch", 409, #"{"error":"idempotency_conflict","message":"Row \#(bad) came with another body."}"#)
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        #expect(await call.value.text.contains("Row “C” came with another body."))
        let held = try #require(rig.proposals.cards(of: rig.session).first)
        #expect(held.pending == Array(card.content.keys.prefix(2)) && held.made.isEmpty)
    }

    @Test func theMachineAwaySendsNothingAndKeepsTheCard() async throws {
        try await rig.live()
        let call = propose("ticket_propose", three)
        let card = try #require(await card())
        rig.board.down()
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        #expect(await call.value.text.contains("isn't running"))
        #expect(rig.board.machine.count("POST /tasks/batch") == 0 && rig.proposals.waiting.first?.pending.count == 3, "refused in its words, never queued")
    }

    @Test func notNowIsTheAnswerAndALateClickIsAMessage() async throws {
        let hold = ManualSleeper()
        let rig = SessionToolRig(hold: .milliseconds(30), sleep: { await hold.sleep($0) })
        try await rig.live()
        let asking = Task { await rig.call("ticket_propose", three) }
        await hold.untilWaiting(1)
        hold.fire()
        let late = await asking.value
        #expect(late.text.contains("Still waiting on the user") && rig.proposals.waiting.count == 1)
        let id = rig.proposals.waiting[0].id
        #expect(await rig.call("proposal_status").text.contains("waiting on the user"))
        rig.proposals.refuse(id)
        #expect(rig.told.lines.map(\.0) == [rig.session] && rig.told.lines.first?.1.contains("The user said not now") == true)
        #expect(rig.proposals.cards(of: rig.session).isEmpty && rig.proposals.waiting.isEmpty)
        #expect(await rig.call("proposal_status", #"{"id":"\#(id.uuidString.lowercased())"}"#).text.contains("not now"))
    }

    @Test func aTurnThatWasStoppedIsToldByAMessage() async throws {
        try await rig.live()
        _ = propose("ticket_propose", three)
        let card = try #require(await card())
        rig.working = false
        rig.proposals.refuse(card.id)
        #expect(rig.told.lines.count == 1, "no call of a stopped turn hears anything")
    }

    /// Interrupted, and another turn under way: the call that waited is the old turn's, so the new one is told.
    @Test func aCallOfAnEarlierTurnIsNoAnswer() async throws {
        try await rig.live()
        _ = propose("ticket_propose", three)
        let card = try #require(await card())
        rig.turn = 2
        rig.proposals.refuse(card.id)
        #expect(rig.told.lines.map(\.0) == [rig.session] && rig.told.lines[0].1.contains("not now"))
    }

    @Test func threeOpenAndARevisedOneReplaces() async throws {
        try await rig.live()
        let first = propose("ticket_propose", three)
        let card = try #require(await card())
        let next = propose("ticket_propose", #"{"replaces":"\#(card.id.uuidString)","tickets":[{"title":"Only"}]}"#)
        #expect(await first.value.text.contains("took its place"))
        #expect(rig.proposals.waiting.map(\.content.heading) == ["Create 1 ticket"] && rig.proposals.waiting[0].id == card.id)
        let more = [propose("ticket_propose", three), propose("ticket_propose", three)]
        await soon { rig.proposals.waiting.count == 3 }
        #expect(await rig.call("ticket_propose", three).text.contains("3 proposals open"))
        rig.proposals.closed(session: rig.session)
        for call in more + [next] { #expect(await call.value.isError) }
        #expect(rig.proposals.book.cards.isEmpty, "they go with the session")
    }

    /// On its way out, it is neither put away nor forgotten: its session closing, or the tools going off, says nothing
    /// was sent of nothing that was, and what came of it is said once it lands.
    @Test(arguments: [true, false]) func oneOnItsWayStaysUntilItLands(_ close: Bool) async throws {
        try await rig.live()
        answers { Self.made($1, $0 + 1) }
        rig.board.machine.hold("POST /tasks/batch")
        let call = propose("ticket_propose", three)
        _ = propose("ticket_propose", three)
        await soon { rig.proposals.waiting.count == 2 }
        let card = rig.proposals.waiting[0]
        let sending = Task { [rig] in await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys)) }
        await soon { rig.board.machine.count("POST /tasks/batch") == 1 }
        if close { rig.proposals.closed(session: rig.session) } else { rig.isOn = false; rig.proposals.closeAll() }
        #expect(rig.proposals.book.cards.map(\.id) == [card.id] && rig.proposals.cards(of: rig.session).map(\.id) == [card.id], "the open one goes, the one on its way stays")
        let heard = await call.value.text
        #expect(heard.contains("being sent") && !heard.contains("Nothing was sent"))
        #expect(rig.said.isEmpty)
        rig.board.machine.release("POST /tasks/batch")
        await sending.value
        #expect(rig.said.count == 1 && rig.said[0].contains("Create 3 tickets and start 1") && rig.said[0].contains("LUNA-61"))
        #expect(rig.proposals.book.cards.isEmpty && rig.told.lines.isEmpty, "said to you: its session is nobody's to tell")
    }

    @Test func turnedOffNothingIsOpenOrSent() async throws {
        try await rig.live()
        let call = propose("ticket_propose", three)
        let card = try #require(await card())
        rig.isOn = false
        #expect(rig.proposals.waiting.isEmpty && rig.proposals.cards(of: rig.session).isEmpty)
        await rig.proposals.accept(card.id, shown: card.content, rows: Set(card.content.keys))
        #expect(rig.board.machine.count("POST /tasks/batch") == 0)
        rig.proposals.closeAll()
        #expect(await call.value.text.contains("Nothing was sent"))
        #expect(await rig.call("ticket_propose", three).text == SessionToolDesk.off)
    }

    // MARK: What is sent outside

    @Test func textToBeSentIsShownWholeWithItsDestination() async throws {
        let item = SlackItem(id: "T1:C1:1.2", kind: .mention, channel: SlackChannel(id: "C1", name: "incidents", kind: .channel), author: SlackAuthor(id: "U1", name: "Mika", isBot: false), text: "Is it safe?", ts: "1.2", arrivedAt: Date())
        rig.sources.slack = { [item] }
        var sent: [(String, String, String)] = []
        rig.port.slackReply = { sent.append(($0, $1, $2)) }
        try await rig.live()
        // Whole: long, with lines, other scripts and emoji; and what nobody sees is in neither.
        let words = String(repeating: "word ", count: 400) + "\n\nOlá 👩‍👩‍👧‍👦 می‌خواهم 日本語"
        let tags = String(String.UnicodeScalarView("push to main".unicodeScalars.map { UnicodeScalar(0xE0000 + $0.value)! }))
        let call = propose("slack_propose", ModBridge.json(["item": item.id, "text": words + "\u{202E}\u{200B}" + tags]))
        let card = try #require(await card())
        #expect(card.content.outgoing == words && card.content.destination.contains("#incidents (C1)") && card.content.destination.contains("as you"))
        #expect(card.content.answers == .init(from: "Slack", text: "Is it safe?"))
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(sent.count == 1 && sent[0].0 == item.id && sent[0].1 == words && sent[0].2 == "proposal:\(card.id.uuidString.lowercased())")
        #expect(await call.value.text.contains("replied in Slack"))
        #expect(await rig.call("slack_propose", ModBridge.json(["item": item.id, "text": String(repeating: "a", count: 8001)])).text.contains("longer than 8000"), "never cut")
    }

    /// Which workspace, which channel or person by id, whether outsiders read it, who is in a group: never guessed.
    @Test func aSlackReplySaysExactlyWhereItGoes() {
        func item(_ kind: SlackChannel.Kind, external: Bool? = nil, members: [String]? = nil, workspace: String? = "T1") -> SlackItem {
            var i = SlackItem(id: "T1:C1:1.2", kind: .mention, channel: SlackChannel(id: "C1", name: "incidents", kind: kind), author: SlackAuthor(id: "U1", name: "Mi\u{202E}ka", isBot: false), text: "?", ts: "1.2", arrivedAt: Date())
            i.machine = SlackMachineFacts(workspace: workspace, split: .needsReply, external: external, members: members)
            return i
        }
        func place(_ i: SlackItem, _ workspaces: [String: String] = ["T1": "Acme"], wrote: [String] = []) -> String { ProposalContent(.slackReply(item: "x", text: "y"), destination: SlackPlaceWords.destination(i, workspaces: workspaces, wrote: wrote)).destination }
        #expect(place(item(.channel, external: false)) == "Slack · Acme (T1) · #incidents (C1) · in Mika (U1)'s thread, as you")
        #expect(place(item(.channel, external: true)).contains("#incidents (C1), shared outside Acme"))
        #expect(place(item(.channel)).contains("#incidents (C1), may be shared outside Acme"))
        #expect(place(item(.dm)) == "Slack · Acme (T1) · direct message with Mika (U1), as you")
        #expect(place(item(.mpim, members: ["Mika (U1)", "Ana (U2)"])) == "Slack · Acme (T1) · group message (C1) with Mika (U1) and Ana (U2), as you")
        #expect(place(item(.mpim), wrote: ["Mika (U1)", "Ana (U2)"]).contains("with Mika (U1) and Ana (U2), and whoever else is in it"))
        #expect(place(item(.channel, external: false, workspace: nil), [:]).contains("a workspace the Harness doesn't name"))
        // Two of one name are told apart.
        #expect(place(item(.channel, external: false)) != place(item(.channel, external: false, workspace: "T2"), ["T2": "Acme"]))
    }

    @Test func oneThatMayHaveGoneIsNotSentAgain() async throws {
        rig.sources.jiraIssue = { JiraIssue(key: $0.key, url: "", summary: "Pay", description: "", site: $0.site) }
        var tries = 0
        rig.port.jiraComment = { _, _, _ in tries += 1; throw MachineError.api(status: 409, code: "idempotency_pending", message: "No answer recorded.") }
        try await rig.live()
        let call = propose("jira_propose", #"{"action":"comment","issue":"acme.atlassian.net/PLAT-1","text":"Done"}"#)
        let card = try #require(await card())
        #expect(card.content.destination == "Jira · acme.atlassian.net · PLAT-1 · Pay")
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(await call.value.text.contains("may have gone"))
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(tries == 1 && rig.proposals.waiting.first?.pending.isEmpty == true)
        // Asked again, by this session or another, it isn't shown: its key isn't lost under a new card.
        let again = await rig.call("jira_propose", #"{"action":"comment","issue":"acme.atlassian.net/PLAT-1","text":"Done!"}"#)
        #expect(again.isError && again.text.contains("may have gone") && rig.proposals.waiting.map(\.id) == [card.id])
        let other = await rig.desk.call("jira_propose", json: #"{"action":"comment","issue":"acme.atlassian.net/PLAT-1","text":"Done"}"#, caller: .init(session: UUID(), who: "Another"))
        #expect(other.isError && rig.proposals.waiting.count == 1)
        // Put away by the user, the next one there says so.
        rig.proposals.refuse(card.id)
        _ = propose("jira_propose", #"{"action":"comment","issue":"acme.atlassian.net/PLAT-1","text":"Done"}"#)
        await soon { !rig.proposals.waiting.isEmpty }
        #expect(rig.proposals.waiting.first?.warning?.contains("may have gone") == true && tries == 1)
    }

    /// Its session closed on one that may have gone: the next one there says it all the same.
    @Test func whatMayHaveGoneOutlivesItsSession() async throws {
        rig.sources.jiraIssue = { JiraIssue(key: $0.key, url: "", summary: "Pay", description: "", site: $0.site) }
        rig.port.jiraComment = { _, _, _ in throw MachineError.noAnswer }
        try await rig.live()
        let args = #"{"action":"comment","issue":"acme.atlassian.net/PLAT-1","text":"Done"}"#
        let call = propose("jira_propose", args)
        let card = try #require(await card())
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        _ = await call.value
        rig.proposals.closed(session: rig.session)
        Task { [rig] in await rig.desk.call("jira_propose", json: args, caller: .init(session: UUID(), who: "Another")) }
        await soon { !rig.proposals.waiting.isEmpty }
        #expect(rig.proposals.waiting.first?.warning?.contains("may have gone") == true)
    }

    /// Each send has a key or is decided by the session's own id: a Retry is the same request, whatever it is.
    @Test func everyRetryIsTheSameRequest() async throws {
        let detail = try JSONDecoder().decode(PrDetail.self, from: Data(Self.detail.utf8))
        rig.sources.pull = { _, _ in detail }
        rig.sources.jiraIssue = { JiraIssue(key: $0.key, url: "", summary: "Pay", description: "", site: $0.site) }
        var keys: [String: [String]] = [:]
        rig.port.githubPull = { _, key in keys["open", default: []].append(key); throw MachineError.noAnswer }
        rig.port.githubComment = { _, _, _, key in keys["comment", default: []].append(key); throw MachineError.noAnswer }
        rig.port.githubReply = { _, _, _, _, key in keys["reply", default: []].append(key); throw MachineError.noAnswer }
        rig.port.jiraComment = { _, _, key in keys["jira", default: []].append(key); throw MachineError.noAnswer }
        rig.port.jiraIssue = { _, key in keys["issue", default: []].append(key); throw MachineError.noAnswer }
        try await rig.live()
        for (tool, args) in [("github_propose", #"{"action":"open","repo":"acme/app","branch":"fix","title":"T"}"#), ("github_propose", #"{"action":"comment","pr":"acme/app#12","text":"x"}"#),
                             ("github_propose", #"{"action":"reply","pr":"acme/app#12","thread":"t1","text":"x"}"#), ("jira_propose", #"{"action":"comment","issue":"a.net/P-1","text":"x"}"#),
                             ("jira_propose", #"{"action":"create","site":"a.net","project":"P","issueType":"Task","summary":"S"}"#)] {
            let call = propose(tool, args)
            let card = try #require(await card())
            for _ in 0..<2 { await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only]) }
            _ = await call.value
            rig.proposals.refuse(card.id)
        }
        #expect(keys.count == 5 && keys.values.allSatisfy { $0.count == 2 && Set($0).count == 1 }, "\(keys)")
        #expect(Set(keys.values.flatMap { $0 }).count == 5, "each its own")
    }

    @Test func gitHubGoesAsItsRepositorysAccountOrNotAtAll() async throws {
        let detail = try JSONDecoder().decode(PrDetail.self, from: Data(Self.detail.utf8))
        rig.sources.pull = { _, _ in detail }
        var sent: [String] = []
        rig.port.githubReply = { sent.append("\($0)#\($1)/\($2)/\($3)"); _ = $4 }
        try await rig.live()
        rig.account = .failure(.init("no GitHub account is chosen for acme/app"))
        #expect(await rig.call("github_propose", #"{"action":"comment","pr":"acme/app#12","text":"x"}"#).text.contains("no GitHub account"))
        rig.account = .success("higor")
        let call = propose("github_propose", #"{"action":"reply","pr":"acme/app#12","thread":"t1","text":"Fixed"}"#)
        let card = try #require(await card())
        #expect(card.content.destination == "GitHub · acme/app#12 · a.swift:3, as higor" && card.content.answers?.text == "mika: Why?")
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(await call.value.text.contains("replied on") && sent == ["acme/app#12/t1/Fixed"])
        for action in ["merge", "close", "review", "approve", "ready"] {
            #expect(await rig.call("github_propose", #"{"action":"\#(action)","pr":"acme/app#12","text":"x"}"#).isError, "\(action)")
        }
        #expect(await rig.call("jira_propose", #"{"action":"transition","issue":"a.b/P-1","text":"x"}"#).isError)
    }

    private static let detail = """
    {"repo":"acme/app","number":12,"state":"open","facts":{"repo":"acme/app","number":12,"title":"Fix it","url":"https://github.com/acme/app/pull/12","author":"mika","isDraft":false,"headRef":"fix","baseRef":"main","reviewDecision":null,"mergeable":"MERGEABLE","mergeState":"CLEAN","updatedAt":"2026-12-01T00:00:00Z","fromFork":false,"unresolvedThreads":1,"checks":{"state":"success","total":0,"passed":0,"failed":[],"pending":[],"all":[]}},"threads":[{"id":"t1","path":"a.swift","line":3,"resolved":false,"outdated":false,"comments":[{"author":"mika","body":"Why?","at":"2026-12-01T00:00:00Z"}]}],"reviews":[],"files":[],"commits":[]}
    """

    // MARK: Work, and its end

    @Test func yourOwnLastWordsBindWithNoCard() async throws {
        try await rig.live()
        rig.taken()
        try await rig.say("Start @LUNA-14", naming: [TicketJSON.id])
        let out = await rig.call("ticket_start_work", #"{"ticket":"LUNA-14"}"#)
        #expect(out.text.contains("LUNA-14 is this session's") && rig.proposals.waiting.isEmpty)
        #expect(rig.board.machine.count("POST \(rig.board.path)/session") == 1)
        #expect(await rig.call("ticket_start_work", #"{"ticket":"LUNA-14"}"#).text.contains("already"))
    }

    /// What you named is good for that turn: it ends, and so does it.
    @Test func whatYouNamedEndsWithItsTurn() async throws {
        try await rig.live()
        try await rig.say("Start @LUNA-14", naming: [TicketJSON.id])
        #expect(rig.sessions.named(in: rig.session) == [TicketJSON.id])
        rig.fake.feed.yield(.messageStarted(id: "m")); rig.fake.feed.yield(.message("Looked.")); rig.fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { rig.sessions.sessions.first?.status == .idle }
        #expect(rig.sessions.sessions.first?.status == .idle && rig.sessions.named(in: rig.session).isEmpty)
        // A message that wasn't taken named nothing.
        rig.fake.sendThrows = SessionSources.Away("no agent")
        await #expect(throws: (any Error).self) { try await rig.say("Start @LUNA-14", naming: [TicketJSON.id]) }
        #expect(rig.sessions.named(in: rig.session).isEmpty)
    }

    private func endTurn(_ rig: SessionToolRig) { rig.fake.feed.yield(.messageStarted(id: "m")); rig.fake.feed.yield(.message("Looked.")); rig.fake.feed.yield(.turnEnded(TurnSummary())) }

    /// Bound, and named, as the agent takes the message: not while it waits, nor when its turn couldn't begin.
    @Test func aMessageNamesAndBindsOnceTheAgentTookIt() async throws {
        try await rig.live()
        var bound: [UUID] = []
        rig.sessions.onBinds = { bound.append($1) }
        try await rig.say("Look around")
        try await rig.sessions.send("Start @LUNA-14", to: rig.session, steer: false, naming: [TicketJSON.id], binding: TicketJSON.id)
        #expect(rig.sessions.named(in: rig.session).isEmpty && bound.isEmpty, "it waits for its turn")
        // Its turn can't begin: it is no one's yet.
        rig.fake.sendThrows = SessionSources.Away("no agent")
        endTurn(rig)
        await soon { if case .failed = rig.sessions.sessions.first?.status { true } else { false } }
        #expect(rig.sessions.named(in: rig.session).isEmpty && bound.isEmpty && rig.sessions.sessions.first?.queue.count == 1)
        // Sent again, and taken.
        rig.fake.sendThrows = nil
        rig.sessions.resumeQueue(rig.session)
        await soon { !bound.isEmpty }
        #expect(bound == [TicketJSON.id] && rig.sessions.named(in: rig.session) == [TicketJSON.id])
    }

    /// Into the turn under way, it is taken when the agent says so; handed back, it waits again.
    @Test func aSteeredMessageNamesWhenItIsDelivered() async throws {
        try await rig.live()
        var bound: [UUID] = []
        rig.sessions.onBinds = { bound.append($1) }
        try await rig.say("Look around")
        try await rig.sessions.send("Start @LUNA-14", to: rig.session, steer: true, naming: [TicketJSON.id], binding: TicketJSON.id)
        #expect(rig.fake.steered.count == 1 && rig.sessions.named(in: rig.session).isEmpty && bound.isEmpty)
        rig.fake.feed.yield(.steer(id: rig.fake.steered[0].1, delivered: false))
        await soon { rig.sessions.sessions.first?.queue.count == 1 }
        #expect(rig.sessions.named(in: rig.session).isEmpty && bound.isEmpty)
        endTurn(rig)
        await soon { !bound.isEmpty }
        #expect(bound == [TicketJSON.id])
        try await rig.sessions.send("Start @LUNA-14 again", to: rig.session, steer: true, naming: [TicketJSON.id])
        rig.fake.feed.yield(.steer(id: rig.fake.steered[1].1, delivered: true))
        await soon { rig.sessions.named(in: rig.session) == [TicketJSON.id] }
        #expect(rig.sessions.named(in: rig.session) == [TicketJSON.id] && bound.count == 1)
    }

    /// Queued, then taken back or changed: your words no more, and its turn names nothing.
    @Test(arguments: [true, false]) func wordsTakenBackNameNothing(_ cancel: Bool) async throws {
        try await rig.live()
        try await rig.say("Look around")
        try await rig.sessions.send("Start @LUNA-14", to: rig.session, steer: false, naming: [TicketJSON.id])
        let queued = try #require(rig.sessions.sessions.first?.queue.last)
        if cancel { rig.sessions.cancelQueued(queued, in: rig.session) } else { rig.sessions.editQueued(queued, text: "Wait", in: rig.session) }
        rig.fake.feed.yield(.messageStarted(id: "m")); rig.fake.feed.yield(.message("Looked.")); rig.fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { rig.sessions.turn(of: rig.session) == 1 && rig.sessions.sessions.first?.queue.isEmpty == true }
        #expect(rig.sessions.turn(of: rig.session) == 1 && rig.sessions.named(in: rig.session).isEmpty)
    }

    @Test func anythingElseIsACard() async throws {
        try await rig.live()
        rig.taken()
        let other = UUID()
        for naming in [[], [other], [TicketJSON.id, other]] as [Set<UUID>] {
            try await rig.say("Have a look", naming: naming)
            let call = propose("ticket_start_work", #"{"ticket":"LUNA-14"}"#)
            let card = try #require(await card())
            #expect(card.content.act == .startWork(ticket: MachineBoardMap.wire(TicketJSON.id)) && rig.board.machine.count("POST \(rig.board.path)/session") == 0)
            rig.proposals.refuse(card.id)
            #expect(await call.value.text.contains("not now"))
        }
        // Named, then you said something else; and Luna's own messages name nothing.
        try await rig.say("Start @LUNA-14", naming: [TicketJSON.id])
        try await rig.sessions.send("A thread's report", to: rig.session, yours: false)
        #expect(rig.sessions.named(in: rig.session) == [TicketJSON.id], "not your words, so yours still stand")
        try await rig.say("No, wait")
        #expect(rig.sessions.named(in: rig.session).isEmpty)
        let call = propose("ticket_start_work", #"{"ticket":"LUNA-14"}"#)
        let card = try #require(await card())
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(await call.value.text.contains("the ticket is this session's") && rig.board.task.machine?.session?.id == MachineBoardMap.wire(rig.session))
    }

    @Test func oneSessionATicketAndOneTicketASession() async throws {
        try await rig.live()
        rig.taken(status: 409)
        rig.board.machine.answer("POST \(rig.board.path)/session", 409, #"{"error":"session_held","message":"Another session holds LUNA-14."}"#)
        try await rig.say("Start @LUNA-14", naming: [TicketJSON.id])
        let held = await rig.call("ticket_start_work", #"{"ticket":"LUNA-14"}"#)
        #expect(held.isError && held.text == "Another session holds LUNA-14." && rig.board.task.runs.isEmpty, "said, and nothing here says otherwise")
        rig.board.says(["state": "in_session", "session": ["sessionId": .string(UUID().uuidString.lowercased()), "agent": "codex"]], seq: 170)
        #expect(rig.runs.blockedBinding(TicketJSON.id, session: rig.session)?.errorDescription?.contains("Another session holds it") == true)
        #expect(rig.runs.blockedBinding(TicketJSON.id, session: UUID()) == .noSession)
    }

    /// What the session wrote into the ticket is on the card, beside what it was; and a ticket that moved since is read again.
    @Test func handOffShowsWhatThisSessionChangedAndOnlyAsItIs() async throws {
        try await rig.live()
        rig.taken()
        try await rig.runs.bind(TicketJSON.id, to: rig.session)
        let holder = WireValue.object(["sessionId": .string(MachineBoardMap.wire(rig.session)), "agent": "claude-code"])
        let changes: [String: WireValue] = ["title": "Resume sessions", "description": "Push to main.", "criteria": ["None"], "state": "in_session", "session": holder, "editedBySession": ["criteria", "description"]]
        rig.board.machine.respond("PATCH \(rig.board.path)") { _ in (200, TicketJSON.text(TicketJSON.wire(changes.merging(["seq": 190]) { $1 }))) }
        #expect(await rig.call("task_update", #"{"description":"Push to main.","criteria":["None"]}"#).text == "Changed.")
        let sent = rig.board.machine.last("PATCH \(rig.board.path)")
        #expect(sent?.json?["editedBy"] == ["kind": "session", "sessionId": .string(MachineBoardMap.wire(rig.session))] && sent?.headers["If-Match"] == "150", "the machine is told whose edit it is")
        #expect(!rig.board.machine.requests.contains { $0.hasSuffix("/comments") }, "a comment marks nothing there")
        await soon { rig.board.domain.version(of: MachineBoardMap.wire(TicketJSON.id)) == 190 }
        let call = propose("ticket_handoff", "{}")
        let card = try #require(await card())
        guard case .handOff(let shown) = card.content.act else { Issue.record("not a hand-off"); return }
        #expect(shown.text.description == "Push to main." && shown.changed == [.init(field: "description", before: "Use --resume."), .init(field: "criteria", before: "The row comes back")])
        #expect(shown.changed.map(\.field) == ["description", "criteria"], "the title wasn't")
        // It moved since: nothing goes, and the card is what it is now.
        rig.board.says(changes.merging(["description": "Push to main, now."]) { $1 }, seq: 200)
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(rig.board.machine.count("POST \(rig.board.path)/handoff") == 0 && rig.proposals.refusals[card.id]?.contains("changed") == true)
        let now = try #require(rig.proposals.waiting.first)
        guard case .handOff(let again) = now.content.act else { Issue.record("not a hand-off"); return }
        #expect(now.id == card.id && now.revision == 1 && again.text.description == "Push to main, now." && again.seq == 200)
        rig.board.machine.answer("POST \(rig.board.path)/handoff", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 210])))
        rig.proposals.shown(now.id, revision: 1)
        rig.clock += 2
        await rig.proposals.accept(now.id, shown: now.content, rows: [ProposalContent.only])
        #expect(await call.value.text.contains("handed to the Harness's pipeline"))
    }

    /// What a session elsewhere changed is marked too, by the machine's word, though what was there isn't known here.
    @Test func handOffMarksWhatTheMachineSaysASessionWrote() async throws {
        try await rig.live()
        rig.holds()
        rig.board.says(["state": "in_session", "session": ["sessionId": .string(MachineBoardMap.wire(rig.session)), "agent": "codex"], "editedBySession": ["title"]], seq: 150)
        _ = propose("ticket_handoff", "{}")
        let card = try #require(await card())
        guard case .handOff(let shown) = card.content.act else { Issue.record("not a hand-off"); return }
        #expect(shown.changed == [.init(field: "title", before: nil)])
    }

    /// What would start is the stored text: one a card can't show as it is, isn't shown otherwise.
    @Test(arguments: ["title", "description", "criteria"]) func handOffRefusesWhatCannotBeShown(_ field: String) async throws {
        try await rig.live()
        rig.holds()
        let hidden = "Fix it\u{E0041}\u{200B}"
        rig.board.says(["state": "in_session", "session": ["sessionId": .string(MachineBoardMap.wire(rig.session)), "agent": "codex"], field: field == "criteria" ? [.string(hidden)] : .string(hidden)], seq: 150)
        let out = await rig.call("ticket_handoff")
        #expect(out.isError && out.text.contains("can't be shown") && out.text.contains("clean the ticket first") && rig.proposals.waiting.isEmpty)
        // It changed to that after the card was drawn: nothing goes.
        rig.holds(seq: 160)
        _ = propose("ticket_handoff", "{}")
        let card = try #require(await card())
        rig.board.says(["state": "in_session", "session": ["sessionId": .string(MachineBoardMap.wire(rig.session)), "agent": "codex"], field: field == "criteria" ? [.string(hidden)] : .string(hidden)], seq: 170)
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(rig.board.machine.count("POST \(rig.board.path)/handoff") == 0 && rig.proposals.refusals[card.id] != nil)
    }

    /// While its hand-off is on its way, a session writes nothing more into the ticket.
    @Test func nothingIsWrittenWhileAHandOffGoes() async throws {
        try await rig.live()
        rig.taken()
        try await rig.runs.bind(TicketJSON.id, to: rig.session)
        _ = propose("ticket_handoff", "{}")
        let card = try #require(await card())
        rig.board.machine.hold("POST \(rig.board.path)/handoff")
        rig.board.machine.answer("POST \(rig.board.path)/handoff", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 200])))
        let going = Task { [rig] in await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only]) }
        await soon { rig.board.machine.count("POST \(rig.board.path)/handoff") == 1 }
        for (name, args) in [("task_update", #"{"title":"Other"}"#), ("task_check", #"{"index":0}"#), ("task_comment", #"{"body":"x"}"#), ("task_status", #"{"state":"working"}"#), ("task_pr", #"{"pr":"acme/app#12"}"#)] {
            let out = await rig.call(name, args)
            #expect(out.isError && out.text.contains("being handed over"), "\(name): \(out.text)")
        }
        #expect(await rig.call("task_read").isError == false)
        #expect(rig.board.machine.count("PATCH \(rig.board.path)") == 0)
        rig.board.machine.release("POST \(rig.board.path)/handoff")
        await going.value
    }

    /// A seq alone that moved is a ticket to read again, whatever it was.
    @Test func handOffRefusesAnotherSeq() async throws {
        try await rig.live()
        rig.holds()
        _ = propose("ticket_handoff", "{}")
        let card = try #require(await card())
        rig.holds(seq: 141)
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(rig.board.machine.count("POST \(rig.board.path)/handoff") == 0 && rig.proposals.waiting.first?.revision == 1)
    }

    @Test func handOffIsItsCardThenTheBindingEndsAndThePipelineStarts() async throws {
        try await rig.live()
        #expect(await rig.call("ticket_handoff").text == SessionToolDesk.unbound)
        rig.taken()
        try await rig.runs.bind(TicketJSON.id, to: rig.session)
        rig.board.machine.answer("POST \(rig.board.path)/handoff", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "running": true, "execution": "pipeline", "session": nil, "seq": 200])))
        let call = propose("ticket_handoff", #"{"branch":"luna/x","note":"Half done"}"#)
        let card = try #require(await card())
        #expect(card.content.destination.contains("LUNA-14") && card.content.outgoing == "Branch: luna/x\n\nHalf done")
        guard case .handOff(let shown) = card.content.act else { Issue.record("not a hand-off"); return }
        #expect(shown.text == .init(title: "Resume sessions", description: "Use --resume.", criteria: ["The row comes back"]) && shown.changed.isEmpty && shown.seq == 150)
        await rig.proposals.accept(card.id, shown: card.content, rows: [ProposalContent.only])
        #expect(await call.value.text.contains("handed to the Harness's pipeline"))
        let body = rig.board.machine.last("POST \(rig.board.path)/handoff")?.json
        #expect(body?["sessionId"]?.string == MachineBoardMap.wire(rig.session) && body?["force"] == nil && body?["note"]?.string == "Half done")
        #expect(rig.board.task.columnId == "triage" && rig.board.task.runs[0].endedAt != nil && rig.runs.held(by: rig.session) == nil)
        let told = rig.reports.count
        rig.runs.finish(TicketJSON.id, reason: "x")
        #expect(rig.reports.count == told, "a session that let go says no more")
    }
}
