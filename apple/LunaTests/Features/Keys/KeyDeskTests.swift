import Foundation
import Observation
import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A surface's keys, live: what a press does through the table, the chord,
/// the overlays and the prompts, with everything that ran written down.
@MainActor
struct KeyDeskTests {
    static let ticket = TicketTarget(id: "t1", name: "LUNA-1", seq: 7)

    @MainActor final class Demo {
        var facts = DemoKeys.Facts()
        var ran: [String] = []
        /// What was answered, by its verb.
        var answers: [String] = []
        var commands: [PaletteCommand] = []
        var problem: PaletteProblem?
        /// A command of no risk does this besides.
        var onCommand: ((PaletteCommand) -> PaletteProblem?)?
        var onRun: ((DemoKeys.Action) -> Void)?
        /// Whether what a prompt was opened on still holds.
        var still = true
        /// What the destructive keys ask: a test hands in a wrong one.
        lazy var deletePrompt: KeyPrompt? = destroy()
        let router = KeyRouter()
        let desk = KeyDesk(wait: { _ in })
        private(set) lazy var source = KeySource([
            .surface(DemoKeys.self, facts: { [unowned self] in facts }) { [unowned self] action, stroke in
                ran.append("\(action) \(stroke.keycap)")
                onRun?(action)
            } prompt: { [unowned self] action in action == .approve ? approve() : deletePrompt },
            .surface(DemoViews.self, facts: { true }) { [unowned self] action, _ in ran.append("\(action)") },
        ], commands: .init(run: { [unowned self] in commands.append($0); return onCommand?($0) ?? problem },
                           ask: { [unowned self] command in
                               if let problem { return .failure(problem) }
                               return .success(command.risk == .destructive ? deletePrompt ?? approve() : approve())
                           }))
        var token: KeyRouter.Token?
        var clock = Date(timeIntervalSince1970: 0)
        private static var kept: [Demo] = []

        /// How far a window test has moved the router's clock on, to let "just arrived" pass without waiting.
        private var passed: TimeInterval = 0

        init(attached: Bool = true) {
            router.announce = { _ in }
            // Keys pressed by these tests are a second apart.
            if attached { router.now = { [unowned self] in clock } } else { router.now = { [unowned self] in Date().addingTimeInterval(passed) } }
            // A window's last draw can outlive the test that closed it.
            Self.kept.append(self)
            if attached { token = desk.attach(to: router, source) }
        }

        func detach() { if let token { desk.detach(token) }; token = nil }

        /// A moment later, as the router sees it: what it holds back for a moment is over.
        func pass(_ seconds: TimeInterval = 1) { passed += seconds }

        func destroy() -> KeyPrompt {
            .destroy(KeyDeskTests.ticket, question: "Delete LUNA-1?", verb: "Delete", as: nil, stillValid: { [unowned self] _ in still }) { [unowned self] t in
                answers.append("delete \(t.name)")
            }
        }

        func approve() -> KeyPrompt {
            .approve(GateTarget(ticket: KeyDeskTests.ticket, gate: "g1", kind: "plan"), question: "Approve the plan of LUNA-1?", as: nil,
                     stillValid: { [unowned self] _ in still }) { [unowned self] g in answers.append("approve \(g.gate)") }
        }

        func words(_ value: String = "") -> KeyPrompt {
            KeyPrompt(KeyDeskTests.ticket, question: "Send LUNA-1 back", verb: "Send back", accepts: .yOrReturn,
                      body: .text(.init(value: value, hint: "Why; the stage reads it", needed: "Say why it goes back")), stillValid: { _ in true }) { [unowned self] _, reply in
                answers.append("\(reply)")
            }
        }

        /// Types keys as they are written: "a", "enter".
        @discardableResult func press(_ keys: String...) -> Bool {
            keys.reduce(false) { _, k in
                clock += 1
                guard case .one(let s)? = KeySequence.parse(k)?.first else { return false }
                return router.take(KeyInput(s), typing: false)
            }
        }
    }

    // MARK: Keys

    @Test func aKeyRunsItsAction() {
        let d = Demo()
        #expect(d.press("a"))
        #expect(d.press("3"))
        #expect(d.press("F"))
        #expect(d.ran == ["start a", "jump 3", "floor"])
        #expect(!d.press("Q"), "not registered: the window's")
        #expect(!d.press("esc"), "esc is nobody's here: it stays the window's")
    }

    @Test func anOffKeySaysWhyAndTheNextPressLetsItGo() {
        let d = Demo()
        #expect(d.press("X"))
        #expect(d.ran.isEmpty && d.desk.notice == "nothing is running")
        d.press("j")
        #expect(d.desk.notice == nil)
    }

    @Test func aPrefixWaitsShowsItsStripAndRunsItsSecondKey() async {
        let d = Demo()
        #expect(d.press("g"))
        #expect(d.desk.strip == nil)
        await d.desk.stripDelay?.value
        #expect(d.desk.strip?.map(\.key) == ["g", "s", "r"])
        #expect(d.press("s"))
        #expect(d.ran == ["byStage s"] && d.desk.strip == nil)
        d.press("z", "a")
        #expect(d.ran == ["byStage s"], "z then a is nothing, not start")
        d.press("g"); d.press("esc")
        #expect(d.desk.chord.prefix == nil)
        d.press("g", "q")
        #expect(d.desk.notice == "gq is not a key here: gg, gs, gr")
    }

    @Test func aRowFiredAFieldTakenOrTheWindowLeftEndsASequence() {
        let d = Demo()
        for end in [{ _ = d.desk.fire(d.desk.table.footer(1)[0]) }, { d.router.lostKeys() }, { d.desk.ask(d.words()); d.desk.close() }] {
            d.press("g")
            #expect(d.desk.chord.prefix != nil)
            end()
            #expect(d.desk.chord.prefix == nil)
        }
    }

    // MARK: Prompts

    @Test func aDestructiveKeyAsksAndOnlyYAnswers() {
        let d = Demo()
        d.press("d")
        #expect(d.desk.prompt != nil && d.ran.isEmpty)
        d.press("enter", "d", "a", "space")
        #expect(d.answers.isEmpty && d.desk.prompt != nil, "↩ is inert, and so is every key of the board")
        d.press("n")
        #expect(d.desk.prompt == nil && d.answers.isEmpty)
        d.press("d", "y")
        #expect(d.answers == ["delete LUNA-1"])
        #expect(d.desk.prompt == nil)
        d.press("y")
        #expect(d.answers.count == 1)
    }

    @Test func tabStaysInsideWhatIsOpen() {
        let d = Demo()
        d.router.tabReachesButtons = { false }
        for open in ["x", "d"] {
            d.press(open)
            #expect(d.press("tab") && d.press("shift+tab"), "never out to what is under it")
            #expect(d.desk.overlay != nil && d.desk.stop == nil)
            d.desk.close()
        }
    }

    /// With Full Keyboard Access: ⇥ walks the buttons, space presses one, ↩ never destroys.
    @Test func tabWalksThePromptsButtonsWhereItReachesThem() {
        let d = Demo()
        d.router.tabReachesButtons = { true }
        d.press("d", "tab")
        #expect(d.desk.stop == .cancel)
        d.press("tab", "enter")
        #expect(d.desk.stop == .verb && d.answers.isEmpty && d.desk.prompt != nil, "↩ on Delete destroys nothing")
        d.press("shift+tab")
        #expect(d.desk.stop == .cancel)
        d.press("enter")
        #expect(d.desk.prompt == nil && d.answers.isEmpty, "↩ on Cancel cancels")
        d.press("d")
        #expect(d.desk.stop == nil, "a new prompt starts over")
        d.press("tab", "tab", "space")
        #expect(d.answers.isEmpty && d.desk.prompt != nil, "nor space: y or a click")
        d.press("shift+tab", "space")
        #expect(d.answers.isEmpty && d.desk.prompt == nil, "space presses Cancel")
        // A gate: ↩ on Cancel is Cancel's, not the gate's.
        d.facts.state = .gate
        d.press("a", "tab", "enter")
        #expect(d.answers.isEmpty && d.desk.prompt == nil)
        d.press("a", "tab", "tab", "space")
        #expect(d.answers == ["approve g1"], "space presses a verb ↩ may answer")
        // Words: past the field the letters are not typed, and back in it they are.
        d.desk.ask(d.words("why"))
        #expect(d.desk.overlayHasField)
        d.desk.promptTake(KeyInput(KeyStroke(.tab)))
        #expect(d.desk.stop == .cancel && !d.desk.overlayHasField)
        d.press("tab", "tab")
        #expect(d.desk.stop == nil && d.desk.overlayHasField)
        d.press("y")
        #expect(d.desk.prompt != nil)
    }

    @Test func aGateTakesReturn() {
        let d = Demo()
        d.facts.state = .gate
        d.press("a")
        #expect(d.answers.isEmpty)
        d.press("enter")
        #expect(d.answers.count == 1)
    }

    /// A destructive key with no prompt, or one ↩ could answer, does nothing.
    @Test func aDestructiveKeyNeverRunsWithoutItsOwnPrompt() {
        let d = Demo()
        for wrong in [nil, d.approve(), d.words("because")] {
            d.deletePrompt = wrong
            d.press("d")
            #expect(d.desk.notice == "Can't ask about that here")
            d.press("y", "enter")
            #expect(d.ran.isEmpty && d.answers.isEmpty && d.desk.prompt == nil)
        }
    }

    @Test func whatMovedOnIsNotAnswered() {
        let d = Demo()
        d.press("d")
        d.still = false
        d.press("y")
        #expect(d.answers.isEmpty && d.desk.prompt == nil)
        #expect(d.desk.notice == "LUNA-1 moved on; nothing was sent")
    }

    /// Asked before its view is on: the first waits for it, the next is refused, and one too late says so.
    @Test func whatIsAskedBeforeItsViewIsOnWaitsForIt() {
        let d = Demo(attached: false)
        #expect(d.desk.ask(d.destroy()) && !d.desk.ask(d.words()) && !d.desk.openPalette())
        #expect(d.desk.overlay == nil)
        d.token = d.desk.attach(to: d.router, d.source)
        #expect(d.desk.prompt?.question == "Delete LUNA-1?")
        d.detach()
        #expect(d.desk.fire(d.source.table.footer(1)[0]))
        d.desk.attach(to: d.router, d.source)
        #expect(d.ran == ["start a"])
    }

    /// What opens by itself right after a key answers to none for a moment, and a burst starts it again.
    @Test func aPromptThatOpensItselfAfterAKeyIsNotAnsweredByTheNext() {
        let d = Demo()
        func key(_ k: String, after: TimeInterval) { d.clock += after - 1; d.press(k) }
        d.press("j")
        d.clock += 0.2
        d.desk.ask(d.destroy())
        key("y", after: 0.3)
        key("y", after: 0.3)
        key("esc", after: 0.3)
        #expect(d.answers.isEmpty && d.desk.prompt != nil)
        key("y", after: 0.4)
        #expect(d.answers == ["delete LUNA-1"])
        d.clock += 5
        d.desk.ask(d.destroy())
        key("y", after: 0.05)
        #expect(d.answers.count == 1 && d.desk.prompt != nil, "nor with no key for a while: it was not asked for")
        key("y", after: 0.4)
        #expect(d.answers.count == 2)
        d.press("d")
        key("y", after: 0.05)
        #expect(d.answers.count == 3, "a key opened it")
    }

    /// A prompt an answer opens is not what the press asked for: a y pressed twice answers one.
    @Test func aPromptOpenedByAnAnswerIsNotAnsweredWithIt() {
        let d = Demo()
        let next = KeyPrompt.destroy(Self.ticket, question: "And its worktree?", verb: "Remove", as: nil, stillValid: { _ in true }) { _ in d.answers.append("worktree") }
        d.deletePrompt = KeyPrompt.destroy(Self.ticket, question: "Delete LUNA-1?", verb: "Delete", as: nil, stillValid: { _ in true }) { _ in
            d.answers.append("delete")
            d.desk.ask(next)
        }
        d.press("d")
        d.clock -= 0.95; d.press("y")
        d.clock -= 0.95; d.press("y")
        #expect(d.answers == ["delete"] && d.desk.prompt?.question == "And its worktree?")
        d.press("y")
        #expect(d.answers == ["delete", "worktree"])
        // By its button too.
        d.desk.ask(d.deletePrompt!)
        d.router.clicked()
        d.desk.answerPrompt(shown: d.desk.prompt!)
        d.clock -= 0.95; d.press("y")
        #expect(d.answers == ["delete", "worktree", "delete"])
        d.press("y")
        // One after another, on their own, with nothing pressed.
        d.desk.close()
        d.clock += 5
        d.desk.ask(d.destroy()); d.desk.close(); d.desk.ask(next)
        let before = d.answers.count
        d.clock -= 0.95; d.press("y")
        #expect(d.answers.count == before)
    }

    @Test func theButtonAnswersOnlyThePromptItWasDrawnFor() throws {
        let d = Demo()
        d.desk.ask(d.words("some words"))
        let shown = try #require(d.desk.prompt)
        d.desk.promptText = "other words"
        d.desk.answerPrompt(shown: shown)
        #expect(d.answers.isEmpty, "it changed under the click")
        d.desk.close()
        d.desk.ask(d.destroy())
        d.desk.answerPrompt(shown: shown)
        d.desk.cancelPrompt(shown: shown)
        #expect(d.answers.isEmpty && d.desk.prompt != nil, "another prompt")
        d.desk.answerPrompt(shown: try #require(d.desk.prompt))
        #expect(d.answers == ["delete LUNA-1"])
    }

    @Test func nothingReplacesAnOpenPromptOrWhatIsBeingTyped() {
        let d = Demo()
        #expect(d.desk.ask(d.words("long words")))
        #expect(!d.desk.ask(d.destroy()) && !d.desk.openPalette(text: ":dup "))
        #expect(d.desk.promptText == "long words" && d.desk.notice == "Answer what is open first")
        d.desk.close()
        d.press(":")
        d.desk.type("dup")
        #expect(!d.desk.ask(d.destroy()) && d.desk.palette?.text == "dup")
        d.desk.close()
        d.press("?", "/")
        #expect(!d.desk.ask(d.destroy()))
        d.desk.close()
        d.press("?")
        #expect(d.desk.ask(d.destroy()), "a sheet being read gives way")
    }

    @Test func aCoveredSurfaceOpensAndFiresNothing() {
        let d = Demo(), popup = Demo(attached: false)
        popup.desk.attach(to: d.router, popup.source, kind: .modal)
        #expect(!d.desk.ask(d.destroy()) && !d.desk.openPalette() && !d.desk.fire(d.desk.table.footer(1)[0]))
        #expect(d.ran.isEmpty && d.desk.overlay == nil && d.desk.notice == "Close what is open first")
        popup.press("a")
        #expect(popup.desk.ask(popup.destroy()))
        #expect(!d.desk.fire(d.desk.table.footer(1)[0]) && popup.desk.prompt != nil)
        #expect(!popup.desk.fire(popup.desk.table.footer(1)[0]), "nor its own footer, under its prompt")

    }

    @Test func aRowsOwnButtonAnswersItsRow() throws {
        let d = Demo()
        let budget = KeyPrompt(Self.ticket, question: "Budget", verb: "Continue", accepts: .yOnly, body: .pick(.init(options: [
            .init(id: "fresh", title: "Fresh", key: "y"), .init(id: "off", title: "Off", key: "o")])), stillValid: { _ in true }) { _, r in d.answers.append("\(r)") }
        d.desk.ask(budget)
        d.desk.answerPrompt(shown: budget, with: 1)
        #expect(d.answers == ["pick(\"off\")"])
    }

    @Test func aLiveListTakesOnlyItsOwnAnswers() throws {
        let d = Demo()
        func jira() -> KeyPrompt {
            KeyPrompt(Self.ticket, question: "Link", verb: "Link", accepts: .yOrReturn, body: .pick(.init(options: [], search: .asks("Jira issue"))),
                      stillValid: { _ in true }) { _, _ in }
        }
        d.desk.ask(jira())
        let first = try #require(d.desk.prompt)
        d.desk.close()
        d.desk.ask(jira())
        d.desk.offer([.init(id: "PLAT-1", title: "late")], for: first.id)
        #expect(d.desk.prompt?.shownOptions.isEmpty == true)
        d.desk.offer([.init(id: "PLAT-2", title: "found")], status: nil, for: try #require(d.desk.prompt).id)
        #expect(d.desk.prompt?.shownOptions.map(\.id) == ["PLAT-2"])
    }

    // MARK: The overlays

    @Test func theSheetTakesTheKeysAndRunsARow() {
        let d = Demo()
        d.press("?")
        #expect(d.desk.sheet != nil)
        #expect(d.router.take(KeyInput(KeyStroke("w", command: true)), typing: false) == false, "⌘W is still the window's")
        d.press("enter")
        #expect(d.desk.sheet == nil && d.ran == ["start a"], "↩ runs the row under the cursor")
        d.press("?", "esc")
        #expect(d.desk.sheet == nil)
        d.press("a")
        #expect(d.ran.count == 2, "the board hears again")
    }

    @Test func aKeyPressedOverTheSheetClosesItAndRunsOrSaysWhy() {
        let d = Demo()
        d.press("?", "X")
        #expect(d.desk.sheet != nil && d.desk.notice == "nothing is running", "a dim one says why")
        d.press("Q")
        #expect(d.desk.sheet != nil && d.desk.notice == "Q is not a key here; esc closes")
        d.press("F")
        #expect(d.desk.sheet == nil && d.ran == ["floor"], "a bright one closes and runs")
        d.press("?", "d")
        #expect(d.desk.sheet == nil && d.desk.prompt != nil && d.answers.isEmpty, "through its prompt")
        d.press("esc", "?", "g")
        #expect(d.desk.sheet == nil && d.desk.chord.prefix != nil)
        d.press("s", "?", "x")
        #expect(d.ran.last == "byStage s" && d.desk.menu != nil)
        d.press("esc", "?", ":")
        #expect(d.desk.palette != nil)
    }

    @Test func theSheetIsShortUntilAskedAgain() {
        let d = Demo()
        d.press("?")
        #expect(d.desk.sheetSections.first { $0.heading == "Move" }?.strip != nil)
        d.press("?")
        #expect(d.desk.sheet?.long == true && d.desk.sheetSections.allSatisfy { $0.strip == nil })
        d.press("?")
        #expect(d.desk.sheet?.long == false)
    }

    @Test func theSearchFindsTheKeysOfEverySurfaceInTheWindow() {
        let d = Demo(), other = Demo(attached: false)
        enum Pulls: KeySurface {
            enum Action: CaseIterable, Hashable, Sendable { case merge }
            static let scope = KeyScope.pulls
            static let bindings: [KeyBinding<Action, Bool>] = [.init(.merge, "m", "merge it", .item, risk: .destructive)]
        }
        other.desk.attach(to: d.router, KeySource([.surface(Pulls.self, facts: { true }) { _, _ in }]))
        d.desk.raise()
        d.press("?", "/")
        d.desk.search("merge")
        #expect(d.desk.sheetRows.map(\.elsewhere) == ["Pulls"])
        d.desk.sheetTake(KeyInput(KeyStroke(.return)))
        #expect(d.desk.sheet != nil && d.desk.notice == "Open Pulls first")
        d.desk.search("column")
        #expect(d.desk.sheetRows.count == 6, "folded or not")
    }

    @Test func theSheetSearchesAndAnOffRowStaysAndSaysWhy() {
        let d = Demo()
        d.press("?", "/")
        #expect(d.desk.sheet?.searching == true)
        d.desk.search("abort")
        #expect(d.desk.sheetRows.map(\.row.label) == ["abort the running stage"])
        d.desk.sheetTake(KeyInput(KeyStroke(.return)))
        #expect(d.desk.sheet != nil && d.desk.notice == "nothing is running")
        d.desk.sheetTake(KeyInput(KeyStroke(.escape)))
        #expect(d.desk.sheet?.searching == false && d.desk.sheet?.query == "", "esc lets the search go first")
        d.press("esc")
        #expect(d.desk.sheet == nil)
    }

    @Test func theSheetsCursorWalksItsRows() {
        let d = Demo()
        d.press("?", "j", "j", "k")
        #expect(d.desk.sheet?.cursor == 1)
        d.press("ctrl+u", "k")
        #expect(d.desk.sheet?.cursor == 0)
        for _ in 0..<40 { d.press("ctrl+d") }
        #expect(d.desk.sheet?.cursor == d.desk.sheetRows.count - 1)
    }

    @Test func theMenuRunsItsKeysThroughTheSamePrompts() {
        let d = Demo()
        d.press("x")
        #expect(d.desk.menu != nil)
        d.press("P")
        #expect(d.ran == ["resumeAll P"] && d.desk.menu == nil, "a key only the menu has")
        d.press("x", "X")
        #expect(d.desk.menu != nil && d.desk.notice == "nothing is running")
        d.press("d")
        #expect(d.desk.menu == nil && d.desk.prompt != nil && d.ran.count == 1)
        d.press("esc", "x", "down", "enter")
        #expect(d.ran == ["resumeAll P", "start a"])
        d.press("x", "x")
        #expect(d.desk.menu == nil)
        d.press("x", "j", "j", "k")
        #expect(d.desk.menu == 1)
        d.press("j", "j", "j", "j", "j", "j")
        #expect(d.desk.menu == d.desk.table.menu.count - 1)
    }

    @Test func thePaletteRunsALineOrSaysWhatItTakes() {
        let d = Demo()
        d.press(":")
        d.desk.type("group nope")
        d.desk.paletteTake(KeyInput(KeyStroke(.return)))
        #expect(d.desk.palette?.problem == "group takes stage, repo or age" && d.commands.isEmpty)
        d.desk.type("group r")
        d.desk.paletteTake(KeyInput(KeyStroke(.return)))
        #expect(d.commands.isEmpty && d.desk.palette?.problem != nil, "r is not repo unpicked")
        d.desk.paletteTake(KeyInput(KeyStroke(.tab)))
        d.desk.paletteTake(KeyInput(KeyStroke(.return)))
        #expect(d.commands == [.group(.repo)] && d.desk.palette == nil)
        d.problem = PaletteProblem("no ticket selected")
        d.press(":")
        d.desk.type("start")
        d.desk.paletteTake(KeyInput(KeyStroke(.return)))
        #expect(d.desk.palette?.problem == "no ticket selected", "the surface's refusal stays in the palette")
        d.desk.paletteTake(KeyInput(KeyStroke(.escape)))
        #expect(d.desk.palette == nil)
        d.press(":")
        d.desk.type("help")
        d.desk.paletteTake(KeyInput(KeyStroke(.return)))
        #expect(d.desk.sheet != nil && d.commands.count == 2)
    }

    /// ":drain" asks as its key would; ":dup" with a prompt ↩ could answer does nothing.
    @Test func aCommandWithARiskAsksAndNeverRunsByItself() {
        let d = Demo()
        func line(_ text: String) { d.press(":"); d.desk.type(text); d.desk.paletteTake(KeyInput(KeyStroke(.return))) }
        line("drain")
        #expect(d.desk.prompt != nil && d.commands.isEmpty)
        d.press("y")
        #expect(d.answers == ["approve g1"])
        d.deletePrompt = d.words("because")
        line("dup a1b2")
        #expect(d.desk.prompt == nil && d.desk.palette?.problem == "Can't ask about that here")
        d.desk.close()
        d.deletePrompt = d.destroy()
        line("dup a1b2")
        d.press("enter")
        #expect(d.answers == ["approve g1"] && d.commands.isEmpty)
        d.press("y")
        #expect(d.answers == ["approve g1", "delete LUNA-1"])
        d.problem = PaletteProblem("no ticket selected")
        line("accept D1 as drawn")
        #expect(d.desk.palette?.problem == "no ticket selected" && d.desk.prompt == nil)
    }

    @Test func thePaletteOpensOnALineBegunAndBackspaceInItEmptyClosesIt() {
        let d = Demo()
        #expect(d.desk.openPalette(text: ":dup "))
        #expect(d.desk.palette?.text == "dup ")
        d.desk.paletteTake(KeyInput(KeyStroke(.delete)))
        #expect(d.desk.palette != nil, "the field's own")
        d.desk.type("")
        d.desk.paletteTake(KeyInput(KeyStroke(.delete)))
        #expect(d.desk.palette == nil)
    }

    @Test func aSurfaceWithNoCommandsHasNoPalette() {
        let d = Demo(attached: false)
        d.desk.attach(to: d.router, KeySource([.surface(DemoViews.self, facts: { true }) { _, _ in }]))
        #expect(!d.press(":") && !d.desk.openPalette())
        #expect(d.desk.palette == nil)
    }

    // MARK: Layers

    @Test func leavingDropsThePromptAndTheSequence() {
        let d = Demo()
        d.press("d")
        d.detach()
        #expect(d.desk.prompt == nil && d.router.presenting == nil && !d.press("y") && d.answers.isEmpty)
        d.desk.attach(to: d.router, d.source)
        d.press("y")
        #expect(d.answers.isEmpty)
    }

    @Test func aRowRunFromAStaleFooterIsCheckedAgain() {
        let d = Demo()
        let start = d.desk.table.footer(1)[0]
        d.facts.state = nil
        d.desk.fire(start)
        #expect(d.ran.isEmpty && d.desk.notice == "no ticket selected")
        d.facts.state = .done
        d.desk.fire(start)
        #expect(d.ran.isEmpty)
    }

    /// What a footer watches: written when a fact changes it, and only then.
    @Test func theTableShownIsWrittenOnlyWhenItDiffers() {
        let d = Demo()
        func told(_ change: () -> Void) -> Bool {
            final class Flag: @unchecked Sendable { var on = false }
            let flag = Flag()
            withObservationTracking { _ = d.desk.shown } onChange: { flag.on = true }
            change()
            return flag.on
        }
        #expect(!told { d.desk.show(d.source.table) })
        d.facts.state = nil
        #expect(told { d.desk.show(d.source.table) })
        #expect(d.desk.shown.rows.first?.reason == "no ticket selected")
    }

    // MARK: Luna's window's modes

    /// ⌘1–⌘6 are in the key help of every surface of Luna's window, after ? : x, never in its footer; a row
    /// run from the help switches the mode. Elsewhere (no switch on the router) they are not listed.
    @Test func theWindowsModesAreListedAndRunFromTheHelp() {
        let d = Demo()
        #expect(!d.desk.table.rows.contains { $0.id.scope == .window }, "no switch, no rows")
        var picked: [AgentsView.Mode] = []
        d.router.switchMode = { picked.append($0) }
        let modes = d.desk.table.rows.filter { $0.id.scope == .window }
        #expect(modes.map(\.keycap) == ["⌘1", "⌘2", "⌘3", "⌘4", "⌘5", "⌘6"])
        #expect(modes.map(\.legend) == ["Sessions", "Board", "Inbox", "Git", "Jira", "Harness"])
        #expect(modes.allSatisfy { $0.group == .app && $0.isOn })
        #expect(!d.desk.table.footer(99).contains { $0.id.scope == .window }, "the footer keeps to the surface's keys")
        #expect(d.desk.fire(modes[4]) && picked == [.jira])
        #expect(d.ran.isEmpty, "the surface ran nothing")
        guard case .run(let row) = d.desk.table.resolve(KeyInput(KeyStroke("2", command: true))) else { Issue.record("⌘2 is not a row"); return }
        #expect(row.legend == "Board")
    }

    @Test func theWindowsModesKeepTheRegistrysRules() {
        #expect(KeyAudit.problems(WindowModeKeys.self, facts: [.init()]) == [])
        #expect(WindowModeKeys.bindings.map(\.keys) == ["cmd+1", "cmd+2", "cmd+3", "cmd+4", "cmd+5", "cmd+6"])
    }
}
