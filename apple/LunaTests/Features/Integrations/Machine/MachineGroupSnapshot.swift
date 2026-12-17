import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// The Machine group's words, pure.
struct MachineGroupWordsTests {
    @Test func aBudgetSaysWhatIsSpentAgainstItsLimit() throws {
        let day = try JSONDecoder().decode(MachineBudget.self, from: Data(#"{"scope":"day","id":"today","limitUsd":20,"spentUsd":3.5,"rev":2}"#.utf8))
        let open = try JSONDecoder().decode(MachineBudget.self, from: Data(#"{"scope":"project","id":"p","limitUsd":null,"spentUsd":1.25,"rev":1}"#.utf8))
        #expect(BudgetsPane.spent(day) == "$3.50 of $20" && BudgetsPane.spent(open) == "$1.25 spent" && BudgetsPane.spent(nil) == "Nothing spent")
    }

    @Test func aClockOffersTheMachinesDurationsAndKeepsAnotherOne() {
        let plain = MachineClockRow.choices(value: "4h", fallback: nil)
        #expect(plain.first?.0 == "Off" && plain.contains { $0.1.value == "4h" } && plain.count == ProjectChoices.durations.count)
        let odd = MachineClockRow.choices(value: "90m", fallback: "Machine's 4h")
        #expect(odd.first?.0 == "Machine's 4h" && odd.first?.1.value == nil && odd.last?.1.value == "90m")
        #expect(MachineClockRow.word("off") == "Off" && MachineClockRow.word("3d") == "3d")
    }

    @Test func theSummaryChoicesAreTheOldPanes() {
        #expect(MachineGitHubAlerts.sums.map(\.1) == [0, 3600, 7200, 14400])
        #expect(MachineNumberField.text(4) == "4" && MachineNumberField.text(2.5) == "2.5")
    }
}

/// Renders the Machine group's panes and Integrations → Machine's new part, light and dark, to PNGs.
/// Nothing reaches a network: the desks read a `FakeMachine`.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/MachineGroupSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct MachineGroupSnapshot {
    let machine = FakeMachine()
    var client: MachineClient { MachineClient(transport: machine, tokenPath: "/nowhere", token: { "t" }) }

    static let machineArea = #"""
    {"area":"machine","rev":4,"enabled":true,"decided":true,
     "values":{"maxConcurrent":3,"maxPerRepo":2,"maxPerStage":null,"taskBudgetUsd":5,"dayBudgetUsd":25,"engineBudgets":{"openai:sol":10},
      "intervals":{"githubPrsSeconds":60,"shipPollMinutes":null,"graphMinutes":30},
      "issueIntake":{"repos":["acme/app","acme/site"],"label":"luna","everySeconds":300},
      "retention":{"runsDays":30,"worktreesDays":7},"sla":{"gate":"4h","cycle":"3d"}},
     "fixed":[{"name":"MACHINE_PORT","value":"4318","restart":true},{"name":"DATABASE_URL","value":null,"restart":true},{"name":"MACHINE_RUN_SLOTS","value":"4","restart":true},{"name":"MACHINE_SANDBOX_POLICY","value":"strict","restart":true}]}
    """#
    static let projects = #"""
    {"projects":[
     {"id":"p1","repo":"github.com/acme/app","slug":"acme/app","name":"app","prefix":"APP","hue":212,"rev":3,"checkout":{"linked":true,"cloned":false},"settings":{"rev":7,"source":"imported","importedAt":"2026-11-30T10:12:00Z"},"problems":[]},
     {"id":"p2","repo":"github.com/acme/site","slug":"acme/site","name":"site","prefix":null,"hue":null,"rev":1,"checkout":{"linked":false,"cloned":true},"settings":{"rev":0,"source":"none","importedAt":null},"problems":[{"code":"no_settings","message":"No settings yet: the setup step proposes them."}]},
     {"id":"p3","repo":"github.com/acme/api","slug":"acme/api","name":"api","prefix":"API","hue":140,"rev":2,"checkout":{"linked":true,"cloned":false},"settings":{"rev":3,"source":"person","importedAt":null},"problems":[]}
    ]}
    """#
    static let budgets = #"{"budgets":[{"scope":"day","id":"today","limitUsd":20,"spentUsd":16.8,"window":"day","rev":2},{"scope":"project","id":"p1","limitUsd":40,"spentUsd":12.4,"window":"month","rev":1},{"scope":"project","id":"p3","limitUsd":null,"spentUsd":3.1,"window":"month","rev":1}]}"#

    func draw(_ view: some View, _ name: String, width: CGFloat = 556) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading).padding(28).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    func titled(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 22, weight: .bold)).padding(.bottom, 8)
            content()
        }
    }

    @Test func machineWideForm() async throws {
        machine.answer("GET /settings/machine", 200, Self.machineArea)
        let desk = SettingsAreaDesk(.machine) { [client] in client }
        await desk.load()
        try draw(titled("Machine") { MachineWideForm(desk: desk) }, "integrations-machine-wide")
        desk.edit { var v = MachineWideValues(values: $0); v.maxConcurrent = 4; $0 = v.values }
        try draw(titled("Machine") { MachineWideForm(desk: desk) }, "integrations-machine-wide-edited")
        try draw(titled("Machine") { MachineWideForm(desk: desk, off: "Off: the machine can't be reached") }, "integrations-machine-wide-away")
    }

    @Test func budgetsAndTickets() async throws {
        machine.answer("GET /budgets", 200, Self.budgets)
        machine.answer("GET /projects", 200, Self.projects)
        machine.answer("GET /settings/planner", 200, #"{"area":"planner","rev":2,"enabled":true,"values":{"timeZone":"Europe/Lisbon","workdayMinutes":390,"planningAt":540,"shutdownAt":1080}}"#)
        let budgets = BudgetDesk { [client] in client }
        let projects = ProjectDesk { [client] in client }
        await budgets.load()
        await projects.load()
        try draw(titled("Budgets") { BudgetsPane(desk: budgets, projects: projects) }, "machine-budgets")
        let planner = SettingsAreaDesk(.planner) { [client] in client }
        await planner.load()
        // While the board is still this Mac's: the planner's own day.
        try draw(titled("Tickets & Planner") { MachineTicketsPane(desk: planner) }, "machine-tickets-planner")
    }

    @Test func ticketsAndPlannerOverTheMachinesBoard() async throws {
        let rig = MachineBoardRig()
        try await rig.live()
        rig.machine.answer("GET /settings/machine", 200, Self.machineArea)
        rig.machine.answer("GET /budgets", 200, Self.budgets)
        let c = MachineClient(transport: rig.machine, tokenPath: "/nowhere", token: { "t" })
        let planner = SettingsAreaDesk(.planner) { c }, wide = SettingsAreaDesk(.machine) { c }, budgets = BudgetDesk { c }
        await planner.load(); await wide.load(); await budgets.load()
        try draw(titled("Tickets & Planner") {
            VStack(alignment: .leading, spacing: 12) {
                MachinePaneLead(text: "How the machine's board plans your day, what it shows, its labels and what a ticket and a day may spend.")
                BoardSettingsPane(planner: planner, machineWide: wide, budgets: budgets).environment(rig.store)
            }
        }, "machine-tickets")
    }

    @Test func movedPanesAndStates() throws {
        try draw(titled("GitHub") { MachineGroupPane(pane: .machineGitHub, state: .live) }, "machine-github")
        try draw(titled("Jira") { MachineJiraPane() }, "machine-jira")
        try draw(titled("Slack") { MachineSlackPane() }, "machine-slack")
        try draw(titled("Inbox") { MachineInboxPane() }, "machine-inbox")
        try draw(titled("GitHub") { MachineGroupPane(pane: .machineGitHub, state: .away("Off: the machine can't be reached", detail: "The Luna machine isn't running at 127.0.0.1:4318.")) }, "machine-github-away")
        try draw(titled("Projects") { MachineGroupPane(pane: .projects, state: .hidden) }, "machine-not-set-up")
    }
}
