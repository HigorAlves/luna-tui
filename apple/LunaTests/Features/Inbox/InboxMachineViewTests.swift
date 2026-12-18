import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The machine's Inbox as a window gives it: the registry's keys, each gate
/// by its prompt, the list walked, nothing sent while it is away.
@MainActor
@Suite(.serialized, .tags(.ui))
struct InboxMachineViewTests {
    static let ship = "0f8c1d1e-0000-4000-8000-000000000026"

    static func gate(_ id: String, _ number: Int, _ title: String, state: String, gate: String, confirm: String? = nil, reason: String? = nil) -> WireValue {
        TicketJSON.wire(["id": .string(id), "number": .int(number), "title": .string(title), "state": .string(state), "column": "Plan", "waitingOnYou": true,
                         "gate": ["id": .string(gate), "state": .string(state), "requested": ["question": "Approve?"]],
                         "actions": [TicketJSON.action("approve", reason, confirm: confirm), TicketJSON.action("request_changes"), TicketJSON.action("reject")]])
    }

    private struct Screen: View {
        let rig: MachineBoardRig
        let inbox: InboxMachine
        let router: KeyRouter
        let opened: (UUID) -> Void
        @State var tab = "tickets"
        @State var focused: String?
        @State var desk = KeyDesk()
        @State var verbs: TicketVerbs?
        var body: some View {
            let v = verbs
            InboxMachineView(board: rig.store.board, rows: InboxMachine.rows(asks: [], items: inbox.items ?? []), facts: Inbox.Facts(), tab: $tab, focused: $focused, desk: desk, verbs: v,
                             onOpen: opened, onOpenSession: { _ in }, onPrompt: { action, id in v.flatMap { v in v.ticket(id).flatMap { v.prompt(action, $0) } } },
                             inbox: inbox, store: rig.store)
                .keyRoot(router)
                .onAppear { verbs = TicketVerbs(source: rig.domain, store: { rig.store }) }
        }
    }

    private func screen(_ items: [WireValue]? = nil, reason: String? = nil,
                        _ body: (KeyWindow, MachineBoardRig, FakeInboxSource, KeyRouter, @escaping () -> [UUID]) async throws -> Void) async throws {
        let own = TicketJSON.id.uuidString.lowercased()
        let rig = MachineBoardRig(tickets: [Self.gate(own, 14, "Resume sessions", state: "awaiting_approval", gate: "g1", reason: reason),
                                            Self.gate(Self.ship, 26, "Cut 1.2", state: "awaiting_ship", gate: "g2", confirm: "This merges the pull request.")])
        try await rig.live()
        let inbox = InboxMachine(reads: { .init(tickets: true, github: true, slack: true) })
        let source = FakeInboxSource(items ?? [InboxJSON.item(InboxJSON.taskKey, actions: [TicketJSON.action("approve", reason)]),
                                               InboxJSON.item("task:" + Self.ship, task: Self.ship, title: "Cut 1.2", why: "choose ship", since: "2026-12-01T10:01:00.000Z", gate: "g2",
                                                              actions: [TicketJSON.action("approve", confirm: "This merges the pull request.")]), InboxJSON.pr])
        inbox.take(source)
        var opened: [UUID] = []
        let router = KeyRouter()
        router.tabReachesButtons = { false }
        let w = KeyWindow(Screen(rig: rig, inbox: inbox, router: router, opened: { opened.append($0) }), width: 1100, height: 700)
        await w.settle { router.front != nil }
        await w.rest(200)
        try await body(w, rig, source, router) { opened }
        w.close()
    }

    @Test func aAnswersTheGateInPlaceByItsPrompt() async throws {
        try await screen { w, rig, _, router, _ in
            rig.machine.answer("POST \(rig.path)/decision", 200, TicketJSON.text(TicketJSON.wire(["state": "implementing", "seq": 140])))
            await w.press("a")
            await w.settle { router.presenting?.prompt != nil }
            #expect(router.presenting?.prompt?.facts.contains { $0.value.contains("LUNA-14") } == true && rig.machine.count("POST \(rig.path)/decision") == 0)
            await w.press("y")
            await eventually("decided") { rig.machine.count("POST \(rig.path)/decision") == 1 }
            #expect(rig.machine.last("POST \(rig.path)/decision")?.json?["gate"]?.string == "g1")
        }
    }

    /// Approve all is y alone, says what merges, and ↩ answers nothing.
    @Test func approveAllIsYAlone() async throws {
        try await screen { w, _, _, router, _ in
            await w.press("A")
            await w.settle { router.presenting?.prompt != nil }
            let prompt = try #require(router.presenting?.prompt)
            #expect(prompt.accepts == .yOnly && prompt.question == "Approve all 2?" && prompt.facts.contains { $0.value == "This merges the pull request." })
            await w.press("enter")
            #expect(router.presenting?.prompt != nil)
            await w.press("esc")
            await w.settle { router.presenting == nil }
        }
    }

    @Test func theListIsWalkedTheSplitsToo() async throws {
        try await screen { w, _, source, router, opened in
            await w.press("j", "enter")
            await eventually("opened") { opened() == [UUID(uuidString: Self.ship)!] }
            await eventually("seen") { source.marks.contains { $0.1 == .seen } }
            // 1 is All, where the pull request comes first (the oldest); m marks it done.
            await w.press("1")
            await w.rest(150)
            await w.press("g", "g", "m")
            await eventually("done") { source.marks.contains { $0.0 == "pr:acme/app#7" && $0.1 == .done(true) } }
            await w.press("s")
            await w.settle { router.presenting?.prompt != nil }
            #expect(router.presenting?.prompt?.question.hasPrefix("Snooze") == true)
        }
    }

    @Test func anActionThatIsOffSaysTheMachinesReason() async throws {
        try await screen(reason: "Two people approve this one.") { w, rig, _, router, _ in
            let row = try #require(router.front?.table.rows.first { $0.reason == "Two people approve this one." })
            #expect(row.keycap == "a")
            await w.press("a")
            #expect(router.presenting?.prompt == nil && rig.machine.count("POST \(rig.path)/decision") == 0)
        }
    }

    @Test func awayItSaysWhyAndSendsNothing() async throws {
        try await screen { w, rig, source, router, _ in
            source.refusal = "The Luna machine isn't running at 127.0.0.1:4318."
            AXWords.on(true)
            defer { AXWords.on(false) }
            await w.rest(300)
            #expect(AXWords.of(w.host).contains { $0.contains("isn't running at 127.0.0.1:4318") })
            await w.press("A", "m")
            #expect(router.presenting?.prompt == nil && source.marks.isEmpty)
        }
    }

    @Test func theDigestOpensAndIsMarkedSeen() async throws {
        let nav = BoardNavigator.shared
        defer { nav.inboxDigest = false }
        try await screen { w, _, source, router, opened in
            source.digest = try! JSONDecoder().decode(MachineDigest.self, from: Data(#"{"since":"2026-11-30T18:40:00.000Z","groups":[{"group":"needs_you","taskIds":["\#(TicketJSON.id.uuidString.lowercased())"]}]}"#.utf8))
            await w.rest(150)
            await w.press("D")
            await w.settle { nav.inboxDigest }
            await w.rest(150)
            await w.press("o")
            await eventually("opened") { opened() == [TicketJSON.id] }
            await w.press("m")
            await eventually("seen") { source.seen == 1 && !nav.inboxDigest }
        }
    }
}
