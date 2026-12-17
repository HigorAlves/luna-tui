import AppKit
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The ways a ticket opens and closes on the machine's board, through what VoiceOver presses and a real click on a hosted window.
@MainActor
@Suite(.serialized, .tags(.ui))
struct TaskClickTests {
    @MainActor final class Box { var selected: UUID?; var page: UUID?; var closed = 0; var opened = 0 }

    private static let fixtures = LunaSources.appRoot
        .appending(path: "Packages/LunaMachine/Tests/LunaMachineTests/Fixtures/task-view")

    private func demo(_ key: String) throws -> (rig: MachineBoardRig, id: UUID) {
        let all = try JSONDecoder().decode([WireValue].self, from: Data(contentsOf: Self.fixtures.appending(path: "tasks.json")))
        let rig = MachineBoardRig(tickets: all)
        let tickets = try JSONDecoder().decode([MachineTicket].self, from: Data(contentsOf: Self.fixtures.appending(path: "tasks.json")))
        return (rig, UUID(uuidString: tickets.first { $0.identifier == key }!.id)!)
    }

    /// Presses what VoiceOver finds under `label`, as its user would.
    private func press(_ label: String, in w: KeyWindow) async {
        await w.settle("(\(label) is there)") { AXWords.element(in: w.host, where: { $0.contains(label) }) != nil }
        let element = AXWords.element(in: w.host, where: { $0.contains(label) })
        #expect(element.map(AXWords.press) == true, "\(label) takes a press; VoiceOver finds \(AXWords.of(w.host)); \(String(describing: element.map { type(of: $0) }))")
    }

    /// The inspector's × and its "Open full page".
    @Test func theInspectorsCloseButtonCloses() async throws {
        let (rig, id) = try demo("ATL-3")
        try await rig.live()
        let box = Box()
        let task = try #require(rig.store.task(id))
        let ws = TicketWorkspace(id: id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { rig.store }), drawsJourney: false)
        let view = TicketPage(workspace: ws, task: task, order: [id], onOpenSession: { _ in }, onBack: { box.closed += 1 }, onOpen: { _ in }, compact: true, onOpenPage: { box.opened += 1 }).environment(rig.store).keyRoot(KeyRouter())
        AXWords.on(true)
        defer { AXWords.on(false) }
        let w = KeyWindow(view, width: 480, height: 900)
        defer { w.close() }
        await press("Close (esc)", in: w)
        await w.settle("(the × closed it)") { box.closed == 1 }
        #expect(box.closed == 1 && box.opened == 0, "the × in the inspector's head")
        await press("Open full page", in: w)
        await w.settle("(Open full page opened it)") { box.opened == 1 }
        #expect(box.closed == 1 && box.opened == 1, "Open full page")
    }

    /// A card on the board.
    @Test func aClickOnACardPicksIt() async throws {
        let (rig, id) = try demo("ATL-3")
        try await rig.live()
        let nav = BoardNavigator.shared, was = (nav.band, nav.pageTask)
        nav.band = .board; nav.pageTask = nil
        defer { nav.band = was.0; nav.pageTask = was.1 }
        let box = Box()
        let title = try #require(rig.store.task(id)).title
        let selected = Binding<UUID?>(get: { box.selected }, set: { box.selected = $0 })
        let view = BoardView(selectedTask: selected, filter: .constant(.init()), onOpenSession: { _ in }).environment(rig.store).keyRoot(KeyRouter())
        AXWords.on(true)
        defer { AXWords.on(false) }
        let w = KeyWindow(view, width: 1440, height: 820)
        defer { w.close() }
        // The card's own text, found where VoiceOver finds it: a click on it is a click on the card.
        await w.settle("(the card is drawn)") { AXWords.element(in: w.host, where: { $0.contains(title) }) != nil }
        let element = try #require(AXWords.element(in: w.host, where: { $0.contains(title) }), "VoiceOver finds \(AXWords.of(w.host))")
        let at = w.window.convertFromScreen(try #require(AXWords.frame(element)))
        await w.click(x: at.midX, y: at.midY)
        await w.settle("(the click picked a card)") { box.selected != nil }
        #expect(box.selected == id, "the card of \(title)")
    }
}
