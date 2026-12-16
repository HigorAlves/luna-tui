import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The machine's board as a window gives it: the registry's keys, the store's
/// question as its prompt, its refusal said.
@MainActor
@Suite(.serialized)
struct MachineBoardKeysTests {
    private let second = UUID(uuidString: "0F8C1D1E-0000-4000-8000-000000000015")!

    private struct Screen: View {
        let store: BoardStore
        let router: KeyRouter
        @State var selected: UUID?
        @State var filter = BoardLogic.Filter()
        var body: some View { BoardView(selectedTask: $selected, filter: $filter, onOpenSession: { _ in }).environment(store).keyRoot(router) }
    }

    private func board(_ body: (KeyWindow, MachineBoardRig, KeyRouter) async throws -> Void) async throws {
        let nav = BoardNavigator.shared, was = (nav.band, nav.ritual)
        nav.band = .board
        defer { nav.band = was.0 }
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(), TicketJSON.wire(["id": .string(second.uuidString.lowercased()), "title": "Second", "number": 15, "order": 3, "manualPriority": "low"])])
        try await rig.live()
        let router = KeyRouter()
        router.tabReachesButtons = { false }
        let w = KeyWindow(Screen(store: rig.store, router: router), width: 1500, height: 700)
        await w.settle { router.front != nil }
        await w.rest(200)
        try await body(w, rig, router)
        w.close()
        nav.pageTask = nil
    }

    @Test func itsKeysAreTheRegistrysAndADeleteIsYAlone() async throws {
        try await board { w, rig, router in
            rig.machine.answer("DELETE \(rig.path)", 204, "")
            await w.press("j")
            await w.press("d")
            await w.settle { router.presenting?.prompt != nil }
            let prompt = try #require(router.presenting?.prompt)
            #expect(prompt.accepts == .yOnly && prompt.question.contains("LUNA-14"))
            await w.press("enter")
            #expect(rig.machine.count("DELETE \(rig.path)") == 0)
            await w.press("y")
            await eventually("sent") { rig.machine.count("DELETE \(rig.path)") == 1 }
        }
    }

    /// Where the board's keys aren't (Today), the question is the same prompt, and its old letters are back after it.
    @Test func inTodayTheQuestionIsThePromptAndItsLettersComeBack() async throws {
        try await board { w, rig, router in
            let nav = BoardNavigator.shared
            nav.band = .today
            await w.settle { router.front == nil }
            await w.rest(250)
            var answers: [String?] = []
            rig.store.ask(BoardAsk(title: "Merge it?", message: "It can't be undone.", verb: "Merge", destructive: true) { answers.append($0) })
            await w.settle { router.presenting?.prompt != nil }
            let asked = try #require(router.presenting?.prompt)
            #expect(asked.accepts == .yOnly && w.window.attachedSheet == nil)
            await w.rest(Int(InboxQueue.settle * 1000) + 200)
            await w.press("enter")
            #expect(answers.isEmpty)
            await w.press("y")
            #expect(answers == [nil])
            await w.settle { router.presenting == nil && router.front == nil }
            await w.rest(300)
            await w.press("f")
            await w.settle { nav.band == .board }
            #expect(nav.band == .board, "Today's own letter")
            // A reason is the prompt's field; put away, nothing is answered.
            nav.band = .today
            await w.rest(250)
            rig.store.ask(BoardAsk(title: "Send it back?", message: "Why", verb: "Send back", wantsReason: true) { answers.append($0) })
            await w.settle { router.presenting?.prompt != nil }
            await w.rest(Int(InboxQueue.settle * 1000) + 200)
            await w.press("esc")
            await w.settle { router.presenting == nil }
            #expect(answers.count == 1 && rig.store.asking == nil)
        }
    }

    /// M names the other ticket in the palette, and its y alone ends this one.
    @Test func aDuplicateIsNamedInThePaletteThenAnsweredByY() async throws {
        let rig = MachineBoardRig(tickets: [TicketJSON.wire(["actions": [TicketJSON.action("merge")]]), TicketJSON.wire(["id": .string(second.uuidString.lowercased()), "title": "Second", "number": 15])])
        try await rig.live()
        rig.machine.answer("POST \(rig.path)/merge", 200, TicketJSON.text(TicketJSON.wire(["state": "closed", "column": "Done", "seq": 130])))
        let store = rig.store, router = KeyRouter()
        router.tabReachesButtons = { false }
        let workspace = TicketWorkspace(id: TicketJSON.id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { store }, approver: { nil }))
        let w = KeyWindow(TicketPage(workspace: workspace, task: rig.task, order: [], onOpenSession: { _ in }, onBack: {}, onOpen: { _ in }).environment(store).keyRoot(router), width: 1200, height: 700)
        await w.settle { router.front != nil }
        await w.rest(200)
        await w.press("M")
        await w.settle { router.presenting?.palette != nil }
        #expect(router.presenting?.palette?.text == "dup ")
        await w.settle { w.editor != nil }
        await w.type("luna-15")
        await w.press("enter")
        await w.settle { router.presenting?.prompt != nil }
        let prompt = try #require(router.presenting?.prompt)
        #expect(prompt.accepts == .yOnly && prompt.question == "Close LUNA-14 as a duplicate of LUNA-15?")
        await w.press("enter")
        #expect(rig.machine.count("POST \(rig.path)/merge") == 0)
        await w.press("y")
        await eventually("merged") { rig.machine.last("POST \(rig.path)/merge")?.json == ["into": .string(second.uuidString.lowercased())] }
        w.close()
    }

    /// A move the machine asks about is a question on screen, and its y is the move.
    @Test func aQuestionOfTheStoresIsShownAndAnswered() async throws {
        try await board { w, rig, router in
            rig.says(["moves": [TicketJSON.move("Triage", nil, confirm: "It starts now.")]], seq: 120)
            rig.machine.answer("POST \(rig.path)/move", 200, TicketJSON.text(TicketJSON.wire(["state": "triage", "column": "Triage", "seq": 130])))
            rig.store.place(TicketJSON.id, to: .triage)
            await w.settle { router.presenting?.prompt != nil }
            let prompt = try #require(router.presenting?.prompt)
            // Nobody pressed for it: no letter on its way answers it.
            await w.press("y")
            #expect(rig.machine.count("POST \(rig.path)/move") == 0)
            await w.rest(Int(InboxQueue.settle * 1000) + 200)
            #expect(prompt.facts.contains { $0.value.contains("It starts now.") } && rig.machine.count("POST \(rig.path)/move") == 0 && rig.store.asking == nil)
            await w.press("y")
            await eventually("moved") { rig.machine.count("POST \(rig.path)/move") == 1 }
            await w.settle { router.presenting == nil }
        }
    }

    @Test func aRefusedMoveIsSaid() async throws {
        try await board { w, rig, _ in
            AXWords.on(true)
            defer { AXWords.on(false) }
            rig.store.place(TicketJSON.id, to: .build)
            await w.settle { rig.store.refusal != nil }
            await w.rest(300)
            #expect(AXWords.of(w.host).contains { $0.contains("A ticket starts in Triage") })
        }
    }

    @Test func awayItSaysWhyAndSendsNothing() async throws {
        try await board { w, rig, router in
            rig.down()
            AXWords.on(true)
            defer { AXWords.on(false) }
            await w.rest(300)
            #expect(AXWords.of(w.host).contains { $0.contains("isn't running at 127.0.0.1:4318") })
            // The page stands in for the board: no key of the board's is on to send anything.
            #expect(router.front?.table.rows.contains { TicketGateKeys.action(of: $0.id, part: $0.id.part) == .delete && $0.isOn } != true)
        }
    }

    @Test func theGridIsWalkedAndWhatNeedsYouIsStepped() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID()
        let grid = [[a, b], [], [c], [d]]
        #expect(BoardView.moved(grid, from: nil, down: 1) == a && BoardView.moved(grid, from: a, down: 1) == b && BoardView.moved(grid, from: b, down: 9) == b)
        #expect(BoardView.moved(grid, from: b, right: 1) == c && BoardView.moved(grid, from: c, right: -1) == a && BoardView.moved(grid, from: d, right: 1) == d)
        #expect(BoardView.stepped([a, c], from: a, 1) == c && BoardView.stepped([a, c], from: c, 1) == a && BoardView.stepped([a, c], from: nil, -1) == c && BoardView.stepped([], from: a, 1) == nil)
    }
}
