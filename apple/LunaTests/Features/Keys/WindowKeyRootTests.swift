import SwiftUI
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The window's one root: its panes hear by turns, a mode with no keys of the
/// registry keeps its own, and no second root is in it.
@MainActor
@Suite(.serialized)
struct WindowKeyRootTests {
    @Observable @MainActor final class Shown {
        enum Mode: CaseIterable { case two, one, none }
        var mode = Mode.two
        var inspector = true
        var pressed: [String] = []
    }

    /// The window as `AgentsView` lays it out: the sidebar, the mode, its inspector beside it, one root around all.
    private struct Screen: View {
        @Bindable var shown: Shown
        let a: KeyDeskTests.Demo, b: KeyDeskTests.Demo
        let router: KeyRouter
        @FocusState private var old: Bool

        var body: some View {
            NavigationSplitView {
                Color.gray.navigationSplitViewColumnWidth(180)
            } detail: {
                HStack(spacing: 0) {
                    switch shown.mode {
                    case .two, .one: Color.white.surfaceKeys(a.desk, a.source)
                    // As the local board takes its letters.
                    case .none:
                        Color.yellow.focusable().focusEffectDisabled().focused($old)
                            .onKeyPress(phases: .down) { shown.pressed.append($0.characters); return .handled }
                            .onAppear { old = true }
                    }
                    if shown.mode == .two, shown.inspector { Color.blue.frame(width: 200).surfaceKeys(b.desk, b.source) }
                }
            }
            .keyRoot(router)
        }
    }

    private func window(_ body: (KeyWindow, Shown, KeyDeskTests.Demo, KeyDeskTests.Demo, KeyRouter) async -> Void) async {
        var said: [String] = []
        let report = KeyRootClash.report, after = KeyRootClash.after
        KeyRootClash.report = { said.append($0) }
        KeyRootClash.after = 0.2
        defer { KeyRootClash.report = report; KeyRootClash.after = after }
        let shown = Shown(), a = KeyDeskTests.Demo(attached: false), b = KeyDeskTests.Demo(attached: false), router = KeyRouter()
        router.tabReachesButtons = { false }
        let w = KeyWindow(Screen(shown: shown, a: a, b: b, router: router), width: 900, height: 500)
        await w.settle { a.desk.hears || b.desk.hears }
        await w.rest(150)
        await body(w, shown, a, b, router)
        await w.rest(400)
        #expect(said.isEmpty)
        w.close()
    }

    @Test func aPressInAPaneMakesItHear() async {
        await window { w, _, a, b, _ in
            await w.click(x: 800, y: 250)
            await w.settle { b.desk.hears }
            #expect(b.desk.hears && !a.desk.hears)
            await w.press("a")
            #expect(b.ran == ["start a"] && a.ran.isEmpty)
            await w.click(x: 450, y: 250)
            await w.settle { a.desk.hears }
            #expect(a.desk.hears && !b.desk.hears)
            await w.press("a")
            #expect(a.ran == ["start a"] && b.ran == ["start a"])
        }
    }

    /// What one pane opens is over both; closed, the pane that opened it hears.
    @Test func aPopupOfOnePaneIsOverTheOther() async {
        await window { w, _, a, b, router in
            await w.click(x: 800, y: 250)
            await w.settle { b.desk.hears }
            await w.press("?")
            await w.settle { b.desk.sheet != nil }
            #expect(router.presenting === b.desk && a.desk.cover == .other)
            await w.press("a")
            #expect(a.ran.isEmpty && b.ran == ["start a"], "the sheet's keys are its own surface's")
            await w.press("esc")
            await w.settle { router.presenting == nil }
            #expect(b.desk.hears)
        }
    }

    @Test func closedTheInspectorGivesTheKeysBack() async {
        await window { w, shown, a, b, _ in
            await w.click(x: 800, y: 250)
            await w.settle { b.desk.hears }
            shown.inspector = false
            await w.settle { a.desk.hears }
            await w.rest(150)
            await w.press("a")
            #expect(a.ran == ["start a"] && b.ran.isEmpty)
        }
    }

    /// A mode whose keys aren't the registry's hears its own under the root, and the next hears again.
    @Test func everyModeHearsItsOwn() async {
        await window { w, shown, a, _, _ in
            shown.mode = .none
            await w.rest(300)
            await w.press("z")
            #expect(shown.pressed == ["z"] && a.ran.isEmpty)
            shown.mode = .one
            await w.settle { a.desk.hears }
            await w.rest(200)
            await w.press("a")
            #expect(a.ran == ["start a"])
            #expect(shown.pressed == ["z"])
        }
    }

    /// Luna's own window in each of its five modes: one root in it, its router's, and nothing said. What it
    /// reads of the user's is asked of the test.
    @Test func lunasWindowHasOneRootInEachOfItsModes() async throws {
        var said: [String] = []
        let report = KeyRootClash.report, after = KeyRootClash.after
        KeyRootClash.report = { said.append($0) }
        KeyRootClash.after = 0.2
        defer { KeyRootClash.report = report; KeyRootClash.after = after }
        let flags = FeatureFlags(defaults: nil, allOn: true)
        let nav = BoardNavigator(), router = KeyRouter()
        var asked = 0, shown: AgentsView.Mode?
        let w = KeyWindow(AgentsView(flags: flags, refreshCatalog: { _, _ in asked += 1 }, onMode: { shown = $0 }, nav: nav, keyRouter: router), width: 1440, height: 860)
        func roots(_ view: NSView) -> [KeyCatcherView] { ((view as? KeyCatcherView).map { [$0] } ?? []) + view.subviews.flatMap { roots($0) } }
        var seen: [AgentsView.Mode] = []
        func look(_ mode: AgentsView.Mode) async {
            // Past the moment both modes are there, one giving way to the other.
            await w.rest(700)
            let found = roots(w.host)
            #expect(shown == mode)
            #expect(found.count == 1 && found.first?.router === router, "\(mode): \(found.count) roots")
            seen.append(mode)
        }
        await look(.board)
        #expect(asked >= 1, "the commands it lists are asked of the test")
        nav.show(session: UUID().uuidString)
        await look(.sessions)
        nav.showGit()
        await look(.git)
        nav.showJira()
        await look(.jira)
        nav.showMachine()
        await look(.machine)
        await w.settle { router.front != nil }
        #expect(router.front != nil, "Machine mode's surface hears")
        nav.show(task: UUID())
        await look(.board)
        #expect(router.front == nil, "the local board's letters are its own")
        #expect(said.isEmpty && Set(seen).count == 5, "\(said)")
        w.close()
    }

    /// The window has the one root, and no screen makes another: a surface is its own only where there is none.
    @Test func theWindowHoldsTheOnlyRoot() throws {
        let roots = try LunaSources.all().flatMap { file in
            file.code.filter { $0.contains(".keyRoot(") && !$0.contains("func keyRoot") && !$0.contains("report(") }.map { _ in file.name }
        }
        #expect(roots.map { $0.split(separator: "/").last.map(String.init) ?? $0 } == ["AgentsView.swift"])
    }
}
