import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore

/// Projects' words and where an issue's dot goes, pure.
struct ProjectsWordsTests {
    @Test func aRowSaysWhereItsSettingsCameFromAndWhereItIs() {
        #expect(ProjectsPane.source(.init(rev: 7, source: .imported, importedAt: "2026-11-30T10:12:00Z")) == "Imported from luna.yaml Nov 30")
        #expect(ProjectsPane.source(.init(rev: 0, source: .none, importedAt: nil)) == "No settings yet: the Harness's defaults apply")
        #expect(ProjectsPane.source(.init(rev: 3, source: .person, importedAt: nil)) == "Set here")
        #expect(ProjectsPane.checkout(.init(linked: true, cloned: false)) == "linked on the Harness" && ProjectsPane.checkout(.init(linked: false, cloned: false)) == "not on the Harness")
    }

    @Test func escPutsAQuestionAwayAndNeverAlsoClosesTheModal() {
        #expect(ProjectSettingsSheet.closesOnEscape(promptOpen: false) && !ProjectSettingsSheet.closesOnEscape(promptOpen: true))
    }

    @Test func anIssueMarksTheTabThatEditsItsKey() {
        #expect(ProjectTab.owning("checks") == .checks && ProjectTab.owning("sla") == .clocks && ProjectTab.owning("triage") == .advanced && ProjectTab.owning("x_newer") == .advanced)
        #expect(ProjectTab.allCases.count == 9, "1–9 pick them")
        #expect(Set(ProjectTab.allCases.flatMap { t in ProjectSettings.tabKeys.filter { ProjectTab.owning($0) == t } }) == ProjectSettings.tabKeys)
        #expect(ProjectComplianceTab.title("us_privacy") == "US privacy")
    }
}

/// Renders Settings → Machine → Projects, its Add sheet and each tab of a project's modal, light and dark.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/ProjectsSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct ProjectsSnapshot {
    let machine = FakeMachine()
    var client: MachineClient { MachineClient(transport: machine, tokenPath: "/nowhere", token: { "t" }) }

    static let settings = #"""
    {"rev":7,"source":"imported","importedAt":"2026-11-30T10:12:00Z",
     "values":{
      "policy":{"qa":"web","monthly_budget_usd":40,"max_concurrent":2},
      "checks":[{"name":"unit","run":"pnpm test","paths":["src/**"],"minutes":4,"secrets":["NPM_TOKEN"]},{"name":"e2e","run":"pnpm e2e","cwd":"apps/web","coverage":"coverage/lcov.info","secrets":["E2E_PASSWORD"]}],
      "services":{"postgres":{"image":"postgres:16","ready":"pg_isready","env":{"POSTGRES_PASSWORD":"luna"},"exports":{"DATABASE_URL":"postgres://postgres:luna@postgres/app"}}},
      "toolchains":{"node":"24","pnpm":"10"},
      "jira":{"site":"acme.atlassian.net","project":"PLAT","intake":{"jql":"project = PLAT AND labels = luna","every":"15m"},"on":{"implementing":"In Progress","awaiting_ship":"In Review","closed":"Done"},"comments":"milestones","branch":"{type}/{key}-{slug}"},
      "sla":{"gate":"4h","stage":{"implementing":"8h"},"cycle":"3d"},
      "freeze":[{"from":"2026-12-20","to":"2027-01-04","reason":"Holidays"}],
      "engines":{"implementing":"codex:sol","reviewing":"claude:opus"},"effort":{"plan":"high"},"limits":{"implementing":{"max_turns":200,"minutes":60}},
      "budget":{"engines":{"openai:sol":10}},
      "ship":{"merge":{"method":"squash","queue":false},"auto_merge":"low","release_owners":["higor"],"max_fix_rounds":3},
      "review":{"shard_lines":4000,"quiet_minutes":20},
      "qa_targets":[{"name":"staging","url":"https://staging.acme.dev","credential":"env:QA_PASSWORD"}],
      "evidence":{"retention_days":30,"video_budget_s":90},
      "compliance":["soc2","gdpr"],
      "triage":{"max_questions":3},"verify":{"ci_rounds":2},"sandbox":{"egress":{"allow":["registry.npmjs.org"]}}
     },
     "effective":{"policy":{"qa":"web","monthly_budget_usd":40,"max_concurrent":2,"auto_approve_plan_minutes":30,"graph":"on","holdout_cases":true},"sla":{"gate":"4h","cycle":"3d","archive":"14d"},"review":{"max_shards":12}},
     "secrets":[{"name":"NPM_TOKEN","set":true},{"name":"E2E_PASSWORD","set":false}]}
    """#

    func draw(_ view: some View, _ name: String, width: CGFloat? = nil) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            let hosting = NSHostingView(rootView: view.frame(width: width, alignment: .leading).background(SettingsTheme.page).tint(SettingsTheme.accent).lunaEnvironment())
            hosting.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            hosting.frame = CGRect(origin: .zero, size: hosting.fittingSize)
            hosting.layoutSubtreeIfNeeded()
            let rep = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
            hosting.cacheDisplay(in: hosting.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
        }
    }

    func desks() async throws -> (ProjectDesk, ProjectSettingsDesk) {
        machine.answer("GET /projects", 200, MachineGroupSnapshot.projects)
        machine.answer("GET /projects/p1/settings", 200, Self.settings)
        machine.answer("GET /planner/project", 200, #"{"items":[{"id":"p1","seq":12,"name":"app","prefix":"APP","hue":4,"client":{"engine":"codex","mode":"acceptEdits","maxRuns":3}}],"seq":50}"#)
        machine.answer("GET /planner/recipe", 200, #"{"items":[{"id":"r1","seq":2,"name":"Bugfix"}],"seq":50}"#)
        machine.answer("GET /budgets", 200, #"{"budgets":[{"scope":"project","id":"p1","limitUsd":40,"spentUsd":12.4,"window":"month","rev":6}]}"#)
        let list = ProjectDesk { [client] in client }
        await list.load()
        let one = list.opening(try #require(list.projects?.first { $0.id == "p1" }))
        await one.load()
        return (list, one)
    }

    @Test func theListAndAdd() async throws {
        let (list, _) = try await desks()
        let budgets = BudgetDesk { [client] in client }
        try draw(VStack(alignment: .leading, spacing: 12) {
            Text("Projects").font(.system(size: 22, weight: .bold)).padding(.bottom, 8)
            ProjectsPane(desk: list, budgets: budgets, picked: "p1")
        }.padding(28), "machine-projects", width: 612)
        try draw(ProjectAddSheet(desk: list, close: {}), "machine-projects-add")
        try draw(ProjectSecretSheet(project: "acme/app", name: "E2E_PASSWORD", isSet: false, close: {}, send: { _ in nil }), "machine-projects-secret")
    }

    @Test func everyTabOfTheModal() async throws {
        let (_, desk) = try await desks()
        for tab in ProjectTab.allCases {
            try draw(ScrollView { ProjectSettingsSheet(desk: desk, close: {}, tab: tab) }.frame(width: 760, height: 680), "machine-project-\(tab.rawValue)")
        }
    }

    @Test func aRefusalAndAnEditWaiting() async throws {
        let (_, desk) = try await desks()
        desk.edit { $0.setInt(5, "policy", "max_concurrent") }
        machine.answer("PATCH /projects/p1/settings", 422, #"{"error":"invalid","message":"m","issues":[{"path":["policy","max_concurrent"],"message":"must be at most the machine's 3"}]}"#)
        await desk.save()
        try draw(ProjectSettingsSheet(desk: desk, close: {}, tab: .general).frame(width: 760, height: 680), "machine-project-refused")
    }
}
