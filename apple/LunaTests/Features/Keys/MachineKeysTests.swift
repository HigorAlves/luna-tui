import Testing
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

struct MachineKeysTests {
    @Test func everyViewsKeysHold() {
        #expect(KeyAudit.problems(BacklogKeys.self, facts: BacklogKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(MachineTicketKeys.self, facts: MachineTicketKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(ComplianceKeys.self, facts: ComplianceKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(EconomyKeys.self, facts: EconomyKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(FloorKeys.self, facts: FloorKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(RunningKeys.self, facts: RunningKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(RepoKeys.self, facts: RepoKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(DesignReportKeys.self, facts: DesignReportKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(MachineListKeys.self, facts: MachineListKeys.Facts.fixtures) == [])
        #expect(KeyAudit.problems(RunLogKeys.self, facts: RunLogKeys.Facts.fixtures) == [])
    }

    /// The plan's "Machine views" row, as it is written there.
    @Test func theyAreThePlans() {
        func keys<S: KeySurface>(_ s: S.Type) -> Set<String> { Set(s.bindings.filter { $0.group != .move }.map(\.keys)) }
        #expect(keys(MachineTicketKeys.self) == ["a", "e", "x", "c", "s", "R"])
        #expect(keys(BacklogKeys.self) == ["p", "b", "d", "R"])
        #expect(keys(EconomyKeys.self) == ["d", "a", "r", "R", "I"])
        #expect(keys(ComplianceKeys.self) == ["a", "e", "x", "p", "r"])
        #expect(Set(ComplianceKeys.bindings.map(\.keys)).isSuperset(of: ["J", "K"]))
        #expect(Set(FloorKeys.bindings.map(\.keys)) == ["tab", "shift+tab", "R", "A"])
        #expect(keys(DesignReportKeys.self) == ["c"])
    }

    private func table<S: KeySurface>(_ s: S.Type, _ facts: S.Facts) -> KeyTable {
        KeyTable([S.rows(facts), MachineListKeys.rows(.init(rows: 3), part: 1), KeyShell.rows(.init(hasPalette: true, hasMenu: true), part: 2)])
    }

    private func press<S: KeySurface>(_ s: S.Type, _ facts: S.Facts, _ key: Character) -> String? {
        if case .run(let row) = table(s, facts).resolve(KeyInput(KeyStroke(key))) { row.label } else { nil }
    }

    /// x is ignore where the plan has it, and the actions menu everywhere else.
    @Test func xIsIgnoreInTicketsAndCompliance() {
        #expect(press(MachineTicketKeys.self, .init(picked: true, draftOff: nil), "x")?.hasPrefix("ignore") == true)
        #expect(press(ComplianceKeys.self, .init(picked: true, waiting: true), "x")?.hasPrefix("ignore") == true)
        #expect(press(MachineTicketKeys.self, .init(), "x") == nil, "off, it says why; it isn't the menu by surprise")
        #expect(press(BacklogKeys.self, .init(picked: true), "x") == "actions")
        #expect(press(EconomyKeys.self, .init(picked: true), "x") == "actions")
    }

    /// A view's own key beats the one that goes to another view.
    @Test func aViewsKeyBeatsTheViewSwitch() {
        #expect(press(ComplianceKeys.self, .init(picked: true, waiting: true), "K") == "scroll the text up a line")
        #expect(press(BacklogKeys.self, .init(), "K") == "Tickets" && press(EconomyKeys.self, .init(), "B") == "Backlog")
    }

    @Test func whatLeavesTheMachineOrCantBeUndoneAsks() {
        func risk<S: KeySurface>(_ s: S.Type, _ a: S.Action) -> Set<KeyRisk> { Set(s.bindings.filter { $0.action == a }.map(\.risk)) }
        #expect(risk(MachineTicketKeys.self, .approve) == [.confirm] && risk(ComplianceKeys.self, .approve) == [.confirm])
        #expect(risk(BacklogKeys.self, .decline) == [.destructive] && risk(EconomyKeys.self, .drop) == [.destructive])
        #expect(risk(FloorKeys.self, .approveBase) == [.confirm] && risk(RepoKeys.self, .setUp) == [.confirm] && risk(DesignReportKeys.self, .card) == [.confirm])
    }

    /// The machine's reason is the key's.
    @Test func aKeyThatIsOffSaysWhyInTheMachinesWords() {
        func reason<S: KeySurface>(_ s: S.Type, _ f: S.Facts, _ key: String) -> String? { S.rows(f).first { $0.keycap == key && $0.availability != .hidden }?.reason }
        #expect(reason(BacklogKeys.self, .init(picked: true, waitsFor: "waits for b2 (in the backlog)"), "p") == "waits for b2 (in the backlog)")
        #expect(reason(BacklogKeys.self, .init(), "p") == "no item picked")
        #expect(reason(BacklogKeys.self, .init(picked: true, hold: .init(reason: "the machine can't be reached"), waitsFor: "x"), "p") == "the machine can't be reached")
        #expect(reason(FloorKeys.self, .init(repos: 1), "A") == "focus a repository first (⇥)")
        #expect(reason(MachineTicketKeys.self, .init(picked: true, draftOff: nil, editOff: "a split can't be edited", splits: true), "e") == "a split can't be edited")
    }

    @Test func theViewsAreTheScopesAndTheCommands() {
        for view in MachineView.allCases { #expect(view.scope.title == view.title) }
        #expect(MachineView.floor.step(-1) == .design && MachineView.design.step(1) == .floor && MachineView.floor.step(1) == .running && MachineView.running.step(1) == .backlog)
    }
}
