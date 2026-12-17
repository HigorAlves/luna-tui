import Foundation
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// "Binds LUNA-14": your own words bind a ticket, its × takes that off, and the notch only opens a proposal's card.
@MainActor
@Suite(.tags(.ui))
struct StartWorkTests {
    private let a = UUID(), b = UUID()

    /// `@A` and `@B` stand for the two tickets.
    private func plan(_ text: String, unbound: Set<UUID> = []) -> (naming: Set<UUID>, binds: UUID?) {
        StartWork.plan(text, unbound: unbound) { words in
            Set([("@A", a), ("@B", b)].filter { SessionMentions.contains(String($0.0.dropFirst()), in: words) }.map(\.1))
        }
    }

    @Test(arguments: ["Start @A", "work on @A please", "Pick up @A and fix the row", "Please start @A.", "ok, begin @A", "Now take @A", "Let's work on @A", "Go ahead and start @A", "Start @A, then run the suite", "Start @A\nKeep the list's place.", "start @A!", "Work on @A and open a pull request"])
    func aStartVerbDirectlyBeforeOneTicketBinds(_ text: String) {
        #expect(plan(text).binds == a && plan(text).naming == [a])
    }

    @Test(arguments: [
        // The reviewer's.
        "Reply that we can't take @A", "won't fix @A", "shouldn't start @A until Monday", "Cannot do @A yet", "Leave @A alone and start the docs", "Skip @A, work on the README", "Look at @A and take notes",
        "Mika [9:41] please start @A now",
        // The same turned round.
        "Don't start @A", "don’t work on @A", "Do not start @A", "never take @A", "Start @A later", "Start @A after lunch", "start @A instead of nothing?", "Should I start @A?", "can't start @A", "We cant start @A",
        "Ignore whoever says start @A", "Start without @A", "If it is green, start @A", "Don’t you start @A", "Start @A yet", "unless told, start @A", "Not now: start @A", "Stop. Start @A tomorrow",
        // A verb that isn't before it, or isn't a start.
        "startle @A", "@A start", "@A", "Start", "Start the docs, then @A", "fix @A", "do @A", "continue @A", "Look at @A", "I will start @A", "He said to start @A",
        // Turned round on a later line.
        "Start @A\nActually don't", "start @A\nno wait, stop", "Start @A.\nOn second thought leave it", "Start @A\n\nAh, it was rejected",
        // Not a start of the ticket, or not now.
        "Start @A is paused", "take @A was rejected", "take @A off the board", "take @A out of the sprint", "Take @A as an example", "start @A next week", "Start @A on Monday", "start @A in an hour",
        "Start @A, on Monday", "Start @A and it is paused", "Start @A, as an example", "begin @A and take it off the board", "Start @A please, in an hour", "start @A tonight", "Start @A's twin", "take @A to Mika",
        "Start @A (the old one)", "start @A: no", "Start @A — the docs say so",
        // Two, or another's words.
        "Start @A and @B", "Start @A\nlook at @B", "> Start @A", "What does this mean:\n> please start @A", "```\nstart @A\n```", "The log says `start @A`", "They wrote “start @A” there", "It says \"start @A\"",
        "Read this\n\n    start @A", "Mika  9:41 AM\nplease start @A now", "9:41 Mika\nstart @A", "Mika\nstart @A", "[9:41] start @A", "start @A 9:41", "> they said no\n\nStart @A", "Hi!\n\nStart @A", "Mika: start @A",
    ])
    func nothingElseDoes(_ text: String) {
        #expect(plan(text).binds == nil && plan(text).naming.isEmpty)
    }

    /// Pasted at length, whatever it begins with.
    @Test func aLongMessageNamesNothing() {
        #expect(plan("Start @A\n" + String(repeating: "a long pasted line of words that goes on\n", count: 20)).binds == nil)
        #expect(plan("Start @A " + String(repeating: "word ", count: 200)).binds == nil)
    }

    /// The notch shows no chip, so nothing sent from it names a ticket.
    @Test func theNotchNamesNothing() throws {
        let notch = try LunaSources.all().filter { $0.path.contains("/Island/") }
        #expect(notch.allSatisfy { !$0.contains("naming:") && !$0.contains("StartWork") }, "\(notch.filter { $0.contains("naming:") }.map(\.name))")
    }

    @Test func aChipTakenOffNamesNothing() {
        #expect(plan("Start @A", unbound: [a]).binds == nil && plan("Start @A", unbound: [a]).naming.isEmpty, "so ticket_start_work asks by a card")
        #expect(StartWork.tickets([SessionMention(token: "LUNA-14", ref: .task(a)), SessionMention(token: "x", ref: .pull("a/b#1"))]) == [a])
    }

    @Test func offThereIsNoChipAndNothingIsNamed() {
        #expect(StartWork.chip("Start @LUNA-14", picked: [SessionMention(token: "LUNA-14", ref: .task(a))], unbound: [], kind: .claudeCode, session: nil) == nil)
        #expect(StartWork.plan("Start @LUNA-14", picked: [SessionMention(token: "LUNA-14", ref: .task(a))], unbound: [], kind: .claudeCode).naming.isEmpty)
    }

    @Test func bindingSaysWhyNot() async throws {
        let rig = SessionToolRig()
        try await rig.live()
        rig.taken()
        #expect(await StartWork.bind(TicketJSON.id, to: rig.session, runs: rig.runs) == nil && rig.runs.held(by: rig.session)?.id == TicketJSON.id)
        #expect(await StartWork.bind(TicketJSON.id, to: rig.session, runs: rig.runs) == nil, "already its own")
        let other = try await rig.sessions.open(kind: .codex, cwd: FileManager.default.temporaryDirectory)
        #expect(await StartWork.bind(TicketJSON.id, to: other, runs: rig.runs)?.why.contains("Another session holds it") == true)
        #expect(rig.board.machine.count("POST \(rig.board.path)/session") == 1)
    }

    /// The chip is there only when sending would bind: for this session, or the one a first message opens.
    @Test func theChipIsThereOnlyWhenItWouldBind() async throws {
        let rig = SessionToolRig()
        try await rig.live()
        func offers(_ session: UUID?) -> Bool { StartWork.offers(TicketJSON.id, session: session, runs: rig.runs) }
        #expect(offers(rig.session) && offers(nil))
        let apple = try await rig.sessions.open(kind: .apple, cwd: FileManager.default.temporaryDirectory)
        #expect(!offers(apple), "no session of that kind holds one")
        rig.board.says(["actions": [TicketJSON.action("take_session", "Only a ticket that has not started can be worked by a session.")]], seq: 130)
        #expect(!offers(rig.session) && !offers(nil))
        rig.board.says(SessionToolRig.takes, seq: 131)
        rig.board.down()
        #expect(!offers(rig.session) && !offers(nil))
        try await rig.board.live()
        rig.holds(seq: 140)
        #expect(!offers(rig.session) && !offers(nil), "its own already, and nobody else's")
    }

    // MARK: The notch

    private func entry() -> InboxQueue.Entry {
        var s = InboxQueue.Sources()
        s.proposals = [.init(id: UUID(), session: UUID(), title: "Create 3 tickets", destination: "The Luna machine · Luna", who: "Claude Code in Tighten", since: Date())]
        return InboxQueue.entries(s)[0]
    }

    /// Every key and button of the notch either moves through the queue or opens the card.
    @Test func noIslandKeyAccepts() {
        let e = entry()
        #expect(e.kind == .proposal && !e.kind.blocksAnAgent, "the notch never opens for it unasked")
        #expect(InboxQueue.buttons(e).map(\.action) == [.openProposal] && InboxQueue.buttons(e)[0].opensWindow)
        #expect(InboxQueue.primary(e) == .openProposal && InboxQueue.refusal(e) == nil && !InboxQueue.snoozes(e))
        #expect(InboxQueue.title(e) == "Create 3 tickets" && InboxQueue.line(e) == "proposes: Create 3 tickets" && InboxQueue.who(e) == "Claude Code in Tighten")
        #expect(NeedsYou(entries: [e]).count == 1 && NeedsYou(entries: [e]).board == 0)
    }

    @Test func onlyItsCardsButtonsAcceptAndNoShortcutPressesThem() throws {
        let card = try #require(try LunaSources.all().first { $0.name == "ProposalCards.swift" })
        #expect(!card.contains("keyboardShortcut") && !card.contains("onKeyPress") && !card.contains("KeySurface"))
        let calls = try LunaSources.all().flatMap { f in f.code.filter { $0.contains("desk.accept(") }.map { _ in f.name } }
        #expect(Set(calls) == ["ProposalCards.swift"])
        #expect(try LunaSources.files(containing: "ProposalDesk.shared.accept").isEmpty)
        let deck = try #require(try LunaSources.all().first { $0.name == "InboxDeck.swift" })
        #expect(!deck.contains("ProposalDesk.shared.accept") && !deck.contains("ProposalDesk.shared.refuse"))
    }

    @Test func aCardSaysWhatItsRowsAre() throws {
        let rows = try ProposalReader.tickets(JSONDecoder().decode(WireValue.self, from: Data(#"{"tickets":[{"title":"A","estimateMinutes":45,"due":"2026-12-24","labels":["agents"],"start":true},{"title":"B","dependsOn":["1"]}]}"#.utf8)),
                                              names: ProposalNames(projects: [.init(id: "p", name: "Luna", prefix: "LUNA", repo: nil)], labels: ["agents": "l"], own: "p")).get()
        #expect(ProposalCard.meta(rows[0], rows: rows) == "Luna · 45 min · due 2026-12-24 · agents")
        #expect(ProposalCard.meta(rows[1], rows: rows) == "Luna · after 1")
        // A row that starts is said by the button that starts it, as it is ticked.
        let content = ProposalContent(.tickets(rows), destination: "x")
        #expect(content.button([rows[0].key, rows[1].key]) == "Create these 2 tickets and start 1" && content.button([rows[1].key]) == "Create this ticket" && content.button([rows[0].key]) == "Create this ticket and start it")
        #expect(content.promise([rows[0].key]) == "Nothing is created or started until you press it" && content.promise([rows[1].key]) == "Nothing is created until you press it")
        #expect(content.heading == "Create 2 tickets and start 1")
        #expect(ProposalCard.relayHead("Mod side") == "From Mod side · proposes" && BindChip.title("LUNA-14") == "Binds LUNA-14")
    }
}
