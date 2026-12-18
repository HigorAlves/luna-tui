import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign

/// A root's life, by real key events and clicks: replaced, beside other
/// views, in two windows at once; what it must never take from anyone else.
@MainActor
@Suite(.serialized, .tags(.ui))
struct KeyRootTests {
    @Observable @MainActor final class Shown {
        /// Whether the second surface of a test's screen is on it.
        var beside = false
        var id = 0
        var first = true
        var popup = false
        var sheet = false
        var focus = false
        var value = ""
    }

    private struct FieldScreen: View {
        @Bindable var shown: Shown
        let demo: KeyDeskTests.Demo
        @FocusState private var focused: Bool
        var body: some View {
            VStack { TextField("Find", text: $shown.value).focused($focused); Color.gray }
                .surfaceKeys(demo.desk, demo.source).keyRoot(demo.router)
                .onChange(of: shown.focus) { _, f in focused = f }
        }
    }

    // MARK: A root replaced

    /// `.id` on the root: the old catcher leaves after the new one came.
    @Test func aRootReplacedStillKnowsWhenAFieldHasTheCursor() async {
        struct Screen: View {
            let shown: Shown
            let demo: KeyDeskTests.Demo
            var body: some View { VStack { FieldScreen(shown: shown, demo: demo) }.id(shown.id) }
        }
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        for id in 1...2 {
            shown.focus = false
            shown.id = id
            await w.turn()
            await w.settle { demo.router.window === w.window }
            await w.focused()
            #expect(demo.router.window === w.window)
            await w.press("a")
            #expect(demo.ran.last == "start a", "its keys")
            shown.focus = true
            await w.settle { w.editor != nil }
            demo.ran = []; shown.value = ""
            await w.type("da")
            #expect(shown.value == "da" && demo.ran.isEmpty && demo.desk.overlay == nil, "typed: \(shown.value) \(demo.ran)")
        }
    }

    @Test func aRootInEitherBranchStillKnowsWhenAFieldHasTheCursor() async {
        struct Screen: View {
            let shown: Shown
            let demo: KeyDeskTests.Demo
            var body: some View { if shown.first { FieldScreen(shown: shown, demo: demo) } else { FieldScreen(shown: shown, demo: demo).padding(4) } }
        }
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        shown.first = false
        await w.turn()
        await w.settle { demo.router.window === w.window }
        await w.focused()
        shown.focus = true
        await w.settle { w.editor != nil }
        await w.type("da")
        #expect(shown.value == "da" && demo.ran.isEmpty && demo.desk.overlay == nil)
    }

    // MARK: What is begun

    @Test func aLineOrWordsBegunKeepWhatTheyHoldWhenTyped() async {
        let demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Color.gray.surfaceKeys(demo.desk, demo.source).keyRoot(demo.router))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        await w.focused()
        demo.desk.openPalette(text: ":dup ")
        await w.settle { w.editor != nil }
        await w.type("a1")
        #expect(demo.desk.palette?.text == "dup a1")
        demo.pass()
        await w.press("esc")
        demo.desk.ask(demo.words("too big"))
        await w.settle { w.editor != nil }
        await w.type("!")
        #expect(demo.desk.promptText == "too big!")
    }

    @Test func backspaceInAnEmptyPaletteClosesItAndInAFullOneTypes() async {
        let demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Color.gray.surfaceKeys(demo.desk, demo.source).keyRoot(demo.router))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        await w.focused()
        await w.press(":")
        await w.type("a")
        await w.press("delete")
        #expect(demo.desk.palette?.text == "")
        await w.press("delete")
        #expect(demo.desk.palette == nil)
    }

    @Test func backspaceIsAKeyASurfaceCanBind() async {
        enum Deletes: KeySurface {
            enum Action: CaseIterable, Hashable, Sendable { case delete }
            static let scope = KeyScope.board
            static let bindings: [KeyBinding<Action, Bool>] = [.init(.delete, "delete", "take it out", .move)]
        }
        @MainActor final class Ran { var n = 0 }
        let ran = Ran(), desk = KeyDesk(wait: { _ in }), router = KeyRouter()
        let w = KeyWindow(Color.gray.surfaceKeys(desk, KeySource([.surface(Deletes.self, facts: { true }) { _, _ in ran.n += 1 }])).keyRoot(router))
        defer { w.close() }
        await w.settle { desk.hears }
        await w.focused()
        await w.press("delete")
        #expect(ran.n == 1)
        #expect(KeyInput.read(key: KeyEquivalent("\u{7F}"), characters: "\u{7F}", modifiers: []) == KeyInput(KeyStroke(.delete)))
    }

    /// ⇥ with Full Keyboard Access: out of the field onto the buttons, and back; never to the board's field.
    @Test func tabWalksAPromptAndNeverLeavesIt() async {
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        demo.router.tabReachesButtons = { true }
        let w = KeyWindow(FieldScreen(shown: shown, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        // The window gives its field the cursor as it opens.
        demo.desk.refocus()
        await w.focused()
        demo.desk.ask(demo.words("why"))
        await w.settle { w.editor != nil }
        demo.pass()
        await w.press("tab")
        #expect(demo.desk.stop == .cancel && w.editor == nil)
        await w.press("z", "tab", "tab")
        await w.settle { w.editor != nil }
        await w.type("!")
        #expect(demo.desk.promptText == "why!" && shown.value == "", "\(demo.desk.promptText)")
        await w.press("shift+tab", "space")
        #expect(demo.answers == ["text(\"why!\")"] && demo.desk.prompt == nil)
        // No field: the board's stays out of reach.
        await w.focused()
        demo.desk.ask(demo.destroy())
        await w.settle { demo.desk.prompt != nil }
        demo.pass()
        for _ in 0..<4 { await w.press("tab") }
        #expect(w.editor == nil && shown.value == "")
        await w.press("enter")
        #expect(demo.answers.count == 1, "↩ on Delete")
    }

    /// A field of the screen under an overlay asks for the cursor: it is not given the prompt's y.
    @Test func aFieldUnderAPromptNeverTakesItsKeys() async {
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(FieldScreen(shown: shown, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        demo.desk.refocus()
        await w.focused()
        demo.desk.ask(demo.destroy())
        await w.settle { demo.desk.prompt != nil }
        shown.focus = true
        await w.turn()
        demo.pass()
        await w.press("y")
        #expect(shown.value == "" && demo.answers == ["delete LUNA-1"])
    }

    // MARK: Two windows

    /// AppKit hands a window's presses to its open popover: that one's surface
    /// hears them, never both; and a field with the cursor under it keeps its letters.
    @Test func aPopoversSurfaceIsItsOwnRoot() async throws {
        struct Screen: View {
            @Bindable var shown: Shown
            let board: KeyDeskTests.Demo, popover: KeyDeskTests.Demo
            @FocusState private var focused: Bool
            var body: some View {
                VStack {
                    TextField("Find", text: $shown.value).focused($focused)
                    Color.gray
                    Text("here").popover(isPresented: $shown.sheet) { Color.white.frame(width: 200, height: 100).surfaceKeys(popover.desk, popover.source) }
                }
                .surfaceKeys(board.desk, board.source).keyRoot(board.router)
                .onChange(of: shown.focus) { _, f in focused = f }
            }
        }
        let shown = Shown(), board = KeyDeskTests.Demo(attached: false), popover = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, board: board, popover: popover))
        defer { w.close() }
        await w.settle { board.desk.hears }
        shown.sheet = true
        await w.settle { popover.desk.hears }
        // The popover's surface is its own root, with a router of its own that the test cannot reach: its
        // "just arrived" moment is real time.
        await w.rest(400)
        #expect(popover.desk.hears && board.desk.hears, "two windows, two sets of keys")
        await w.press("a")
        #expect(board.ran.isEmpty && popover.ran == ["start a"])
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields($0) } }
        w.window.makeFirstResponder(fields(w.host).first { $0.isEditable })
        await w.settle { w.editor != nil }
        await w.type("da")
        #expect(shown.value == "da" && popover.ran == ["start a"] && popover.desk.overlay == nil && board.ran.isEmpty, "\(shown.value) \(popover.ran) \(String(describing: w.window.firstResponder)) \(popover.desk.prompt != nil) \(board.desk.prompt != nil) \(board.ran)")
        shown.sheet = false
        await w.settle { w.window.childWindows?.isEmpty != false }
        shown.focus = false
        w.window.makeFirstResponder(nil)
        await w.focused()
        await w.press("a")
        #expect(board.ran == ["start a"])
    }

    /// Two surfaces, each its own root, in one window: said while the screen is built.
    @Test func twoRootsInOneWindowAreSaid() async {
        struct Screen: View {
            let a: KeyDeskTests.Demo, b: KeyDeskTests.Demo
            var one = false
            var body: some View {
                let both = HStack { Color.gray.surfaceKeys(a.desk, a.source); Color.white.surfaceKeys(b.desk, b.source) }
                if one { both.keyRoot(a.router) } else { both }
            }
        }
        var said: [String] = []
        let report = KeyRootClash.report, after = KeyRootClash.after
        KeyRootClash.report = { said.append($0) }
        KeyRootClash.after = 0
        defer { KeyRootClash.report = report; KeyRootClash.after = after }
        let a = KeyDeskTests.Demo(attached: false), b = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(a: a, b: b))
        await w.settle { !said.isEmpty }
        #expect(said.first?.hasPrefix("Two surfaces share a window without one keyRoot around them") == true)
        w.close()
        said = []
        let fine = KeyWindow(Screen(a: a, b: b, one: true))
        await fine.settle { a.desk.hears || b.desk.hears }
        await fine.turn()
        #expect(said.isEmpty)
        fine.close()
    }

    private struct Sheeted: View {
        @Bindable var shown: Shown
        let board: KeyDeskTests.Demo, sheet: KeyDeskTests.Demo
        var body: some View {
            Color.gray.surfaceKeys(board.desk, board.source)
                .sheet(isPresented: $shown.sheet) { Color.white.frame(width: 240, height: 160).surfaceKeys(sheet.desk, sheet.source, kind: .modal) }
                .keyRoot(board.router)
        }
    }

    @Test func aSheetsSurfaceHasItsOwnWindowsKeys() async throws {
        let shown = Shown(), board = KeyDeskTests.Demo(attached: false), sheet = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Sheeted(shown: shown, board: board, sheet: sheet))
        defer { w.close() }
        await w.settle { board.desk.hears }
        shown.sheet = true
        await w.settle { w.window.attachedSheet != nil && sheet.desk.hears }
        await w.settle { board.desk.cover == .none }
        board.pass()
        let own = try #require(w.window.attachedSheet)
        await w.settle("(the sheet's window has the keys)") { !KeyRoot.isSwiftUIs(own.firstResponder) }
        // The sheet's surface is its own root, with a router of its own that the test cannot reach: its
        // "just arrived" moment is real time.
        await w.rest(400)
        #expect(sheet.desk.hears && board.desk.hears && board.desk.cover == .none, "two windows, two sets of keys")
        await w.press("a")
        #expect(board.ran == ["start a"] && sheet.ran.isEmpty, "typed in the main window")
        await w.press("a", in: own)
        #expect(board.ran == ["start a"] && sheet.ran == ["start a"], "typed in the sheet")
        await w.press("?", in: own)
        #expect(sheet.desk.sheet != nil && board.router.presenting == nil)
        shown.sheet = false
        await w.settle { w.window.attachedSheet == nil }
        await w.focused()
        await w.press("a")
        #expect(board.ran == ["start a", "start a"])
    }

    /// Typing in the palette builds no table of the surface under it, and redraws nothing of it.
    @Test func aLetterInThePaletteReadsNoFacts() async {
        @MainActor final class Reads { var n = 0 }
        let reads = Reads(), desk = KeyDesk(wait: { _ in }), router = KeyRouter()
        let source = KeySource([.surface(DemoKeys.self, facts: { reads.n += 1; return .init() }) { _, _ in }], commands: .init(run: { _ in nil }, ask: { _ in .failure(.init("no")) }))
        let w = KeyWindow(Color.gray.surfaceKeys(desk, source).keyRoot(router))
        defer { w.close() }
        await w.settle { desk.hears }
        await w.focused()
        await w.press(":")
        await w.settle { desk.palette != nil && w.editor != nil }
        let before = reads.n
        await w.type("fold")
        #expect(desk.palette?.text == "fold" && reads.n == before, "\(reads.n - before) reads")
    }

    // MARK: What isn't its own

    private final class Probe: NSView {}
    private struct ProbeView: NSViewRepresentable {
        func makeNSView(context: Context) -> Probe { Probe() }
        func updateNSView(_ view: Probe, context: Context) {}
    }

    /// A popup's ground is its root's, not the window's.
    @Test func aPopupLeavesTheSidebarBesideItsRootAlone() async {
        struct Screen: View {
            let shown: Shown
            let board: KeyDeskTests.Demo, popup: KeyDeskTests.Demo
            var body: some View {
                HStack(spacing: 0) {
                    ProbeView().frame(width: 200)
                    ZStack {
                        Color.gray.surfaceKeys(board.desk, board.source)
                        if shown.popup { Color.white.frame(width: 100, height: 100).surfaceKeys(popup.desk, popup.source, kind: .modal) }
                    }
                    .keyRoot(board.router)
                }
            }
        }
        let shown = Shown(), board = KeyDeskTests.Demo(attached: false), popup = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, board: board, popup: popup))
        defer { w.close() }
        func sidebar() -> Bool { w.host.layoutSubtreeIfNeeded(); return w.host.hitTest(NSPoint(x: 100, y: 300)) is Probe }
        await w.settle { board.desk.hears && sidebar() }
        #expect(sidebar())
        shown.popup = true
        await w.settle { popup.desk.hears }
        await w.turn()
        #expect(popup.desk.hears && sidebar())
    }

    final class Canvas: NSView {
        var got: [String] = []
        override var acceptsFirstResponder: Bool { true }
        override func keyDown(with event: NSEvent) { got.append(event.characters ?? "") }
    }
    private struct CanvasView: NSViewRepresentable {
        let canvas: Canvas
        func makeNSView(context: Context) -> Canvas { canvas }
        func updateNSView(_ view: Canvas, context: Context) {}
    }

    /// A terminal, a canvas: it has the keys because it was clicked; a
    /// surface that comes or goes beside it doesn't take them.
    @Test func aViewThatHasTheKeysKeepsThem() async {
        struct Screen: View {
            let shown: Shown
            let a: KeyDeskTests.Demo, b: KeyDeskTests.Demo
            let canvas: Canvas
            var body: some View {
                HStack {
                    CanvasView(canvas: canvas); Color.gray.surfaceKeys(a.desk, a.source)
                    if shown.popup { Color.white.surfaceKeys(b.desk, b.source).onAppear { shown.beside = true }.onDisappear { shown.beside = false } }
                }
                    .keyRoot(a.router)
            }
        }
        let shown = Shown(), a = KeyDeskTests.Demo(attached: false), b = KeyDeskTests.Demo(attached: false), canvas = Canvas()
        let w = KeyWindow(Screen(shown: shown, a: a, b: b, canvas: canvas))
        defer { w.close() }
        await w.settle { a.desk.hears }
        await w.held()
        w.window.makeFirstResponder(canvas)
        for open in [true, false] {
            shown.popup = open
            await w.settle { shown.beside == open }
            await w.turn()
            #expect(w.window.firstResponder === canvas)
            await w.press("a")
        }
        #expect(canvas.got == ["a", "a"] && a.ran.isEmpty && b.ran.isEmpty, "\(canvas.got) \(a.ran) \(b.ran)")
    }

    // MARK: The notice

    @Test func aNoticeGoesWithTheNextPressWhateverItIsAndTakesNoClicks() async {
        struct Screen: View {
            let shown: Shown
            let a: KeyDeskTests.Demo, b: KeyDeskTests.Demo
            var body: some View {
                ZStack { ProbeView().surfaceKeys(a.desk, a.source); if shown.popup { Color.white.frame(width: 50, height: 50).surfaceKeys(b.desk, b.source, kind: .modal) } }
                    .keyRoot(a.router)
            }
        }
        let shown = Shown(), a = KeyDeskTests.Demo(attached: false), b = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, a: a, b: b))
        defer { w.close() }
        await w.settle { a.desk.hears }
        await w.focused()
        await w.press("X")
        #expect(a.desk.notice == "nothing is running")
        w.host.layoutSubtreeIfNeeded()
        #expect(w.host.hitTest(NSPoint(x: 400, y: w.host.isFlipped ? 590 : 10)) is Probe, "the footer under it takes the click")
        await w.click(x: 300, y: 300)
        #expect(a.desk.notice == nil, "a press of the mouse")
        await w.press("X")
        shown.popup = true
        await w.settle { b.desk.hears }
        #expect(a.desk.notice == nil, "another surface came")
        shown.popup = false
        await w.settle { a.desk.hears }
        await w.press("X")
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: w.window)
        await w.rest()
        #expect(a.desk.notice == nil, "the window lost the keys")
    }

    // MARK: VoiceOver

    /// What is covered, by a popup inside it or an overlay, is out of VoiceOver's reach.
    @Test func voiceOverFindsOnlyWhatIsInFront() async {
        struct Screen: View {
            let shown: Shown
            let parent: KeyDeskTests.Demo, child: KeyDeskTests.Demo
            var body: some View {
                ZStack {
                    Button("Parent") {}.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    if shown.popup { Button("Child") {}.frame(width: 100, height: 100).surfaceKeys(child.desk, child.source, kind: .modal) }
                }
                .surfaceKeys(parent.desk, parent.source).keyRoot(parent.router)
            }
        }
        AXWords.on(true)
        defer { AXWords.on(false) }
        let shown = Shown(), parent = KeyDeskTests.Demo(attached: false), child = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, parent: parent, child: child))
        defer { w.close() }
        await w.settle { parent.desk.hears && AXWords.of(w.host).contains("Parent") }
        #expect(AXWords.of(w.host).contains("Parent"))
        shown.popup = true
        await w.settle { child.desk.hears && AXWords.of(w.host).contains("Child") }
        var words = AXWords.of(w.host)
        #expect(words.contains("Child") && !words.contains("Parent"), "\(words)")
        child.desk.ask(child.destroy())
        await w.settle { AXWords.of(w.host).contains("Delete LUNA-1?") }
        words = AXWords.of(w.host)
        #expect(words.contains("Delete LUNA-1?") && !words.contains("Parent") && !words.contains("Child"), "\(words)")
    }
}
