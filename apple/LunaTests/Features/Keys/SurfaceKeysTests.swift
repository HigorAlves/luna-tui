import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The view end of a surface's keys: a press read from SwiftUI's, nothing
/// heard while a field has the cursor (`BoardView.isTyping`), and a surface
/// on screen that hears, opens its overlays and lets go.
@MainActor
@Suite(.serialized, .tags(.ui))
struct SurfaceKeysTests {

    // MARK: A press

    @Test func aPressReadsAsItsStroke() {
        func read(_ key: KeyEquivalent, _ characters: String = "", _ modifiers: EventModifiers = [], repeating: Bool = false) -> KeyInput? {
            KeyInput.read(key: key, characters: characters, modifiers: modifiers, repeating: repeating)
        }
        #expect(read("a", "a") == KeyInput(KeyStroke("a")))
        #expect(read("a", "A", .capsLock) == KeyInput(KeyStroke("a")), "Caps Lock is not Shift")
        #expect(read("a", "A", .shift) == KeyInput(KeyStroke("A")))
        #expect(read("d", "\u{4}", .control) == KeyInput(KeyStroke("d", control: true)))
        #expect(read("/", "?", .shift) == KeyInput(KeyStroke("?")))
        #expect(read("5", "[", .option) == KeyInput(KeyStroke("["), option: true))
        #expect(read(.upArrow, "\u{F700}", [.numericPad]) == KeyInput(KeyStroke(.up)), "arrows arrive as keypad keys")
        #expect(read(.return, "\r") == KeyInput(KeyStroke(.return)))
        #expect(read(.escape, "\u{1B}") == KeyInput(KeyStroke(.escape)))
        #expect(read(.tab, "\t", .shift) == KeyInput(KeyStroke(.tab, shift: true)))
        #expect(read(.space, " ") == KeyInput(KeyStroke(.space)))
        #expect(read(.delete, "\u{7F}") == KeyInput(KeyStroke(.delete)))
        #expect(read("j", "j", repeating: true) == KeyInput(KeyStroke("j"), repeating: true))
        #expect(read("j", "j", [.control, .option]) == nil)
    }

    // MARK: Typing

    private func window(_ view: NSView) -> NSWindow {
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.contentView = view
        return w
    }

    @Test func nothingFiresWhileAFieldHasTheCursor() {
        let field = NSTextField(string: "")
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        field.frame = NSRect(x: 0, y: 0, width: 200, height: 24)
        box.addSubview(field)
        let w = window(box)
        let demo = KeyDeskTests.Demo()
        #expect(!BoardView.isTyping(w))
        #expect(demo.router.take(KeyInput(KeyStroke("a")), typing: BoardView.isTyping(w)))
        #expect(demo.ran == ["start a"])
        w.makeFirstResponder(field)
        #expect(BoardView.isTyping(w))
        for key in [KeyInput(KeyStroke("a")), KeyInput(KeyStroke("d")), KeyInput(KeyStroke(.return)), KeyInput(KeyStroke(.escape)), KeyInput(KeyStroke("?"))] {
            #expect(!demo.router.take(key, typing: BoardView.isTyping(w)))
        }
        #expect(demo.ran == ["start a"] && demo.desk.overlay == nil)
    }

    // MARK: On screen

    /// What the board shows, as a view a click can be followed to.
    private final class ProbeView: NSView { var enabled = true }
    private struct Probe: NSViewRepresentable {
        func makeNSView(context: Context) -> ProbeView { ProbeView() }
        func updateNSView(_ view: ProbeView, context: Context) { view.enabled = context.environment.isEnabled }
    }

    private func probes(in view: NSView) -> [ProbeView] {
        ((view as? ProbeView).map { [$0] } ?? []) + view.subviews.flatMap { probes(in: $0) }
    }

    /// The first probe, or the last: a popup's.
    private func probe(in view: NSView, after: Bool = false) -> ProbeView? {
        let all = probes(in: view)
        return after ? all.last : all.first
    }

    /// The tiny surface: a board, and the ticket over it while it is open.
    private struct Screen: View {
        let board: KeyDeskTests.Demo
        let ticket: KeyDeskTests.Demo
        var open = false
        var body: some View {
            ZStack(alignment: .bottomTrailing) {
                Probe().surfaceKeys(board.desk, board.source)
                if open { Color.gray.frame(width: 100, height: 100).surfaceKeys(ticket.desk, ticket.source, kind: .modal) }
            }
            .keyRoot(board.router)
        }
    }

    /// Until SwiftUI has made it so, or a second has passed.
    private func settle(_ done: () -> Bool) async {
        for _ in 0..<100 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
    }

    @Test func aSurfaceHearsWhileItIsOnScreenAndTheOneOverItInstead() async {
        let board = KeyDeskTests.Demo(attached: false), ticket = KeyDeskTests.Demo(attached: false)
        let host = NSHostingView(rootView: Screen(board: board, ticket: ticket))
        let w = window(host)
        host.layoutSubtreeIfNeeded()
        await settle { board.desk.hears }
        #expect(board.desk.hears, "its layer is on from its appearing")
        board.press("a")
        host.rootView = Screen(board: board, ticket: ticket, open: true)
        host.layoutSubtreeIfNeeded()
        await settle { ticket.desk.hears }
        #expect(ticket.desk.hears && !board.desk.hears)
        #expect(board.desk.cover == .other && ticket.desk.cover == .none, "the hidden board takes no clicks")
        board.press("F")
        #expect(board.ran == ["start a"] && ticket.ran == ["floor"])
        host.rootView = Screen(board: board, ticket: ticket)
        host.layoutSubtreeIfNeeded()
        await settle { board.desk.hears }
        #expect(board.desk.hears && !ticket.desk.hears)
        w.contentView = nil
    }

    /// A click beside the ticket over it, on the board still showing there.
    @Test func aClickOnACoveredBoardReachesNothing() async {
        let board = KeyDeskTests.Demo(attached: false), ticket = KeyDeskTests.Demo(attached: false)
        let host = NSHostingView(rootView: Screen(board: board, ticket: ticket))
        let w = window(host)
        // Where a click beside the ticket (bottom right) would land.
        func reachesTheBoard() -> Bool { host.layoutSubtreeIfNeeded(); return host.hitTest(NSPoint(x: 100, y: 200)) is ProbeView }
        await settle { board.desk.hears && reachesTheBoard() }
        #expect(reachesTheBoard())
        host.rootView = Screen(board: board, ticket: ticket, open: true)
        await settle { !reachesTheBoard() }
        #expect(!reachesTheBoard(), "covered by the ticket")
        await settle { probe(in: host)?.enabled == false }
        #expect(probe(in: host)?.enabled == false, "nor ⇥ its fields")
        host.rootView = Screen(board: board, ticket: ticket)
        await settle { reachesTheBoard() }
        #expect(reachesTheBoard())
        board.press("d")
        await settle { !reachesTheBoard() }
        #expect(!reachesTheBoard(), "covered by its own prompt")
        #expect(probe(in: host)?.enabled == true, "not dimmed: ⇥ stays in the prompt without that")
        w.contentView = nil
    }

    /// A popup inside the surface it is over: that one's content can't be
    /// switched off whole, so the popup's ground takes the clicks beside it.
    @Test func aPopupInsideASurfaceKeepsTheClicksBesideIt() async {
        struct Nested: View {
            let parent: KeyDeskTests.Demo, child: KeyDeskTests.Demo
            var open = false
            var body: some View {
                ZStack(alignment: .bottomTrailing) {
                    Probe()
                    if open { VStack { Probe() }.frame(width: 100, height: 100).background(.gray).surfaceKeys(child.desk, child.source, kind: .modal) }
                }
                .surfaceKeys(parent.desk, parent.source).keyRoot(parent.router)
            }
        }
        let parent = KeyDeskTests.Demo(attached: false), child = KeyDeskTests.Demo(attached: false)
        let host = NSHostingView(rootView: Nested(parent: parent, child: child))
        let w = window(host)
        func reachesTheParent() -> Bool { host.layoutSubtreeIfNeeded(); return host.hitTest(NSPoint(x: 100, y: 200)) is ProbeView }
        await settle { parent.desk.hears && reachesTheParent() }
        #expect(reachesTheParent())
        host.rootView = Nested(parent: parent, child: child, open: true)
        await settle { child.desk.hears && !reachesTheParent() }
        #expect(child.desk.hears && parent.desk.cover == .child && !reachesTheParent())
        await settle { probe(in: host)?.enabled == false }
        #expect(probe(in: host)?.enabled == false, "⇥ can't reach the parent's fields")
        #expect(probe(in: host, after: true)?.enabled == true, "its own are on")
        w.contentView = nil
    }

    /// A real key down, through SwiftUI's own focus and `onKeyPress`.
    @Test func aKeyDownReachesTheSurface() async throws {
        let board = KeyDeskTests.Demo(attached: false), ticket = KeyDeskTests.Demo(attached: false)
        let host = NSHostingView(rootView: Screen(board: board, ticket: ticket))
        let w = window(host)
        host.layoutSubtreeIfNeeded()
        await settle { board.desk.hears && w.firstResponder !== w }
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .capsLock, timestamp: 0, windowNumber: w.windowNumber,
                                                  context: nil, characters: "A", charactersIgnoringModifiers: "A", isARepeat: false, keyCode: 0))
        w.sendEvent(event)
        await settle { !board.ran.isEmpty }
        #expect(board.ran == ["start a"], "\(String(describing: w.firstResponder))")
        w.contentView = nil
    }

    // MARK: The pieces draw

    @Test func everyOverlayDraws() throws {
        let d = KeyDeskTests.Demo()
        for (open, taller) in [("?", 200.0), ("x", 120), (":", 160), ("d", 80)] {
            d.press(open)
            let size = NSHostingView(rootView: KeyOverlayCard(desk: d.desk).frame(width: 640)).fittingSize
            #expect(size.height > taller, "\(open) drew \(size.height) pt")
            d.desk.close()
        }
        d.press("X")
        let footer = NSHostingView(rootView: KeyFooter(desk: d.desk).frame(width: 640)).fittingSize
        #expect(footer.height > 16)
    }

    @Test func theWordsARowSays() {
        let d = KeyDeskTests.Demo()
        let off = d.desk.table.rows.first { $0.reason != nil }
        #expect(off.map { KeyRowLine.help($0) } == "Off: nothing is running")
        let on = d.desk.table.rows.first { $0.label == "start" }
        #expect(on.map { KeyRowLine.help($0) } == "Start (a)")
        #expect(KeyConfirm.keys(d.destroy()) == ["y"], "never ↩")
        #expect(KeyConfirm.keys(d.approve()) == ["y", "↩"])
        #expect(KeyConfirm.keys(d.words()) == ["↩"])
        #expect(KeyConfirm.cancelKey(d.destroy()) == "n" && KeyConfirm.cancelKey(d.words()) == "esc")
        #expect(d.desk.table.rows.first { $0.label == "delete" }.map { KeyRowLine.help($0) } == "Delete… (d)")
        #expect(off.map { KeyRowLine.why($0, elsewhere: "Pulls") } == "Off: open Pulls first")
        let options: [KeyPrompt.Option] = [.init(id: "a", title: "A"), .init(id: "b", title: "B", off: "not signed in")]
        #expect(KeyConfirm.rows(.init(options: options), shown: options).map(\.keycap) == ["1", "2"])
        #expect(KeyConfirm.rows(.init(options: options, search: .filter("Find")), shown: options).map(\.keycap) == [nil, nil], "digits are typed there")
        #expect(KeyConfirm.rows(.init(options: options), shown: options).last?.off == "not signed in")
        let budget = KeyPrompt(KeyDeskTests.ticket, question: "Budget", verb: "Continue", accepts: .yOnly, body: .pick(.init(options: [
            .init(id: "fresh", title: "Fresh", key: "y"), .init(id: "off", title: "Off", key: "o")])), stillValid: { _ in true }) { _, _ in }
        #expect(KeyConfirm.cancelKey(budget) == "n" && KeyConfirm.verbs(budget).map(\.key) == ["y", "o"] && KeyConfirm.verbs(d.approve()).isEmpty)
        #expect(KeySheet.commands(matching: "fold").map(\.name) == ["fold", "unfold"])
        #expect(KeySheet.commands(matching: "").count == PaletteCommands.all.count)
    }
}
