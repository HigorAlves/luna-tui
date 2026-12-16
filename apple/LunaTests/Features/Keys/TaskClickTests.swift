import AppKit
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The ways a ticket opens and closes on the machine's board, through real mouse events on a hosted window.
@MainActor
struct TaskClickTests {
    @MainActor final class Box { var selected: UUID?; var page: UUID?; var closed = 0; var opened = 0 }

    private static let fixtures = LunaSources.appRoot
        .appending(path: "Packages/LunaMachine/Tests/LunaMachineTests/Fixtures/task-view")

    private func host<V: View>(_ view: V, width: CGFloat, height: CGFloat) async throws -> (NSWindow, NSHostingView<some View>) {
        let host = NSHostingView(rootView: view.frame(width: width, height: height).lunaEnvironment())
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.setFrameOrigin(NSPoint(x: -9000, y: -9000))
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        return (window, host)
    }

    /// A click at a point measured from the top left.
    private func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat, count: Int = 1) async throws {
        let point = NSPoint(x: x, y: window.contentView!.bounds.height - y)
        for n in 1...count {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: n, pressure: 1)!
                window.sendEvent(event)
            }
        }
        try await Task.sleep(for: .milliseconds(150))
    }

    private func demo(_ key: String) throws -> (rig: MachineBoardRig, id: UUID) {
        let all = try JSONDecoder().decode([WireValue].self, from: Data(contentsOf: Self.fixtures.appending(path: "tasks.json")))
        let rig = MachineBoardRig(tickets: all)
        let tickets = try JSONDecoder().decode([MachineTicket].self, from: Data(contentsOf: Self.fixtures.appending(path: "tasks.json")))
        return (rig, UUID(uuidString: tickets.first { $0.identifier == key }!.id)!)
    }

    /// The inspector's ×.
    @Test func theInspectorsCloseButtonCloses() async throws {
        let (rig, id) = try demo("ATL-3")
        try await rig.live()
        let box = Box()
        let task = try #require(rig.store.task(id))
        let ws = TicketWorkspace(id: id, source: rig.domain, verbs: TicketVerbs(source: rig.domain, store: { rig.store }), drawsJourney: false)
        let view = TicketPage(workspace: ws, task: task, order: [id], onOpenSession: { _ in }, onBack: { box.closed += 1 }, onOpen: { _ in }, compact: true, onOpenPage: { box.opened += 1 }).environment(rig.store).keyRoot(KeyRouter())
        let (window, _) = try await host(view, width: 480, height: 900)
        try await click(window, 480 - 16 - 11, 14 + 11)
        #expect(box.closed == 1, "the × in the inspector's head")
        try await click(window, 480 - 16 - 11 - 30 - 60, 14 + 11)
        #expect(box.opened == 1, "Open full page")
        window.close()
    }

    /// A card on the board.
    @Test func aClickOnACardPicksIt() async throws {
        let (rig, id) = try demo("ATL-3")
        try await rig.live()
        let nav = BoardNavigator.shared, was = (nav.band, nav.pageTask)
        nav.band = .board; nav.pageTask = nil
        defer { nav.band = was.0; nav.pageTask = was.1 }
        let box = Box()
        let selected = Binding<UUID?>(get: { box.selected }, set: { box.selected = $0 })
        let view = BoardView(selectedTask: selected, filter: .constant(.init()), onOpenSession: { _ in }).environment(rig.store).keyRoot(KeyRouter())
        let (window, _) = try await host(view, width: 1440, height: 820)
        // Find the card: click down a grid until something is picked.
        var found: (CGFloat, CGFloat)?
        scan: for y in stride(from: 150, to: 500, by: 12) { for x in stride(from: 40, to: 1400, by: 40) {
            box.selected = nil
            try await click(window, CGFloat(x), CGFloat(y))
            if box.selected != nil { found = (CGFloat(x), CGFloat(y)); break scan }
        } }
        _ = try #require(found, "no click on the board picked a card")
        #expect(box.selected != nil)
        _ = id
        window.close()
    }

    @Test func returnOpensTheTicketAndIsOffWithNoTicket() {
        let on = BoardKeySurface.Facts(ticket: TicketKeyFacts(ticket: BoardMachineFacts(ticketId: "t", state: "draft", words: "d"), onBoard: true))
        for (facts, wanted) in [(on, true), (BoardKeySurface.Facts(), false)] {
            let rows = KeySource([.surface(BoardKeySurface.self, facts: { facts }, run: { _, _ in })]).table.rows
            let open = rows.first { BoardKeySurface.action(of: $0.id) == .open }
            #expect(open?.isOn == wanted && open?.keycap == "↩")
        }
    }

    @Test func escClosesTheTicketAndTheTicketsOwnKeysBackOut() {
        let rows = KeySource([.surface(TicketPageKeys.self, facts: { TicketPageKeys.Facts() }, run: { _, _ in })]).table.rows
        #expect(rows.contains { TicketPageKeys.action(of: $0.id) == .close && $0.keycap == "esc" && $0.isOn })
    }

    @Test func aBoardSavedWithTheOldWorktreeKeyStillLoads() throws {
        let json = #"{"id":"6F1B0F24-0000-4000-8000-000000000001","agentSessionId":null,"kind":"claudeCode","startedAt":0,"worktree":"/w/x","keepsWorktree":true}"#
        let run = try JSONDecoder().decode(BoardRun.self, from: Data(json.utf8))
        #expect(run.worktree == "/w/x")
    }
}
