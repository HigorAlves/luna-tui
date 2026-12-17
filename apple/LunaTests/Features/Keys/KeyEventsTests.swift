import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The registry driven by real key events through a window: what the reducers'
/// tests can't see (focus lost between two overlays, the IME's own ↩, a
/// surface left deaf when the one over it goes).
@MainActor
@Suite(.serialized, .tags(.ui))
struct KeyEventsTests {
    private struct One: View {
        let demo: KeyDeskTests.Demo
        var body: some View { Color.gray.surfaceKeys(demo.desk, demo.source).keyRoot(demo.router) }
    }

    /// What a test's screen watches.
    @Observable @MainActor final class Shown {
        var ticket = true
        var value = ""
        var facts = DemoKeys.Facts()
        var id = 0
    }
    private struct Two: View {
        let shown: Shown
        let board: KeyDeskTests.Demo, ticket: KeyDeskTests.Demo
        var body: some View {
            ZStack {
                Color.gray.surfaceKeys(board.desk, board.source)
                if shown.ticket { Color.white.frame(width: 100, height: 100).surfaceKeys(ticket.desk, ticket.source, kind: .modal) }
            }
            .keyRoot(board.router)
        }
    }

    private func one() async -> (KeyWindow, KeyDeskTests.Demo) {
        let demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(One(demo: demo))
        await w.settle { demo.desk.hears }
        await w.focused()
        return (w, demo)
    }

    @Test func aPaletteThatGivesWayToThePromptLeavesItTheKeys() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press(":")
        await w.type("drain")
        await w.press("enter")
        #expect(d.desk.prompt != nil)
        await w.press("y")
        #expect(d.answers.count == 1, "y reaches the prompt: \(String(describing: w.window.firstResponder))")
    }

    @Test func aPaletteThatGivesWayToTheSheetLeavesItTheKeys() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press(":")
        await w.type("help")
        await w.press("enter")
        #expect(d.desk.sheet != nil)
        await w.press("esc")
        #expect(d.desk.sheet == nil)
    }

    @Test func escFromTheSheetsSearchLeavesTheSheetItsKeys() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press("?", "/")
        await w.type("gg")
        #expect(d.desk.sheet?.query == "gg")
        await w.press("esc")
        #expect(d.desk.sheet?.searching == false)
        await w.press("j")
        #expect(d.desk.sheet?.cursor == 1)
        await w.press("esc")
        #expect(d.desk.sheet == nil)
    }

    @Test func aSurfaceUncoveredHearsAgain() async {
        let board = KeyDeskTests.Demo(attached: false), ticket = KeyDeskTests.Demo(attached: false), shown = Shown()
        let w = KeyWindow(Two(shown: shown, board: board, ticket: ticket))
        defer { w.close() }
        await w.settle { ticket.desk.hears }
        await w.focused()
        board.pass()
        await w.press("a")
        #expect(ticket.ran == ["start a"])
        shown.ticket = false
        await w.settle { board.desk.hears }
        await w.focused()
        board.pass()
        await w.press("a")
        #expect(board.ran == ["start a"], "\(String(describing: w.window.firstResponder))")
    }

    @Test func returnThatEndsACompositionIsTheInputMethods() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press(":")
        w.editor?.setMarkedText("help", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        #expect(w.editor?.hasMarkedText() == true)
        await w.press("enter")
        #expect(d.desk.palette != nil && d.desk.sheet == nil)
        await w.turn()
        w.editor?.setMarkedText("help", selectedRange: NSRange(location: 4, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        await w.press("esc")
        #expect(d.desk.palette != nil, "esc drops the composition, not the palette")
    }

    @Test func theKeypadsEnterAndBackTabAreKeys() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press(":", "shift+tab")
        #expect(d.desk.palette?.pick == PaletteCommands.all.count - 1)
        await w.press("esc", ":")
        await w.type("help")
        await w.press("keypad")
        #expect(d.desk.sheet != nil)
    }

    // MARK: Every way out leaves the keys somewhere

    @Test func eachOverlayThatGivesWayLeavesTheKeysToTheNext() async {
        let (w, d) = await one()
        defer { w.close() }
        // The sheet's search to a prompt, by its row.
        await w.press("?", "/")
        await w.type("delete")
        await w.press("enter")
        #expect(d.desk.prompt != nil)
        await w.press("enter")
        #expect(d.answers.isEmpty, "↩ destroys nothing, typed for real")
        await w.press("y")
        #expect(d.answers == ["delete LUNA-1"])
        // The menu to a prompt, n, and the board again.
        await w.press("x", "d", "n", "a")
        #expect(d.ran == ["start a"])
        // The palette closed and opened at once.
        await w.press(":", "esc", ":")
        await w.type("fold")
        #expect(d.desk.palette?.text == "fold")
        await w.press("enter", "a")
        #expect(d.commands == [.fold] && d.ran == ["start a", "start a"])
    }

    @Test func wordsAreTypedAndTheirKeysAreTheFields() async {
        let (w, d) = await one()
        defer { w.close() }
        d.desk.ask(d.words())
        await w.settle("(the prompt's field has the cursor)") { w.editor != nil }
        d.pass()
        await w.press("enter")
        #expect(d.desk.prompt?.problem == "Say why it goes back")
        await w.type("yes n")
        #expect(d.desk.promptText == "yes n" && d.desk.prompt?.problem == nil, "y and n are letters there")
        await w.press("alt+enter")
        await w.type("two")
        #expect(d.desk.promptText == "yes n\ntwo", "⌥↩ is a new line")
        await w.press("up")
        await w.type("!")
        #expect(d.desk.promptText != "yes n\ntwo!", "↑ walked the lines")
        await w.press("keypad")
        #expect(d.answers.count == 1 && d.desk.prompt == nil)
        await w.press("a")
        #expect(d.ran == ["start a"])
    }

    @Test func aFieldOfTheScreenKeepsItsLettersAndGivesTheKeysBack() async {
        let demo = KeyDeskTests.Demo(attached: false)
        struct Screen: View {
            @Bindable var text: Shown
            let demo: KeyDeskTests.Demo
            @FocusState private var focused: Bool
            var body: some View {
                VStack {
                    if text.ticket { TextField("Find", text: $text.value).focused($focused).onAppear { focused = true } }
                    Color.gray
                }
                .surfaceKeys(demo.desk, demo.source).keyRoot(demo.router)
            }
        }
        let text = Shown()
        let w = KeyWindow(Screen(text: text, demo: demo))
        defer { w.close() }
        await w.settle { w.editor != nil }
        await w.type("da")
        #expect(text.value == "da" && demo.ran.isEmpty && demo.desk.overlay == nil, "\(text.value) \(demo.ran) \(String(describing: w.window.firstResponder))")
        // A prompt that opens itself meanwhile takes no letter: esc gives it the keys.
        demo.desk.ask(demo.destroy())
        await w.settle("(it waits)") { demo.router.parked }
        await w.press("y")
        #expect(demo.answers.isEmpty && text.value == "day")
        await w.press("esc")
        demo.pass()
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"] && text.value == "day")
        text.ticket = false
        await w.settle { w.editor == nil }
        await w.focused()
        await w.press("a")
        #expect(demo.ran == ["start a"], "its field gone, the surface hears")
        text.ticket = true
        await w.settle { w.editor != nil }
        demo.desk.refocus()
        await w.press("a")
        #expect(demo.ran == ["start a", "start a"])
    }

    @Test func aSequenceEndsWhenAFieldTakesTheCursorOrTheWindowLosesTheKeys() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press("g")
        #expect(d.desk.chord.prefix != nil)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: w.window)
        await w.rest()
        #expect(d.desk.chord.prefix == nil)
        await w.press("g")
        let field = NSTextField(string: "")
        w.host.addSubview(field)
        w.window.makeFirstResponder(field)
        await w.rest()
        #expect(d.desk.chord.prefix == nil)
        field.removeFromSuperview()
        await w.focused()
        await w.press("a")
        #expect(d.ran == ["start a"], "an AppKit field gone gives the keys back too")
    }

    @Test func capsLockHeldKeysAndControlAreReadAsTheyAre() async {
        let (w, d) = await one()
        defer { w.close() }
        await w.press("a", capsLock: true)
        #expect(d.ran == ["start a"])
        await w.press("a", repeating: true)
        await w.press("j", repeating: true)
        await w.press("ctrl+y", "ctrl+p", "shift+tab")
        #expect(d.ran == ["start a", "down j"], "only moving repeats; ⌃Y is no back-tab; ⌃P is off here")
    }

    /// A pane beside another: the one clicked hears.
    @Test func thePaneClickedHears() async {
        struct Panes: View {
            let a: KeyDeskTests.Demo, b: KeyDeskTests.Demo
            var body: some View {
                HStack(spacing: 0) {
                    Color.gray.surfaceKeys(a.desk, a.source)
                    Color.white.surfaceKeys(b.desk, b.source)
                }
                .keyRoot(a.router)
            }
        }
        let a = KeyDeskTests.Demo(attached: false), b = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Panes(a: a, b: b))
        defer { w.close() }
        await w.settle { a.desk.hears || b.desk.hears }
        await w.focused()
        for (x, demo) in [(200.0, a), (600, b), (200, a)] {
            await w.click(x: x, y: 300)
            await w.settle { demo.desk.hears }
            #expect(demo.desk.hears, "\(x)")
            let before = demo.ran.count
            await w.press("a")
            #expect(demo.ran.count == before + 1)
        }
    }

    /// The footer, the menu and the sheet follow the facts.
    @Test func aFactThatChangesRedrawsWhatShowsTheKeys() async {
        struct Screen: View {
            let facts: Shown
            let desk: KeyDesk
            let router: KeyRouter
            var body: some View {
                VStack { Color.gray; KeyFooter(desk: desk) }
                    .surfaceKeys(desk, KeySource([.surface(DemoKeys.self, facts: { facts.facts }) { _, _ in }])).keyRoot(router)
            }
        }
        let facts = Shown(), desk = KeyDesk(wait: { _ in }), router = KeyRouter()
        let w = KeyWindow(Screen(facts: facts, desk: desk, router: router))
        defer { w.close() }
        await w.settle { desk.hears && desk.shown.footer(1).first?.label == "start" }
        #expect(desk.shown.footer(1).first?.label == "start")
        facts.facts.state = .gate
        await w.settle { desk.shown.footer(1).first?.label == "approve the plan" }
        #expect(desk.shown.footer(1).first?.label == "approve the plan")
        await w.press("?")
        facts.facts.state = nil
        await w.settle { desk.sheetRows.first?.row.reason == "no ticket selected" }
        #expect(desk.sheetRows.first?.row.reason == "no ticket selected", "under its own sheet too")
    }

    /// `.id` makes a new view for the same desk: the old one leaves after it came.
    @Test func aViewReplacedLeavesItsDeskHearing() async {
        struct Screen: View {
            let turn: Shown
            let demo: KeyDeskTests.Demo
            var body: some View { ZStack { Color.gray.surfaceKeys(demo.desk, demo.source).id(turn.id) }.keyRoot(demo.router) }
        }
        let turn = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(turn: turn, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        for id in 1...3 {
            turn.id = id
            await w.turn()
            await w.settle { demo.desk.hears }
            await w.focused()
            await w.press("a")
        }
        #expect(demo.ran.count == 3)
    }
}
