import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The registry's table: one row per binding, read by dispatch, the sheet,
/// the footer, the x menu and the which-key strip alike.
struct KeyTableTests {
    private func table(_ facts: DemoKeys.Facts = .init()) -> KeyTable {
        KeyTable([DemoKeys.rows(facts), KeyShell.rows(.init())])
    }

    private func label(_ match: KeyMatch) -> String? {
        if case .run(let row) = match { row.label } else { nil }
    }

    // MARK: The rules every surface keeps

    @Test func theDemoSurfaceKeepsTheRules() {
        #expect(KeyAudit.problems(DemoKeys.self, facts: DemoKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(KeyShell.self, facts: [.init(), .init(hasPalette: false, hasMenu: false)]) == [])
        #expect(KeyAudit.problems(DemoViews.self, facts: [true, false]) == [])
    }

    private enum Broken: KeySurface {
        enum Action: CaseIterable, Hashable, Sendable { case one, two, three, unbound }
        static let scope = KeyScope.board
        static let bindings: [KeyBinding<Action, Bool>] = [
            .init(.one, "a", "one", .gate, symbol: "circle"),
            .init(.two, "a", "two", .gate) { $0 ? .on : .hidden },
            .init(.two, "x a", "in the menu", .app, symbol: "circle", word: "menu"),
            .init(.three, "hello", String(repeating: "long ", count: 9), .item, command: "nonsense") { _ in .off(" ") },
            .init(.three, "g", "a prefix too", .move, word: "a word far too long for a legend"),
            .init(.three, "gg", "first", .move),
        ]
    }

    @Test func theAuditFindsEveryBreach() {
        #expect(KeyAudit.problems(Broken.self, facts: [true]) == [
            ":nonsense is not a command", "a is both one and two", "g is a key and a prefix", "hello is not a key",
            String(repeating: "long ", count: 9) + " is over 40 characters", String(repeating: "long ", count: 9) + " is off without a reason",
            "the menu has two rows on a: in the menu, one", "the menu has two rows on a: in the menu, two",
            "the menu has two rows on a: one, two", "unbound has no binding",
            "two has no glyph for the menu", "a prefix too has no short word for a legend", "first has no short word for a legend",
        ].sorted())
        #expect(!KeyAudit.problems(Broken.self, facts: [false]).contains("a is both one and two"), "only for facts where both are on")
    }

    // MARK: Dispatch

    @Test func theKeyMeansWhatTheStateSays() {
        #expect(label(table().resolve(KeyInput(KeyStroke("a")))) == "start")
        #expect(label(table(.init(state: .gate)).resolve(KeyInput(KeyStroke("a")))) == "approve the plan")
        #expect(table(.init(state: .done)).resolve(KeyInput(KeyStroke("a"))) == .none, "hidden both ways: not this surface's")
        guard case .off(_, let why) = table(.init(state: nil)).resolve(KeyInput(KeyStroke("a"))) else { Issue.record("not off"); return }
        #expect(why == "no ticket selected")
    }

    @Test func caseMattersAndModifiersPassWhereNotRegistered() {
        #expect(label(table().resolve(KeyInput(KeyStroke("G")))) == "last ticket in the column")
        #expect(table().resolve(KeyInput(KeyStroke("A"))) == .none)
        #expect(table().resolve(KeyInput(KeyStroke("d", control: true))) == .none, "⌃D is not registered here")
        #expect(table().resolve(KeyInput(KeyStroke("d", command: true))) == .none)
        #expect(label(table(.init(state: .gate)).resolve(KeyInput(KeyStroke("p", control: true)))) == "post these questions at the source")
    }

    @Test func optionCountsForARegisteredSymbolOnly() {
        #expect(label(table().resolve(KeyInput(KeyStroke("]"), option: true))) == "next ticket that needs you")
        #expect(table().resolve(KeyInput(KeyStroke("a"), option: true)) == .none, "⌥A that types a letter is not the surface's")
        #expect(table().resolve(KeyInput(KeyStroke("1"), option: true)) == .none)
        #expect(table().resolve(KeyInput(KeyStroke("@"), option: true)) == .none, "not registered")
    }

    @Test func aHeldKeyRepeatsOnlyMoves() {
        #expect(label(table().resolve(KeyInput(KeyStroke("j"), repeating: true))) == "next ticket")
        #expect(table().resolve(KeyInput(KeyStroke("a"), repeating: true)) == .inert, "taken, so the window doesn't beep, but nothing runs")
        #expect(table().resolve(KeyInput(KeyStroke("Q"), repeating: true)) == .none)
    }

    @Test func aMenuOnlyKeyIsNotHeardOutsideTheMenu() {
        #expect(table().resolve(KeyInput(KeyStroke("P"))) == .none)
        #expect(table().menuRow(for: KeyStroke("P"))?.label == "resume every paused ticket")
    }

    @Test func aChordIsItsPrefixThenItsKey() {
        #expect(table().isPrefix(KeyStroke("g")))
        #expect(table().isPrefix(KeyStroke("z")))
        #expect(!table().isPrefix(KeyStroke("a")))
        #expect(!KeyTable([DemoViews.rows(true)]).isPrefix(KeyStroke("g")), "no chord starts with it here")
        #expect(label(table().resolve(KeyStroke("g"), KeyInput(KeyStroke("s")))) == "order columns by stage")
        #expect(table().resolve(KeyStroke("z"), KeyInput(KeyStroke("s"))) == .none)
        guard case .off = table(.init(running: true)).resolve(KeyStroke("g"), KeyInput(KeyStroke("r"))) else { Issue.record("not off"); return }
    }

    @Test func theSurfaceBeatsTheViewsUnderIt() {
        let t = KeyTable([DemoKeys.rows(.init(state: nil)), DemoViews.rows(true)])
        guard case .off = t.resolve(KeyInput(KeyStroke("d"))) else { Issue.record("d is the surface's, off or not"); return }
        #expect(label(t.resolve(KeyInput(KeyStroke("D")))) == "Digest")
        #expect(t.rows.first { $0.label == "Digest" }?.keycap == "D", "the key taken is not shown")
        #expect(label(t.resolve(KeyInput(KeyStroke("F")))) == "Floor")
    }

    @Test func theShellYieldsItsMenuKeyToASurfaceThatBindsIt() {
        let board = table()
        #expect(label(board.resolve(KeyInput(KeyStroke("?")))) == "keys")
        #expect(label(board.resolve(KeyInput(KeyStroke("x")))) != nil)
        enum Ignores: KeySurface {
            enum Action: CaseIterable, Hashable, Sendable { case ignore }
            static let scope = KeyScope.tickets
            static let bindings: [KeyBinding<Action, Bool>] = [.init(.ignore, "x", "ignore the draft", .item) { _ in .hidden }]
        }
        let tickets = KeyTable([Ignores.rows(true), KeyShell.rows(.init())])
        #expect(tickets.resolve(KeyInput(KeyStroke("x"))) == .none, "x never flips to the menu when the surface's is hidden")
        #expect(!KeyTable([KeyShell.rows(.init(hasPalette: false, hasMenu: false))]).rows.contains { $0.isOn && $0.label != "keys" })
    }

    // MARK: What the views read

    @Test func theSheetHasEveryKeyByGroupAndSaysWhyOneIsOff() {
        let sections = table(.init(state: nil)).sections()
        #expect(sections.map(\.heading) == ["Gate", "Ticket", "Move", "Filter and order", "App"])
        #expect(sections.first?.rows.map(\.label) == ["start"], "the hidden approve is left out")
        #expect(sections.first?.rows.first?.reason == "no ticket selected")
        #expect(KeyGroup.item.heading(in: .pulls) == "Pull request")
    }

    @Test func theSheetFoldsItsDenseGroupsUnlessItIsLong() {
        let short = table().sections(long: false)
        let move = short.first { $0.heading == "Move" }
        #expect(move?.rows.isEmpty == true && move?.strip?.map { "\($0.keycap) \($0.legend)" } == ["k ↑ up", "j ↓ down", "gg first", "G last", "1–8 column", "] ⇥ needs you"])
        #expect(short.first { $0.heading == "Gate" }?.strip == nil, "a gate's keys are always rows")
        #expect(KeyTable([DemoViews.rows(true)]).sections(long: false).allSatisfy { $0.strip == nil }, "two rows read better as rows")
        #expect(table().sections(long: true).allSatisfy { $0.strip == nil })
        #expect(table().sections(matching: "ticket", long: false).allSatisfy { $0.strip == nil }, "a search shows what it found")
    }

    /// Two surfaces of one scope, or one twice: no two rows share an id, and
    /// a row leads back to its own surface.
    @Test func twoPartsOfOneScopeNeverShareARow() {
        enum More: KeySurface {
            enum Action: CaseIterable, Hashable, Sendable { case zap }
            static let scope = KeyScope.board
            static let bindings: [KeyBinding<Action, Bool>] = [.init(.zap, "Y", "zap", .item)]
        }
        let parts = [DemoKeys.rows(.init(), part: 0), More.rows(true, part: 1), DemoKeys.rows(.init(), part: 2)]
        #expect(KeyAudit.problems(composed: parts) == [])
        #expect(KeyAudit.problems(composed: [DemoKeys.rows(.init()), More.rows(true)]) == ["two rows share an id: start, zap"])
    }

    @Test func theSheetsSearchReadsKeysLabelsCommandsAndReasons() {
        let t = table(.init(state: nil))
        #expect(t.sections(matching: "FOLD").flatMap(\.rows).map(\.label) == ["fold the focused column"])
        #expect(t.sections(matching: "group").flatMap(\.rows).map(\.label) == ["order columns by stage"], "its command's name")
        #expect(t.sections(matching: "gg").flatMap(\.rows).map(\.label) == ["first ticket in the column"])
        #expect(t.sections(matching: "nope").isEmpty)
    }

    @Test func theFooterIsTheHeaviestKeysThatWorkNow() {
        #expect(table().footer(3).map(\.label) == ["start", "actions", "filter by title, id or repo"])
        #expect(!table().footer(50).contains { $0.label == "keys" }, "? ends the footer whatever its width")
        #expect(!table(.init(state: nil)).footer(20).contains { $0.label == "start" })
        #expect(!table().footer(50).contains { $0.label == "resume every paused ticket" }, "a menu-only key is not one you press")
    }

    @Test func theMenuHoldsTheItemsKeysWithItsOwnFirst() {
        let menu = table(.init(state: .gate)).menu
        #expect(menu.map(\.label) == ["resume every paused ticket", "approve the plan", "post these questions at the source",
                                      "delete", "abort the running stage"], "what destroys is set apart, last")
        #expect(menu.allSatisfy { $0.symbol != nil })
        #expect(menu.first { $0.label.hasPrefix("abort") }?.reason == "nothing is running")
        #expect(table(.init(state: .gate)).menuRow(for: KeyStroke("a"))?.label == "approve the plan")
        #expect(table(.init(state: .gate)).menuRow(for: KeyStroke("j")) == nil)
    }

    @Test func theStripListsAPrefixesSecondKeys() {
        let t = table(.init(running: true))
        #expect(t.whichKey(KeyStroke("g")).map(\.key) == ["g", "s", "r"])
        #expect(t.whichKey(KeyStroke("g")).last?.row.reason == "one repository", "dim, with why")
        #expect(t.whichKey(KeyStroke("z")).map(\.row.label) == ["fold the focused column"])
        #expect(t.whichKey(KeyStroke("q")).isEmpty)
    }

    @Test func aRowsIdLeadsBackToItsAction() {
        let row = DemoKeys.rows(.init()).first { $0.label == "delete" }
        #expect(row.flatMap { DemoKeys.action(of: $0.id) } == .delete)
        #expect(row?.risk == .destructive && row?.title == "Delete…", "one that asks first ends in …")
        #expect(DemoKeys.rows(.init()).first { $0.label == "start" }?.title == "Start")
        #expect(DemoKeys.action(of: .init(part: 0, scope: .board, index: 99)) == nil)
        #expect(DemoKeys.action(of: .init(part: 0, scope: .views, index: 0)) == nil, "another surface's row")
        #expect(DemoKeys.action(of: .init(part: 1, scope: .board, index: 0)) == nil, "the same surface, in another part")
    }
}
