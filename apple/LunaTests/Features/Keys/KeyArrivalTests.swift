import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What opens by itself (an answer come back, a popup of its own) while
/// someone types or has just pressed a key: the next letter is theirs.
@MainActor
@Suite(.serialized, .tags(.ui))
struct KeyArrivalTests {
    @Observable @MainActor final class Shown {
        var popup = false
        var field = true
        var focus = false
        var disabled = false
        var sheet = false
        var value = ""
    }

    private struct Screen: View {
        @Bindable var shown: Shown
        let demo: KeyDeskTests.Demo
        var popup: KeyDeskTests.Demo?
        @FocusState private var focused: Bool
        var body: some View {
            ZStack {
                VStack(spacing: 0) {
                    if shown.field { TextField("Find", text: $shown.value).focused($focused).frame(height: 30) }
                    Button("Delete") { demo.desk.ask(demo.destroy()) }.buttonStyle(.plain).frame(width: 300, height: 100).contentShape(.rect)
                    Color.gray
                }
                .surfaceKeys(demo.desk, demo.source)
                if shown.popup, let popup { Color.white.frame(width: 100, height: 100).surfaceKeys(popup.desk, popup.source, kind: .modal) }
            }
            .keyRoot(demo.router)
            .onChange(of: shown.focus) { _, f in focused = f }
        }
    }

    /// A screen on, its field with the cursor and "da" typed in it.
    private func typing(popup: KeyDeskTests.Demo? = nil) async -> (KeyWindow, Shown, KeyDeskTests.Demo) {
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Screen(shown: shown, demo: demo, popup: popup))
        await w.settle { demo.desk.hears }
        await w.held()
        shown.focus = true
        await w.settle { w.editor != nil }
        await w.type("da")
        return (w, shown, demo)
    }

    private func coverage(_ demo: KeyDeskTests.Demo) -> KeyPrompt {
        KeyPrompt(KeyDeskTests.ticket, question: "Excuse which?", verb: "Approve", accepts: .yOrReturn,
                  body: .rows(.init(rows: [.init(id: "c1", title: "One", chosen: 1), .init(id: "c2", title: "Two")])), stillValid: { _ in true }) { _, r in
            demo.answers.append("\(r.ticked)")
        }
    }

    // MARK: While a field has the cursor

    @Test func aPromptThatOpensItselfLeavesTheLettersInTheField() async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        demo.desk.ask(demo.destroy())
        await w.type("y")
        #expect(shown.value == "day" && demo.answers.isEmpty && demo.desk.prompt != nil, "\(shown.value) \(demo.answers)")
        demo.pass()
        await w.type("yn")
        #expect(shown.value == "dayyn" && demo.answers.isEmpty && demo.desk.prompt != nil, "however long after: the field keeps the cursor")
        await w.press("esc")
        #expect(demo.desk.prompt != nil && w.editor == nil, "esc gives the prompt the keys \(demo.router.parked) \(String(describing: w.window.firstResponder))")
        await w.press("y")
        #expect(demo.answers.isEmpty, "not the letter that came with it")
        demo.pass()
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"] && shown.value == "dayyn")
    }

    @Test func aClickOnItGivesItTheKeysAtOnce() async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        demo.desk.ask(demo.destroy())
        await w.settle("(its card is drawn)") { demo.router.cardMark?.window === w.window }
        // Its card, off its buttons.
        await w.click(x: 400, y: 315)
        #expect(w.editor == nil && demo.desk.prompt != nil)
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"] && shown.value == "da")
    }

    @Test func aDeleteClickedWhileTypingTakesYAtOnce() async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        await w.click(x: 400, y: 520)
        #expect(demo.desk.prompt != nil)
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"] && shown.value == "da", "\(shown.value)")
    }

    /// `a` answered 409 coverage_gaps a moment later, the user back in a field.
    @Test func aCoveragePickerThatComesBackIsNotTickedNorAnswered() async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        demo.desk.ask(coverage(demo))
        await w.press("a", "space", "j", "enter")
        #expect(demo.answers.isEmpty && demo.desk.prompt != nil)
        #expect(shown.value.hasPrefix("daa"))
        guard case .rows(let rows)? = demo.desk.prompt?.body else { return }
        #expect(rows.cursor == 0 && rows.rows.map(\.chosen) == [1, 0])
    }

    @Test func wordsAskedAndAPaletteOpenedByThemselvesTakeNoLetters() async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        demo.desk.ask(demo.words("draft"))
        await w.settle("(it waits)") { demo.router.parked }
        await w.type("x")
        #expect(shown.value == "dax" && demo.desk.promptText == "draft")
        await w.press("esc")
        await w.settle("(the prompt's field has the cursor)") { demo.router.cursorIsOverlays(w.window) }
        demo.pass()
        await w.type("!")
        #expect(demo.desk.promptText == "draft!" && shown.value == "dax")
        demo.desk.close()
        shown.focus = false
        await w.turn()
        shown.focus = true
        await w.settle { w.editor != nil }
        demo.desk.openPalette(text: "dup ")
        await w.settle("(it waits)") { demo.router.parked }
        await w.type("z")
        #expect(demo.desk.palette?.text == "dup " && shown.value.contains("z"))
    }

    @Test func aPopupThatOpensItselfLeavesTheLettersInTheField() async {
        let popup = KeyDeskTests.Demo(attached: false)
        let (w, shown, demo) = await typing(popup: popup)
        defer { w.close() }
        shown.popup = true
        await w.settle { popup.desk.cover == .none && demo.desk.cover == .other }
        await w.settle("(it waits)") { demo.router.parked }
        await w.type("ad")
        #expect(shown.value == "daad" && popup.ran.isEmpty && popup.desk.overlay == nil, "\(shown.value) \(popup.ran)")
        await w.press("esc")
        demo.pass()
        await w.press("a")
        #expect(popup.ran == ["start a"] && shown.value == "daad")
    }

    /// While it waits, a click anywhere but its card gives the surface nothing.
    @Test(arguments: [(400.0, 585.0), (400, 60), (700, 400), (40, 300)]) func aClickOffItsCardLeavesTheCursorWhereItIs(_ x: Double, _ y: Double) async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        for prompt in [demo.destroy(), demo.words("draft")] {
            demo.desk.ask(prompt)
            await w.settle("(it waits)") { demo.router.parked }
            let held = shown.value
            await w.click(x: x, y: y)
            await w.turn()
            await w.type("ad")
            #expect(shown.value == held + "ad" && demo.ran.isEmpty && demo.answers.isEmpty && demo.desk.promptText != "draftad", "\(shown.value) \(demo.ran)")
            #expect(w.editor != nil)
            demo.desk.close()
            await w.settle("(the field has the cursor back)") { w.editor != nil && demo.desk.prompt == nil }
        }
    }

    @Test func aClickBesideAPopupThatOpenedItselfLeavesTheCursorWhereItIs() async {
        let popup = KeyDeskTests.Demo(attached: false)
        let (w, shown, demo) = await typing(popup: popup)
        defer { w.close() }
        shown.popup = true
        await w.settle { demo.desk.cover == .other }
        await w.settle("(it waits)") { demo.router.parked }
        await w.click(x: 100, y: 200)
        await w.type("a")
        #expect(shown.value == "daa" && popup.ran.isEmpty && demo.ran.isEmpty)
        await w.click(x: 400, y: 300)
        await w.settle { w.editor == nil }
        await w.press("a")
        #expect(popup.ran == ["start a"] && shown.value == "daa", "on the popup: it has the keys")
    }

    /// Another field, and a sidebar outside the root, clicked while a prompt waits.
    @Test func aClickInAnotherFieldOrTheSidebarRunsNothing() async {
        struct Wide: View {
            @Bindable var shown: Shown
            let demo: KeyDeskTests.Demo
            @State private var second = ""
            @FocusState private var focused: Bool
            var body: some View {
                HStack(spacing: 0) {
                    Button { shown.disabled.toggle() } label: { Color.blue }.buttonStyle(.plain).frame(width: 200)
                    VStack(spacing: 0) {
                        TextField("Find", text: $shown.value).focused($focused).frame(height: 30)
                        TextField("Other", text: $second).frame(height: 30)
                        Color.gray
                    }
                    .surfaceKeys(demo.desk, demo.source).keyRoot(demo.router)
                }
                .onChange(of: shown.focus) { _, f in focused = f }
            }
        }
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Wide(shown: shown, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        await w.held()
        shown.focus = true
        await w.settle { w.editor != nil }
        await w.type("da")
        demo.desk.ask(demo.destroy())
        await w.settle("(it waits)") { demo.router.parked }
        await w.click(x: 600, y: 555)
        await w.type("ad")
        #expect(demo.ran.isEmpty && demo.answers.isEmpty && w.editor != nil)
        demo.desk.ask(demo.destroy())
        await w.settle("(it waits)") { demo.router.parked }
        for _ in 0..<3 where !shown.disabled { await w.click(x: 100, y: 300); await w.settle { shown.disabled || w.editor != nil } }
        #expect(shown.disabled, "the sidebar is its own")
        await w.type("ay")
        #expect(demo.ran.isEmpty && demo.answers.isEmpty && demo.desk.prompt != nil && w.editor != nil)
    }

    // MARK: A press elsewhere

    /// Delete picked in a popover, the field under it with the cursor: asked for.
    @Test func aDeletePickedInAPopoverTakesYAtOnce() async throws {
        struct Pop: View {
            @Bindable var shown: Shown
            let demo: KeyDeskTests.Demo
            var body: some View {
                VStack {
                    TextField("Find", text: $shown.value)
                    Color.gray
                    Text("here").popover(isPresented: $shown.sheet) {
                        Button { shown.sheet = false; demo.desk.ask(demo.destroy()) } label: { Color.white.frame(width: 200, height: 100) }.buttonStyle(.plain)
                    }
                }
                .surfaceKeys(demo.desk, demo.source).keyRoot(demo.router)
            }
        }
        let shown = Shown(), demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Pop(shown: shown, demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        shown.sheet = true
        await w.settle { w.window.childWindows?.first?.isVisible == true }
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields($0) } }
        w.window.makeFirstResponder(fields(w.host).first { $0.isEditable })
        await w.settle { w.editor != nil }
        let popover = try #require(w.window.childWindows?.first)
        for _ in 0..<4 where demo.desk.prompt == nil {
            await w.click(x: popover.frame.width / 2, y: popover.frame.height / 2, in: popover)
            await w.settle { demo.desk.prompt != nil }
        }
        #expect(demo.desk.prompt != nil && !demo.router.parked)
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"] && shown.value == "")
    }

    /// A menu's pick is a press too.
    @Test func aDeletePickedInAMenuIsAPress() async {
        let (w, _, demo) = await typing()
        defer { w.close() }
        NotificationCenter.default.post(name: NSMenu.didSendActionNotification, object: NSMenu())
        demo.desk.ask(demo.destroy())
        await w.settle("(the prompt takes the cursor)") { w.editor == nil }
        #expect(!demo.router.parked && w.editor == nil)
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"])
    }

    // MARK: With no field

    @Test func aPromptThatOpensItselfRightAfterAKeyTakesNoAnswerForAMoment() async {
        let (w, _, demo) = await typing()
        defer { w.close() }
        demo.desk.refocus()
        await w.focused()
        await w.press("j")
        demo.desk.ask(demo.destroy())
        await w.press("y")
        #expect(demo.answers.isEmpty && demo.desk.prompt != nil)
        await w.press("y", "n")
        #expect(demo.desk.prompt != nil && demo.answers.isEmpty, "a burst is one")
        demo.pass()
        await w.press("y")
        #expect(demo.answers == ["delete LUNA-1"])
    }

    @Test func aKeyThatOpensAPromptOrAPopupIsFollowedAtOnce() async {
        let popup = KeyDeskTests.Demo(attached: false)
        let (w, shown, demo) = await typing(popup: popup)
        defer { w.close() }
        demo.desk.refocus()
        await w.focused()
        await w.press("d", "y")
        #expect(demo.answers == ["delete LUNA-1"])
        demo.onRun = { if $0 == .start { shown.popup = true } }
        await w.press("a")
        await w.settle { popup.desk.hears }
        await w.press("a")
        #expect(popup.ran == ["start a"])
    }

    // MARK: The overlay's own field

    @Test func theOverlaysFieldHasTheCursorBackWhenOneUnderItTakesIt() async {
        let (w, shown, demo) = await typing()
        defer { w.close() }
        demo.desk.refocus()
        await w.focused()
        await w.press(":")
        await w.settle { w.editor != nil }
        await w.type("fo")
        let called = demo.router.fieldCalls
        shown.focus = false
        await w.turn()
        shown.focus = true
        await w.settle("(the palette's field has the cursor back)") { demo.router.fieldCalls > called && demo.router.cursorIsOverlays(w.window) }
        await w.type("ld")
        #expect(demo.desk.palette?.text == "fold" && shown.value == "da", "\(demo.desk.palette?.text ?? "-") \(shown.value)")
    }

    @Test func aClickInTheFieldPutsTheStopAway() async {
        let (w, _, demo) = await typing()
        defer { w.close() }
        demo.router.tabReachesButtons = { true }
        demo.desk.refocus()
        await w.focused()
        demo.onRun = { if $0 == .start { demo.desk.ask(demo.words("why")) } }
        await w.press("a")
        await w.settle { w.editor != nil && demo.desk.prompt != nil }
        await w.press("tab")
        #expect(demo.desk.stop == .cancel && w.editor == nil)
        func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap { fields($0) } }
        w.window.makeFirstResponder(fields(w.host).last { $0.isEditable })
        await w.settle { w.editor != nil && demo.desk.stop == nil }
        #expect(demo.desk.stop == nil && w.editor != nil)
        await w.type(" ")
        #expect(demo.desk.prompt != nil, "a space typed, not Cancel pressed")
    }

    // MARK: Before and beside

    @Test func whatIsAskedAsAScreenAppearsOpensOnceItIsOn() async {
        struct Early: View {
            let demo: KeyDeskTests.Demo
            var body: some View {
                Color.gray.surfaceKeys(demo.desk, demo.source).onAppear { demo.desk.ask(demo.destroy()); demo.desk.ask(demo.words()) }.keyRoot(demo.router)
            }
        }
        let demo = KeyDeskTests.Demo(attached: false)
        let w = KeyWindow(Early(demo: demo))
        defer { w.close() }
        await w.settle { demo.desk.prompt != nil }
        #expect(demo.desk.prompt?.question == "Delete LUNA-1?", "the first, once")
    }

    /// A press on a surface's own empty ground gives it the keys.
    @Test func aPressOnEmptyGroundTakesTheKeys() async {
        struct Beside: View {
            let demo: KeyDeskTests.Demo
            let canvas: KeyRootTests.Canvas
            let pressed: Binding<Int>
            var body: some View { HStack(spacing: 0) { CanvasView(canvas: canvas).frame(width: 300)
                    VStack(spacing: 0) { Color.gray; Button { pressed.wrappedValue += 1 } label: { Color.white }.buttonStyle(.plain).frame(height: 100) }
                        .surfaceKeys(demo.desk, demo.source) }.keyRoot(demo.router) }
        }
        let demo = KeyDeskTests.Demo(attached: false), canvas = KeyRootTests.Canvas()
        var pressed = 0
        let w = KeyWindow(Beside(demo: demo, canvas: canvas, pressed: Binding(get: { pressed }, set: { pressed = $0 })))
        defer { w.close() }
        await w.settle { demo.desk.hears }
        await w.held()
        w.window.makeFirstResponder(canvas)
        await w.press("a")
        for _ in 0..<4 where pressed == 0 {
            await w.click(x: 600, y: 40)
            await w.settle { pressed > 0 }
        }
        #expect(pressed > 0 && w.window.firstResponder === canvas, "a button's press is the button's")
        for _ in 0..<4 where w.window.firstResponder === canvas {
            await w.click(x: 600, y: 300)
            await w.settle { w.window.firstResponder !== canvas }
        }
        await w.press("a")
        #expect(canvas.got == ["a"] && demo.ran == ["start a"], "\(canvas.got) \(demo.ran) \(String(describing: w.window.firstResponder))")
    }

    private struct CanvasView: NSViewRepresentable {
        let canvas: KeyRootTests.Canvas
        func makeNSView(context: Context) -> KeyRootTests.Canvas { canvas }
        func updateNSView(_ view: KeyRootTests.Canvas, context: Context) {}
    }

    private final class EnabledView: NSView { var on = true }
    private struct Enabled: NSViewRepresentable {
        let view: EnabledView
        func makeNSView(context: Context) -> EnabledView { view }
        func updateNSView(_ view: EnabledView, context: Context) { view.on = context.environment.isEnabled }
    }

    @Test(arguments: [true, false]) func aPopupHonoursADisabledBetweenItAndItsSurface(_ disabled: Bool) async {
        struct Nested: View {
            let shown: Shown
            let parent: KeyDeskTests.Demo, child: KeyDeskTests.Demo
            let disabled: Bool
            let parents: EnabledView, childs: EnabledView
            var body: some View {
                ZStack {
                    Enabled(view: parents)
                    if shown.popup {
                        VStack { Enabled(view: childs).frame(width: 80, height: 80).surfaceKeys(child.desk, child.source, kind: .modal) }.disabled(disabled)
                    }
                }
                .surfaceKeys(parent.desk, parent.source).keyRoot(parent.router)
            }
        }
        let shown = Shown(), parent = KeyDeskTests.Demo(attached: false), child = KeyDeskTests.Demo(attached: false)
        let a = EnabledView(), b = EnabledView()
        let w = KeyWindow(Nested(shown: shown, parent: parent, child: child, disabled: disabled, parents: a, childs: b))
        defer { w.close() }
        await w.settle { parent.desk.hears }
        await w.focused()
        shown.popup = true
        await w.settle { child.desk.hears && !a.on }
        await w.turn()
        #expect(!a.on && b.on == !disabled)
    }

    /// Its own flag, set while it is open: off, it hears nothing and opens nothing.
    @Test func aPopupsOwnFlagIsHonouredWhileItIsOpen() async {
        struct Nested: View {
            let shown: Shown
            let parent: KeyDeskTests.Demo, child: KeyDeskTests.Demo
            let parents: EnabledView, childs: EnabledView
            var body: some View {
                ZStack {
                    Enabled(view: parents)
                    if shown.popup {
                        Enabled(view: childs).frame(width: 80, height: 80).surfaceKeys(child.desk, child.source, kind: .modal, enabled: !shown.disabled)
                    }
                }
                .surfaceKeys(parent.desk, parent.source).keyRoot(parent.router)
            }
        }
        let shown = Shown(), parent = KeyDeskTests.Demo(attached: false), child = KeyDeskTests.Demo(attached: false)
        let a = EnabledView(), b = EnabledView()
        let w = KeyWindow(Nested(shown: shown, parent: parent, child: child, parents: a, childs: b))
        defer { w.close() }
        await w.settle { parent.desk.hears }
        await w.focused()
        shown.popup = true
        await w.settle { child.desk.hears && !a.on }
        await w.focused()
        parent.pass()
        await w.press("a")
        #expect(b.on && !a.on && child.ran == ["start a"])
        shown.disabled = true
        await w.settle { !b.on }
        await w.press("a")
        #expect(!b.on && !a.on && child.ran == ["start a"] && !child.desk.ask(child.destroy()) && !child.desk.fire(child.desk.table.footer(1)[0]))
        shown.disabled = false
        await w.settle { b.on }
        await w.press("a")
        #expect(b.on && !a.on && child.ran == ["start a", "start a"])
    }

    /// Two surfaces in one sheet, one inside the other: one window, one set of keys.
    @Test func twoSurfacesInOneSheetShareItsRoot() async throws {
        struct Sheeted: View {
            @Bindable var shown: Shown
            let board: KeyDeskTests.Demo, outer: KeyDeskTests.Demo, inner: KeyDeskTests.Demo
            var body: some View {
                Color.gray.surfaceKeys(board.desk, board.source)
                    .sheet(isPresented: $shown.sheet) {
                        VStack { Color.white; Color.red.surfaceKeys(inner.desk, inner.source) }.frame(width: 240, height: 200)
                            .surfaceKeys(outer.desk, outer.source)
                    }
                    .keyRoot(board.router)
            }
        }
        let shown = Shown(), board = KeyDeskTests.Demo(attached: false), outer = KeyDeskTests.Demo(attached: false), inner = KeyDeskTests.Demo(attached: false)
        var said: [String] = []
        let report = KeyRootClash.report, after = KeyRootClash.after
        KeyRootClash.report = { said.append($0) }
        KeyRootClash.after = 0
        defer { KeyRootClash.report = report; KeyRootClash.after = after }
        let w = KeyWindow(Sheeted(shown: shown, board: board, outer: outer, inner: inner))
        defer { w.close() }
        await w.settle { board.desk.hears }
        shown.sheet = true
        await w.settle { w.window.attachedSheet != nil && (inner.desk.hears || outer.desk.hears) }
        // The sheet's surfaces are their own root, with a router of its own that the test cannot reach:
        // its "just arrived" moment is real time.
        await w.rest(400)
        let own = try #require(w.window.attachedSheet)
        #expect(said.isEmpty, "\(said)")
        #expect(inner.desk.hears != outer.desk.hears, "one hears, of two that share")
        await w.press("a", in: own)
        #expect(inner.ran.count + outer.ran.count == 1 && board.ran.isEmpty)
        shown.sheet = false
        await w.settle { w.window.attachedSheet == nil }
    }
}
