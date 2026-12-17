import AppKit
import LunaDesign
import LunaMachine
import SwiftUI
import Testing
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Jira on the Luna machine to PNGs, light and dark, for a person to compare with the studies (JiraWindow,
/// JiraImport, JiraSettings, JiraAddSite): two sites, one whose token ends soon. Nothing is asked of a network. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild … test -only-testing:LunaTests/JiraMachineSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct JiraMachineSnapshot {
    typealias F = JiraFixture
    private let acme = "acme.atlassian.net", home = "higoralves.atlassian.net"
    private let machine = StubJiraMachine()

    private static func day(_ offset: Int) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = F.zone
        let c = cal.dateComponents([.year, .month, .day], from: cal.date(byAdding: .day, value: offset, to: Date())!)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    private func facts(problem: String? = nil) -> [JiraSiteFacts] {
        let me = JiraAccount(accountId: "H1", displayName: "Higor Alves", email: nil, timeZone: "America/Sao_Paulo")
        return [JiraSiteFacts(site: acme, account: me, readAt: Date().addingTimeInterval(-180)),
                JiraSiteFacts(site: home, account: me, tokenExpires: Calendar.current.date(byAdding: .day, value: 11, to: Date()), readAt: Date().addingTimeInterval(-180),
                              problem: problem, isRefused: problem != nil)]
    }

    private func seed(state: JiraStore.State = .connected, problem: String? = nil, offline: String? = nil, sites: [JiraSiteFacts]? = nil) {
        let board = BoardStore.shared
        board.update { $0 = Board() }
        let luna = board.addProject(named: "luna-notch")
        board.editProject(luna.id) { $0.prefix = "LUNA"; $0.hue = 0 }
        let site = board.addProject(named: "site")
        board.editProject(site.id) { $0.prefix = "WEB"; $0.hue = 3 }
        var assigned = F.assigned.map { i -> JiraIssue in
            var i = i
            i.site = acme
            switch i.key {
            case "PLAT-412": i.dueAt = Self.day(0)
            case "PLAT-405": i.dueAt = Self.day(4)
            case "PLAT-399": i.dueAt = Self.day(1)
            case "PLAT-418": i.dueAt = Self.day(6)
            default: break
            }
            return i
        }
        var web = F.issue("WEB-12", "Download page shows the beta DMG", status: "To do", .new, type: "Bug", due: Self.day(9))
        web.url = "https://\(home)/browse/WEB-12"
        web.site = home
        assigned.append(web)
        for (n, key, column) in [(41, "PLAT-412", BoardStage.ship.rawValue), (44, "PLAT-405", BoardStage.build.rawValue), (43, "PLAT-399", BoardStage.build.rawValue), (48, "PLAT-421", BoardStage.triage.rawValue)] {
            let issue = assigned.first { $0.key == key }!
            let t = board.addTask(title: issue.summary, column: column, project: luna.id)
            board.edit(t.id) { t in
                t.number = n
                t.jira = JiraLink(key: issue.key, url: issue.url, issueType: issue.issueType, status: issue.status, priority: issue.priority, dueAt: issue.dueAt)
            }
        }
        var plat = F.platform, webs = JiraProjectSettings(projectKey: "WEB")
        plat.site = acme
        webs.site = home
        machine.offline = offline
        JiraStore.shared.preview(JiraMachineReads(sites: sites ?? facts(problem: problem), assigned: assigned, doneThisWeek: F.done.map { var i = $0; i.site = acme; return i },
                                   intake: F.intake.prefix(2).map { var i = $0; i.site = acme; return i }, projects: [luna.id: plat, site.id: webs], state: state,
                                   readAt: Date().addingTimeInterval(-180)), machine: machine)
        let w = JiraWindow.shared
        w.preview(intake: nil, detail: assigned.first)
        w.view = .assigned; w.query = ""; w.project = nil; w.site = nil; w.toggled = []
        w.selected = assigned.first?.id
    }

    private func reset() {
        JiraStore.shared.preview(nil)
        let w = JiraWindow.shared
        w.preview()
        w.selected = nil; w.view = .assigned; w.site = nil
        BoardStore.shared.update { $0 = Board() }
    }

    private func write(_ view: some View, _ name: String, width: CGFloat, height: CGFloat? = nil) async throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            let sized = view.frame(width: width, alignment: .leading).environment(\.colorScheme, dark ? .dark : .light).tint(SettingsTheme.accent)
            let host = NSHostingView(rootView: AnyView(height.map { AnyView(sized.frame(height: $0)) } ?? AnyView(sized)).lunaEnvironment())
            host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            host.frame = CGRect(x: 0, y: 0, width: width, height: height ?? ceil(host.fittingSize.height))
            let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            // The keys' footer comes once its window is known, after this turn.
            try await Task.sleep(for: .milliseconds(300))
            host.layoutSubtreeIfNeeded()
            let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            try #require(rep.representation(using: .png, properties: [:])).write(to: dir.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
            window.contentView = nil
        }
    }

    private struct WindowView: View {
        var sidebar: CGFloat = 260
        var body: some View {
            let w = JiraWindow.shared
            let pick = w.pick(in: w.listed())
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    WindowModeSwitch(modes: AgentsView.modes(gitBadge: 0), selection: .constant(AgentsView.Mode.jira))
                        .padding(.horizontal, 10).padding(.top, 34).padding(.bottom, 8)
                    JiraSidebar()
                }
                .frame(width: sidebar).background(SidebarGround())
                JiraListView().background(SettingsTheme.page)
                if JiraStore.shared.isSetUp, let pick {
                    JiraInspector(row: pick, now: Date())
                        .frame(width: JiraInspector.width).frame(maxHeight: .infinity).background(SettingsTheme.page)
                        .overlay(alignment: .leading) { Rectangle().fill(WindowChrome.hairline).frame(width: 1) }
                }
            }
        }
    }

    @Test func theWindow() async throws {
        defer { reset() }
        seed()
        try await write(WindowView(), "jira-window", width: 1440, height: 860)
        try await write(WindowView(sidebar: 220), "jira-window-narrow", width: 1100, height: 680)
        JiraWindow.shared.selected = "\(acme)/PLAT-430"
        try await write(WindowView(), "jira-window-import", width: 1440, height: 760)
        seed(problem: "higoralves.atlassian.net refused the token (401).")
        try await write(WindowView(), "jira-window-one-site-down", width: 1440, height: 760)
        seed(state: .failed("The Luna machine isn't running at 127.0.0.1:4318."), offline: "The Luna machine isn't running at 127.0.0.1:4318.")
        try await write(WindowView(), "jira-window-offline", width: 1440, height: 760)
        seed(state: .notSetUp, sites: [])
        try await write(WindowView(), "jira-window-no-site", width: 1440, height: 420)
        JiraStore.shared.preview(nil)
        JiraWindow.shared.selected = nil
        try await write(WindowView(), "jira-window-no-machine", width: 1440, height: 420)
    }

    @Test func theSheets() async throws {
        defer { reset() }
        seed()
        var issue = F.assigned[0]
        issue.site = acme
        func sheet(_ v: some View) -> some View { v.background(WindowChrome.raised).background(SettingsTheme.page) }
        let moves = try [#"{"id":"1","name":"Done","to":{"name":"Done","category":"done"},"fields":[{"id":"resolution","name":"Resolution","required":true,"hasDefault":false,"type":"resolution","allowed":[{"id":"1","name":"Fixed"}]}]}"#,
                         #"{"id":"2","name":"Back","to":{"name":"In progress","category":"indeterminate"},"fields":[]}"#]
            .map { try JSONDecoder().decode(MachineJiraTransition.self, from: Data($0.utf8)) }
        try await write(sheet(JiraMoveSheet(issue: issue, account: "Higor Alves", machine: machine, transitions: moves, picked: "2", onDone: {})), "jira-move", width: 400)
        try await write(sheet(JiraMoveSheet(issue: issue, account: "Higor Alves", machine: machine, transitions: moves, picked: "1", onDone: {})), "jira-move-asks", width: 400)
        try await write(sheet(JiraCommentSheet(issue: issue, onDone: {})), "jira-comment", width: 380)
        try await write(sheet(JiraNewIssueSheet(projects: JiraWindow.shared.projects(), onDone: {})), "jira-new-issue", width: 420)
    }

    @Test func theImport() async throws {
        defer { reset() }
        seed()
        var issue = F.assigned[0]
        issue.key = "PLAT-450"
        issue.site = acme
        issue.labels = ["notch", "hooks"]
        let project = BoardStore.shared.board.projects.first?.id
        func model() -> JiraIssueImport {
            JiraIssueImport(issue: issue, project: project, timeZone: "America/Sao_Paulo", preference: .auto, accounts: AssistantAccounts(), apple: .available, ready: [.claude])
        }
        func sheet(_ m: JiraIssueImport) -> some View { JiraImportSheet(model: m, onDone: {}).background(WindowChrome.raised).background(SettingsTheme.page) }
        try await write(sheet(model()), "jira-import", width: 680)
        let proposed = model()
        proposed.proposal = "• Also seen on Claude Code 2.1.300 (Marta).\n• Repro: answer **Yes** in the terminal; the card stays (Higor)."
        proposed.read = 4
        proposed.phase = .proposed
        try await write(sheet(proposed), "jira-import-proposed", width: 680)
        machine.imported = .success(JiraImported(ticket: UUID(), created: true, name: "LUNA-52", column: "Triage", started: true))
        let made = model()
        await made.importToMachine(machine, triage: true)
        try await write(sheet(made), "jira-import-made", width: 680)
        machine.imported = .success(JiraImported(ticket: UUID(), created: true, name: "LUNA-52", column: "Intake", problem: "the title changed"))
        let partly = model()
        await partly.importToMachine(machine, triage: true)
        try await write(sheet(partly), "jira-import-partly", width: 680)
        machine.imported = .failure(MachineError.api(status: 409, code: "idempotency_pending", message: "the first request with this Idempotency-Key has no recorded answer: it may have been sent"))
        let unsure = model()
        await unsure.importToMachine(machine, triage: false)
        try await write(sheet(unsure), "jira-import-unsure", width: 680)
        machine.offline = "The Luna machine isn't running at 127.0.0.1:4318."
        try await write(sheet(model()), "jira-import-offline", width: 680)
    }

    // MARK: Settings

    @Test func settings() async throws {
        defer { reset() }
        seed()
        let wire = FakeMachine()
        wire.answer("GET /health", 200, #"{"ok":true,"instanceId":"i"}"#)
        wire.answer("GET /tasks", 200, "[]")
        wire.settings(.jira, enabled: true, values: ["actionItems": ["site": "acme.atlassian.net", "project": "OPS"]])
        let site = { (s: String, expires: String) in #"{"site":"\#(s)","url":"u","credential":"c","identity":{"accountId":"H1","displayName":"Higor Alves","timeZone":"America/Sao_Paulo"},"tokenExpiresAt":\#(expires),"polledAt":null,"error":null,"problem":null,"backoffUntil":null}"# }
        wire.answer("GET /jira/status", 200, #"{"configured":true,"sites":[\#(site(acme, "null")),\#(site(home, "\"\(Self.day(11))\""))]}"#)
        wire.answer("GET /jira/issues", 200, #"{"issues":[],"sites":[],"cursor":null}"#)
        wire.answer("GET /planner/project", 200, #"{"items":[],"seq":1}"#)
        let identity = { (s: String) in #"{"site":"\#(s)","accountId":"H1","displayName":"Higor Alves","timeZone":"America/Sao_Paulo"}"# }
        wire.credentials(FakeMachine.credential("c1", kind: .jira, identity: identity(acme)), FakeMachine.credential("c2", kind: .jira, last4: "77c1", identity: identity(home)))
        let fake = FakeHost()
        let client = MachineClient(transport: wire, tokens: fake.tokens)
        let c = MachineConnection(client: client, isTestHost: false, host: fake.host, running: { _ in [] }, workspace: NotificationCenter(), pause: { _ in try await Task.sleep(for: .milliseconds(20)) })
        let d = MachineJiraDomain(link: c.link, pause: { _ in })
        c.register(d)
        c.configurationChanged()
        await eventually("live") { d.status == .live }
        let desk = JiraMappingDesk { client }, credentials = CredentialDesk(.jira) { client }
        await desk.load()
        await credentials.load()
        func pane() -> some View { MachineJiraSettings(domain: d, desk: desk, credentials: credentials).padding(26).background(SettingsTheme.page) }
        try await write(pane(), "jira-settings", width: 556)
        // The same send edited on the machine meanwhile.
        wire.respond("PATCH /settings/jira") { _ in (409, FakeMachine.refusal("stale_rev", "the jira settings changed", #"{"area":"jira","rev":9,"enabled":true,"values":{"actionItems":{"site":"acme.atlassian.net","project":"OTHER"}}}"#)) }
        await desk.edit { $0.setting(.actionItems, site: "acme.atlassian.net", project: "ENG") }
        try await write(pane(), "jira-settings-conflict", width: 556)
        wire.fail("GET /health", .cannotConnectToHost)
        wire.drop()
        await eventually("down") { if case .down = d.status { true } else { false } }
        try await write(pane(), "jira-settings-offline", width: 556)
        fake.on = false
        c.configurationChanged()
        try await write(MachineCredentialForm(kind: .jira, title: "Add a site", place: "the Luna machine on this Mac", verb: "Add", close: {}, send: { _ in }).background(SettingsTheme.page), "jira-add-site", width: 460)
    }
}
