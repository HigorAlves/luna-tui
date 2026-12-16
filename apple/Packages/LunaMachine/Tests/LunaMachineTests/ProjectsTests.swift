import Foundation
import Testing
@testable import LunaMachine

private func fixture(_ name: String) throws -> String {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
}

private func read<T: Decodable>(_ json: String, as type: T.Type = T.self) throws -> T { try JSONDecoder().decode(T.self, from: Data(json.utf8)) }

/// A scripted machine for the projects routes: answers by "METHOD path" in order, keeps every request.
private final class Projects: MachineTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [String: [(Int, String)]] = [:]
    private(set) var log: [URLRequest] = []

    func on(_ key: String, _ status: Int = 200, _ body: String) { lock.withLock { answers[key, default: []].append((status, body)) } }
    /// From now on `key` answers this, whatever it answered before.
    func now(_ key: String, _ status: Int = 200, _ body: String) { lock.withLock { answers[key] = [(status, body)] } }
    func requests(_ key: String) -> [URLRequest] { lock.withLock { log.filter { "\($0.httpMethod ?? "") \($0.url!.path())" == key } } }
    func body(_ key: String) -> WireValue? { requests(key).last?.httpBody.flatMap { try? JSONDecoder().decode(WireValue.self, from: $0) } }

    func data(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let key = "\(request.httpMethod ?? "") \(request.url!.path())"
        let (status, body) = lock.withLock { () -> (Int, String) in
            log.append(request)
            guard var list = answers[key], !list.isEmpty else { return (404, #"{"error":"not_found","message":"nothing at \#(key)"}"#) }
            let first = list.count > 1 ? list.removeFirst() : list[0]
            answers[key] = list
            return first
        }
        return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }

    func lines(for request: URLRequest) async throws -> (HTTPURLResponse, AsyncThrowingStream<String, Error>) {
        (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, AsyncThrowingStream { $0.finish() })
    }

    var client: MachineClient { MachineClient(transport: self, tokenPath: "/tmp/token", token: { "t" }) }
}

private let appID = "6f1c0f6e-1b6a-4c55-9a0e-3d1f2b7c9a01"

/// RFC 7396 as the machine lays a patch over what it has: the round trip a diff must survive.
private func apply(_ patch: [String: WireValue], to target: [String: WireValue]) -> [String: WireValue] {
    var out = target
    for (key, part) in patch {
        switch part {
        case .null: out[key] = nil
        case .object(let inner):
            let had: [String: WireValue] = if case .object(let o)? = out[key] { o } else { [:] }
            out[key] = .object(apply(inner, to: had))
        default: out[key] = part
        }
    }
    return out
}

@Suite struct MergePatchTests {
    @Test func onlyWhatChangedGoesAndAKeyGoneIsNull() {
        let base: [String: WireValue] = ["policy": ["qa": "web", "max_concurrent": 2], "checks": [["name": "unit"]], "sla": ["gate": "4h"]]
        let target: [String: WireValue] = ["policy": ["qa": "web", "max_concurrent": 3], "checks": [["name": "unit"], ["name": "lint"]]]
        let patch = MergePatch.diff(from: base, to: target)
        #expect(patch == ["policy": ["max_concurrent": 3], "checks": [["name": "unit"], ["name": "lint"]], "sla": .null])
        #expect(apply(patch, to: base) == target)
        #expect(MergePatch.diff(from: base, to: base).isEmpty)
    }

    @Test func aNestedKeyRemovedIsNullInsideItsObject() {
        let patch = MergePatch.diff(from: ["jira": ["project": "PLAT", "branch": "x"]], to: ["jira": ["project": "PLAT"]])
        #expect(patch == ["jira": ["branch": .null]])
    }

    @Test func atDepthOneAChangedObjectGoesWhole() {
        let base: [String: WireValue] = ["intervals": ["githubPrsSeconds": 60, "graphMinutes": 30], "maxConcurrent": 3]
        var target = base
        target["intervals"] = ["githubPrsSeconds": 90, "graphMinutes": 30]
        #expect(MergePatch.diff(from: base, to: target, depth: 1) == ["intervals": ["githubPrsSeconds": 90, "graphMinutes": 30]])
    }
}

@Suite struct ProjectWireTests {
    @Test func theListReadsWholeAndNamesNoPath() throws {
        let list = try read(try fixture("projects"), as: [String: [MachineProject]].self)["projects"] ?? []
        #expect(list.count == 2)
        let app = try #require(list.first)
        #expect(app.repo == "github.com/acme/app" && app.slug == "acme/app" && app.prefix == "APP" && app.hue == 212 && app.rev == 3)
        #expect(app.checkout == .init(linked: true, cloned: false) && app.settings.rev == 7 && app.settings.source == .imported)
        let site = list[1]
        #expect(site.settings.source == MachineProject.Source.none && site.problems.first?.code == "no_settings" && site.prefix == nil)
    }

    /// A project can be switched off (`active`): read from the list, true when an older machine doesn't say; switched
    /// by its own PATCH on its rev, like a name or a prefix.
    @MainActor @Test func aProjectIsSwitchedOnAndOff() async throws {
        let off = #"{"id":"p9","repo":"github.com/acme/new","rev":3,"active":false,"checkout":{"linked":true,"cloned":false},"settings":{"rev":0,"source":"none"},"problems":[]}"#
        let older = #"{"id":"p8","repo":"github.com/acme/old","rev":1,"checkout":{"linked":true,"cloned":false},"settings":{"rev":0,"source":"none"},"problems":[]}"#
        #expect(try read(off, as: MachineProject.self).active == false)
        #expect(try read(older, as: MachineProject.self).active, "a machine that doesn't say: on")
        #expect(MachineProjectPatch(active: false).isEmpty == false)

        let m = Projects()
        m.on("GET /projects", 200, #"{"projects":[\#(older)]}"#)
        let desk = await ProjectDesk(client: { m.client })
        await desk.load()
        let on = #"{"id":"p8","repo":"github.com/acme/old","rev":2,"active":false,"checkout":{"linked":true,"cloned":false},"settings":{"rev":0,"source":"none"},"problems":[]}"#
        m.on("PATCH /projects/p8", 200, on)
        let project = try #require(await desk.projects?.first)
        #expect(await desk.setActive(project, false) == nil)
        #expect(m.requests("PATCH /projects/p8").last?.value(forHTTPHeaderField: "If-Match") == "1")
        #expect(m.body("PATCH /projects/p8") == ["active": false], "only active")
        #expect(await desk.projects?.first?.active == false && desk.projects?.first?.rev == 2, "the machine's answer is kept")
    }

    @Test func thePlannersProjectSaysWhetherItIsOn() throws {
        let on: PlannerProject = try read(#"{"id":"p1","seq":4,"name":"Luna","archived":false}"#)
        let off: PlannerProject = try read(#"{"id":"p1","seq":4,"name":"Luna","archived":false,"active":false}"#)
        #expect(on.active && !off.active)
    }

    @Test func theRoutesAreTheContracts() async throws {
        let m = Projects()
        m.on("GET /projects", 200, try fixture("projects"))
        #expect(try await m.client.projects().count == 2)

        let one = #"{"id":"p9","repo":"github.com/acme/new","slug":"acme/new","name":"new","rev":1,"checkout":{"linked":false,"cloned":true},"settings":{"rev":0,"source":"none","importedAt":null},"problems":[]}"#
        m.on("POST /projects", 201, one)
        _ = try await m.client.addProject(repo: "acme/new", clone: true, key: "k-1")
        let posted = try #require(m.requests("POST /projects").last)
        #expect(posted.value(forHTTPHeaderField: "Idempotency-Key") == "k-1" && m.body("POST /projects") == ["repo": "acme/new", "clone": true])

        m.on("PATCH /projects/p9", 200, one)
        _ = try await m.client.patchProject("p9", MachineProjectPatch(prefix: .some("NEW"), hue: .some(nil)), rev: 1)
        #expect(m.requests("PATCH /projects/p9").last?.value(forHTTPHeaderField: "If-Match") == "1")
        #expect(m.body("PATCH /projects/p9") == ["prefix": "NEW", "hue": .null], "only what is named; a nil taken away")

        m.on("GET /projects/\(appID)/settings", 200, try fixture("project-settings"))
        let s = try await m.client.projectSettings(appID)
        #expect(s.rev == 7 && s.source == .imported && s.secrets.map(\.name) == ["NPM_TOKEN", "E2E_PASSWORD"] && s.secrets[0].isSet && !s.secrets[1].isSet)

        m.on("PUT /projects/\(appID)/secrets/NPM_TOKEN", 204, "")
        try await m.client.setProjectSecret(appID, name: "NPM_TOKEN", value: ProjectSecretValue("npm_abc"))
        #expect(m.body("PUT /projects/\(appID)/secrets/NPM_TOKEN") == ["value": "npm_abc"])
        #expect(String(describing: ProjectSecretValue("npm_abc")) == "secret", "printed, a secret says nothing of itself")
        m.on("DELETE /projects/\(appID)/secrets/NPM_TOKEN", 204, "")
        try await m.client.removeProjectSecret(appID, name: "NPM_TOKEN")

        m.on("POST /projects/\(appID)/settings/reset", 200, try fixture("project-settings"))
        m.on("POST /projects/\(appID)/settings/import", 404, #"{"error":"no_file","message":"no luna.yaml"}"#)
        _ = try await m.client.resetProjectSettings(appID)
        await #expect { try await m.client.importProjectSettings(appID) } throws: { ($0 as? MachineError)?.code == "no_file" }
        #expect(MachineClient.ProjectPaths.secret(appID, "A B").encoded == "/projects/\(appID)/secrets/A%20B")
    }

    @Test func aPatchIsAMergePatchOnTheSettingsRevAndInvalidComesBackByPath() async throws {
        let m = Projects()
        m.on("PATCH /projects/\(appID)/settings", 422, #"{"error":"invalid","message":"m","issues":[{"path":["checks",0,"run"],"message":"must not be empty"}]}"#)
        let answer = try await m.client.patchProjectSettings(appID, ["checks": [["name": "unit", "run": ""]]], rev: 7)
        #expect(answer == .invalid([ProjectSettingsIssue(path: ["checks", "0", "run"], message: "must not be empty")]))
        #expect(m.requests("PATCH /projects/\(appID)/settings").last?.value(forHTTPHeaderField: "If-Match") == "7")
        #expect(ProjectSettingsIssue(path: ["checks", "0", "run"], message: "").place == "checks › 0 › run")

        let other = Projects()
        other.on("PATCH /projects/\(appID)/settings", 422, #"{"error":"unprocessable","message":"the machine can't"}"#)
        await #expect(throws: MachineError.api(status: 422, code: "unprocessable", message: "the machine can't")) {
            try await other.client.patchProjectSettings(appID, [:], rev: 7)
        }

        m.on("POST /projects/\(appID)/settings/check", 200, #"{"ok":false,"issues":[{"path":["sandbox","cpu"],"message":"at most 128"}]}"#)
        let check = try await m.client.checkProjectSettings(appID, values: ["sandbox": ["cpu": 999]])
        #expect(!check.ok && check.issues.first?.path == ["sandbox", "cpu"] && m.body("POST /projects/\(appID)/settings/check") == ["values": ["sandbox": ["cpu": 999]]])
    }

    @Test func projectChangedIsAChangeWithItsId() {
        let message = StreamMessage.read(ServerSentEvent(event: "project.changed", data: #"{"type":"project.changed","id":"p1"}"#))
        guard case .changed(let change) = message else { Issue.record("not a change: \(message)"); return }
        #expect(change.area == .project && change.id == "p1")
    }
}

@Suite struct ProjectSettingsTests {
    private func settings() throws -> ProjectSettingsRead { try read(try fixture("project-settings")) }

    @Test func theTabsReadAndWriteByPathAndKeepWhatTheyDontKnow() throws {
        var s = try settings().values
        #expect(s.string("policy", "qa") == "web" && s.number("policy", "monthly_budget_usd") == 40 && s.number("policy", "max_concurrent") == 2)
        #expect(s.texts("toolchains") == ["node": "24", "pnpm": "10"])
        #expect(s.string("jira", "intake", "jql") == "project = PLAT AND labels = luna")
        s.setInt(3, "policy", "max_concurrent")
        s.setString("", "jira", "branch")
        s.setString(nil, "policy", "graph")
        #expect(s.number("policy", "max_concurrent") == 3 && s["jira", "branch"] == nil && s["policy", "graph"] == nil)
        // A check keeps a field Luna doesn't edit.
        var checks = s.checks
        #expect(checks.first?.name == "unit" && checks.first?.paths == ["src/**"] && checks.first?.secrets == ["NPM_TOKEN"] && checks.first?.minutes == 4)
        checks[0].run = "pnpm test --run"
        checks.append(ProjectCheck(name: "lint", run: "pnpm lint"))
        s.checks = checks
        #expect(s["checks"] == [["name": "unit", "run": "pnpm test --run", "paths": ["src/**"], "minutes": 4, "secrets": ["NPM_TOKEN"], "retries": 2], ["name": "lint", "run": "pnpm lint"]])
        // An object emptied goes with it.
        var t = ProjectSettings(values: ["sla": ["gate": "4h"]])
        t.setString(nil, "sla", "gate")
        #expect(t.values.isEmpty)
    }

    @Test func advancedIsEverySectionNoTabOwnsAndTheTabsKeysAreRefusedThere() throws {
        let s = try settings().values
        #expect(Set(s.advanced.keys) == ["triage", "verify", "x_newer"])
        let text = ProjectSettings.text(s.advanced)
        #expect(text.contains("\"max_questions\" : 3") && text.contains("x_newer"))
        guard case .success(let back) = ProjectSettings.sections(text) else { Issue.record("its own text reads back"); return }
        #expect(back == s.advanced)
        #expect(s.replacingAdvanced(["triage": ["max_questions": 5]]).values["verify"] == nil)
        #expect(s.replacingAdvanced(["triage": ["max_questions": 5]]).values["policy"] == s.values["policy"])
        if case .failure(let why) = ProjectSettings.sections("{\"policy\":{}}") { #expect(why.words.contains("policy")) } else { Issue.record("a tab's key refused") }
        if case .failure = ProjectSettings.sections("[1]") {} else { Issue.record("not an object") }
        if case .failure = ProjectSettings.sections("{nope") {} else { Issue.record("not JSON") }
    }

    @Test func servicesLinesReadBack() {
        #expect(ProjectService.map("A=1\n B = two \nbad\n=x") == ["A": "1", "B": "two"])
        #expect(ProjectService.lines(["B": "2", "A": "1"]) == "A=1\nB=2")
    }

    @Test func theMachineWideValuesAndItsFixedList() throws {
        let area: MachineSettingsArea = try read(try fixture("settings-machine"))
        #expect(area.area == .machine && area.rev == 4)
        #expect(area.fixed.map(\.name) == ["MACHINE_PORT", "DATABASE_URL", "MACHINE_RUN_SLOTS"] && area.fixed[1].value == nil && area.fixed[2].value == "4")
        var v = MachineWideValues(values: area.values)
        #expect(v.maxConcurrent == 3 && v.maxPerStage == nil && v.dayBudgetUsd == 25.5 && v.engineBudgets == ["openai:sol": 10])
        #expect(v.githubPrsSeconds == 60 && v.shipPollMinutes == nil && v.intakeRepos == ["acme/app"] && v.runsDays == 30 && v.slaCycle == "off")
        v.githubPrsSeconds = 120
        #expect(MergePatch.diff(from: area.values, to: v.values, depth: 1) == ["intervals": ["githubPrsSeconds": 120, "shipPollMinutes": .null, "graphMinutes": 30]])
        #expect(MachineSettingsArea.Name(rawValue: "machine") == .machine)
    }

    @Test func plannerValuesHaveTheMachinesDefaults() {
        var p = PlannerValues(values: [:])
        #expect(p.timeZone == "UTC" && p.workdayMinutes == 360 && p.dayStartsAt == 480 && p.rituals)
        p.planningAt = 570
        #expect(p.values == ["planningAt": 570] && PlannerValues.clock(570) == "09:30")
    }
}

@MainActor
@Suite struct ProjectDeskTests {
    @Test func addTakesAnyLinkAndSendsOwnerName() async throws {
        #expect(ProjectDesk.repo("https://github.com/acme/app.git") == "acme/app")
        #expect(ProjectDesk.repo("github.com/acme/app/") == "acme/app")
        #expect(ProjectDesk.repo("git@github.com:acme/app.git") == "acme/app")
        #expect(ProjectDesk.repo("acme") == nil && ProjectDesk.repo("acme/../x") == nil && ProjectDesk.repo("a/b/c") == nil)
        let m = Projects()
        m.on("GET /projects", 200, try fixture("projects"))
        m.on("POST /projects", 201, #"{"id":"p9","repo":"github.com/acme/new","rev":1,"checkout":{"linked":true,"cloned":false},"settings":{"rev":0,"source":"none"},"problems":[]}"#)
        let desk = ProjectDesk(client: { m.client }, newKey: { "key-1" })
        await desk.load()
        #expect(desk.projects?.map(\.slug) == ["acme/app", "acme/site"])
        #expect(await desk.add("nonsense", clone: false) != nil)
        #expect(m.requests("POST /projects").isEmpty, "nothing sent for what can't be a repository")
        #expect(await desk.add("https://github.com/acme/new", clone: false) == nil)
        #expect(desk.projects?.map(\.slug) == ["acme/app", "acme/new", "acme/site"] && m.body("POST /projects") == ["repo": "acme/new"])
    }

    private func opened(_ m: Projects) async throws -> ProjectSettingsDesk {
        m.on("GET /projects", 200, try fixture("projects"))
        m.on("GET /projects/\(appID)/settings", 200, try fixture("project-settings"))
        m.on("GET /planner/project", 200, #"{"items":[{"id":"\#(appID)","seq":12,"name":"app","prefix":"APP","hue":212,"repo":"github.com/acme/app","archived":false,"budgetUsd":40,"client":{"engine":"codex","maxRuns":3,"x_future":true}}],"seq":50}"#)
        m.on("GET /planner/recipe", 200, #"{"items":[{"id":"0b7e2c9d-6a4f-4e1b-8c3a-55aa77bb9902","seq":2,"name":"Bugfix"},{"id":"1b7e2c9d-6a4f-4e1b-8c3a-55aa77bb9903","seq":3,"name":"Audit"}],"seq":50}"#)
        m.on("GET /budgets", 200, #"{"budgets":[{"scope":"project","id":"\#(appID)","limitUsd":40,"spentUsd":12.4,"window":"month","rev":6}]}"#)
        let list = ProjectDesk(client: { m.client })
        await list.load()
        let desk = list.opening(try #require(list.projects?.first))
        await desk.load()
        return desk
    }

    @Test func saveSendsOnlyTheChangeOnTheRevItWasReadAt() async throws {
        let m = Projects()
        let desk = try await opened(m)
        #expect(!desk.isDirty)
        desk.edit { $0.setInt(4, "policy", "max_concurrent"); $0.setString(nil, "sla", "cycle") }
        #expect(desk.isDirty && desk.patch == ["policy": ["max_concurrent": 4], "sla": ["cycle": .null]])
        let saved = try fixture("project-settings").replacingOccurrences(of: #""rev":7"#, with: #""rev":8"#)
        m.on("PATCH /projects/\(appID)/settings", 200, saved)
        #expect(await desk.save())
        #expect(m.requests("PATCH /projects/\(appID)/settings").last?.value(forHTTPHeaderField: "If-Match") == "7")
        #expect(desk.read?.rev == 8 && !desk.isDirty)
    }

    /// The machine refuses `jira.intake` without a `jql` ("expected string, received undefined"). Take in cleared
    /// while Every stays (the fixture has both), or an Every typed with no Take in, sends the intake away, never half of it.
    @Test func anIntakeWithoutAJQLIsNeverSent() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.edit { $0.setString(nil, "jira", "intake", "jql") }
        #expect(desk.patch == ["jira": ["intake": .null]], "no JQL, no intake: Every goes with it")
        desk.edit { $0.setString("project = APP", "jira", "intake", "jql") }
        #expect(desk.patch == ["jira": ["intake": ["jql": "project = APP"]]], "a JQL again keeps the Every that was there")
        desk.edit { $0[ "jira", "intake"] = nil; $0.setString("30m", "jira", "intake", "every") }
        #expect(desk.patch == ["jira": ["intake": .null]], "an Every alone is not sent")
        desk.edit { $0.setString("project = APP", "jira", "intake", "jql") }
        #expect(desk.patch == ["jira": ["intake": ["jql": "project = APP", "every": "30m"]]])
    }

    @Test func aStaleRevAdoptsTheMachinesVersionAndSaysSo() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.edit { $0.setString("none", "policy", "qa") }
        m.on("PATCH /projects/\(appID)/settings", 409, #"{"error":"stale_rev","message":"changed","current":{"rev":9,"source":"person","importedAt":null,"values":{"policy":{"qa":"web"}},"effective":{},"secrets":[]}}"#)
        #expect(await desk.save() == false)
        #expect(desk.read?.rev == 9 && desk.shown.string("policy", "qa") == "web" && !desk.isDirty)
        #expect(desk.notice?.contains("changed on the Harness") == true)
    }

    @Test func invalidStaysAsTypedWithItsIssues() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.edit { $0.checks = [ProjectCheck(name: "unit", run: "")] }
        m.on("PATCH /projects/\(appID)/settings", 422, #"{"error":"invalid","message":"m","issues":[{"path":["checks",0,"run"],"message":"must not be empty"}]}"#)
        #expect(await desk.save() == false)
        #expect(desk.issues.first?.place == "checks › 0 › run" && desk.isDirty)
    }

    @Test func advancedIsCheckedBeforeItIsSavedAndNotSavedWhenRefused() async throws {
        let m = Projects()
        let desk = try await opened(m)
        m.on("POST /projects/\(appID)/settings/check", 200, #"{"ok":false,"issues":[{"path":["triage","max_questions"],"message":"at most 10"}]}"#)
        #expect(await desk.saveAdvanced(#"{"triage":{"max_questions":99}}"#) == false)
        #expect(m.requests("PATCH /projects/\(appID)/settings").isEmpty && desk.issues.first?.path == ["triage", "max_questions"])
        // What was sent to check is the whole: the tabs' part kept, the advanced part replaced.
        guard case .object(let checked)? = m.body("POST /projects/\(appID)/settings/check")?.objectValue?["values"] else { Issue.record("values sent"); return }
        #expect(checked["policy"] != nil && checked["verify"] == nil && checked["triage"] == ["max_questions": 99])

        let m2 = Projects()
        let ok = try await opened(m2)
        m2.on("POST /projects/\(appID)/settings/check", 200, #"{"ok":true,"issues":[]}"#)
        m2.on("PATCH /projects/\(appID)/settings", 200, try fixture("project-settings"))
        #expect(await ok.saveAdvanced(#"{"triage":{"max_questions":4},"verify":{"ci_rounds":2},"x_newer":{"kept":true}}"#))
        #expect(m2.body("PATCH /projects/\(appID)/settings") == ["triage": ["max_questions": 4]])
        #expect(await ok.saveAdvanced("{oops") == false && ok.issues.first?.path == [])
    }

    @Test func theProjectsOwnFieldsGoOnTheirOwnRev() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.fields.prefix = "plat"
        #expect(desk.isDirty)
        m.on("PATCH /projects/\(appID)", 200, #"{"id":"\#(appID)","repo":"github.com/acme/app","prefix":"PLAT","rev":4,"checkout":{"linked":true,"cloned":false},"settings":{"rev":7,"source":"imported"},"problems":[]}"#)
        #expect(await desk.save())
        #expect(m.body("PATCH /projects/\(appID)") == ["prefix": "plat"] && m.requests("PATCH /projects/\(appID)").last?.value(forHTTPHeaderField: "If-Match") == "3")
        #expect(desk.project.rev == 4 && !desk.isDirty && m.requests("PATCH /projects/\(appID)/settings").isEmpty)
    }

    @Test func theSessionChoicesTheRecipeAndTheBudgetAreReadWithTheProject() async throws {
        let desk = try await opened(Projects())
        #expect(desk.hasExtras && desk.fields.session.engine == "codex" && desk.fields.session.maxRuns == 3 && desk.fields.budget == 40)
        #expect(desk.recipes.map(\.name) == ["Audit", "Bugfix"] && !desk.isDirty)
    }

    @Test func oneSaveSendsEachPartOnItsOwnRevInOrderAndKeepsTheClientKeysItDoesntKnow() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.fields.prefix = "NEW"
        desk.fields.session.model = "gpt-6"
        desk.fields.budget = 55
        desk.edit { $0.setInt(4, "policy", "max_concurrent") }
        m.on("PATCH /projects/\(appID)", 200, #"{"id":"\#(appID)","repo":"github.com/acme/app","prefix":"NEW","rev":4,"checkout":{"linked":true,"cloned":false},"settings":{"rev":7,"source":"imported"},"problems":[]}"#)
        m.on("PATCH /projects/\(appID)/settings", 200, try fixture("project-settings"))
        m.now("GET /planner/project", 200, #"{"items":[{"id":"\#(appID)","seq":13,"name":"app","prefix":"NEW","client":{"engine":"codex","maxRuns":3,"x_future":true}}],"seq":51}"#)
        m.on("PATCH /planner/project/\(appID)", 200, #"{"id":"\#(appID)","seq":14,"name":"app","prefix":"NEW","client":{"engine":"codex","model":"gpt-6","maxRuns":3,"x_future":true}}"#)
        m.on("PUT /budgets/project/\(appID)", 200, #"{"scope":"project","id":"\#(appID)","limitUsd":55,"spentUsd":12.4,"window":"month","rev":7}"#)
        #expect(await desk.save())
        let order = m.log.map { "\($0.httpMethod ?? "") \($0.url!.path())" }.filter { !$0.hasPrefix("GET") }
        #expect(order == ["PATCH /projects/\(appID)", "PATCH /projects/\(appID)/settings", "PATCH /planner/project/\(appID)", "PUT /budgets/project/\(appID)"])
        #expect(m.requests("PATCH /planner/project/\(appID)").last?.value(forHTTPHeaderField: "If-Match") == "13", "the seq it has now, after the name and prefix moved it")
        #expect(m.body("PATCH /planner/project/\(appID)") == ["client": ["engine": "codex", "model": "gpt-6", "maxRuns": 3, "x_future": true]])
        #expect(m.requests("PUT /budgets/project/\(appID)").last?.value(forHTTPHeaderField: "If-Match") == "6" && !desk.isDirty && desk.base.budget == 55)
    }

    @Test func aRefusedPartStopsTheRestAndKeepsWhatWasTyped() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.fields.session.engine = "nope"
        desk.fields.budget = 99
        m.now("GET /planner/project", 200, #"{"items":[{"id":"\#(appID)","seq":13,"name":"app","client":{}}],"seq":51}"#)
        m.on("PATCH /planner/project/\(appID)", 422, #"{"error":"invalid","message":"client: engine isn't one the machine knows"}"#)
        #expect(await desk.save() == false)
        #expect(desk.problem == "client: engine isn't one the machine knows" && desk.fields.session.engine == "nope" && desk.fields.budget == 99)
        #expect(m.requests("PUT /budgets/project/\(appID)").isEmpty)
    }

    /// Everything edited at once: the project's prefix, a settings change, session choices and the budget.
    private func editedEverything(_ m: Projects) async throws -> ProjectSettingsDesk {
        let desk = try await opened(m)
        desk.fields.prefix = "NEW"
        desk.edit { $0.setInt(4, "policy", "max_concurrent") }
        desk.fields.session.model = "gpt-6"
        desk.fields.budget = 55
        m.now("GET /planner/project", 200, #"{"items":[{"id":"\#(appID)","seq":13,"name":"app","client":{}}],"seq":51}"#)
        return desk
    }
    private let projectOK = #"{"id":"\#(appID)","repo":"github.com/acme/app","prefix":"NEW","rev":4,"checkout":{"linked":true,"cloned":false},"settings":{"rev":7,"source":"imported"},"problems":[]}"#

    @Test func aRefusedSettingsStepSaysWhatWasKeptAndWhatWasnt() async throws {
        let m = Projects()
        let desk = try await editedEverything(m)
        m.on("PATCH /projects/\(appID)", 200, projectOK)
        m.on("PATCH /projects/\(appID)/settings", 500, #"{"error":"boom","message":"The machine failed."}"#)
        #expect(await desk.save() == false)
        #expect(desk.notice == "Saved: the project's fields. Not saved: settings, session choices, budget." && desk.problem == "The machine failed.")
        #expect(desk.fields.session.model == "gpt-6" && desk.fields.budget == 55 && desk.shown.number("policy", "max_concurrent") == 4, "what was typed stays")
        #expect(m.requests("PATCH /planner/project/\(appID)").isEmpty && m.requests("PUT /budgets/project/\(appID)").isEmpty)
    }

    @Test func aRefusedSessionStepKeepsTheEarlierOnesAndTheBudgetTyped() async throws {
        let m = Projects()
        let desk = try await editedEverything(m)
        m.on("PATCH /projects/\(appID)", 200, projectOK)
        m.on("PATCH /projects/\(appID)/settings", 200, try fixture("project-settings"))
        m.on("PATCH /planner/project/\(appID)", 422, #"{"error":"invalid","message":"client: no."}"#)
        #expect(await desk.save() == false)
        #expect(desk.notice == "Saved: the project's fields, settings. Not saved: session choices, budget." && desk.problem == "client: no.")
        #expect(desk.fields.budget == 55 && desk.fields.session.model == "gpt-6")
    }

    @Test func aRefusedBudgetStepIsTheOnlyOneNotSaved() async throws {
        let m = Projects()
        let desk = try await editedEverything(m)
        m.on("PATCH /projects/\(appID)", 200, projectOK)
        m.on("PATCH /projects/\(appID)/settings", 200, try fixture("project-settings"))
        m.on("PATCH /planner/project/\(appID)", 200, #"{"id":"\#(appID)","seq":14,"name":"app","client":{"model":"gpt-6"}}"#)
        m.on("PUT /budgets/project/\(appID)", 422, #"{"error":"invalid","message":"limit: too high"}"#)
        #expect(await desk.save() == false)
        #expect(desk.notice == "Saved: the project's fields, settings, session choices. Not saved: budget." && desk.problem == "limit: too high" && desk.fields.budget == 55)
    }

    @Test func aStaleSessionStepAdoptsTheMachinesChoicesAndKeepsTheBudgetTyped() async throws {
        let m = Projects()
        let desk = try await editedEverything(m)
        m.on("PATCH /projects/\(appID)", 200, projectOK)
        m.on("PATCH /projects/\(appID)/settings", 200, try fixture("project-settings"))
        m.on("PATCH /planner/project/\(appID)", 409, #"{"error":"stale_seq","message":"m","current":null}"#)
        // What the machine has by the time Luna reads it again.
        m.now("GET /planner/project", 200, #"{"items":[{"id":"\#(appID)","seq":20,"name":"app","client":{"model":"theirs"}}],"seq":60}"#)
        #expect(await desk.save() == false)
        #expect(desk.fields.session.model == "theirs" && desk.isDirty && desk.fields.budget == 55, "its choices are the machine's now, the budget stays typed")
        #expect(desk.notice == "Saved: the project's fields, settings. Not saved: session choices, budget (the session choices changed on the Harness meanwhile; Luna shows its version).")
        #expect(desk.problem == nil && m.requests("PUT /budgets/project/\(appID)").isEmpty)
    }

    @Test func aStaleSettingsStepAdoptsTheMachinesAndSaysOnlyThatWasntSaved() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.edit { $0.setInt(4, "policy", "max_concurrent") }
        desk.fields.budget = 55
        m.on("PATCH /projects/\(appID)/settings", 409, #"{"error":"stale_rev","message":"m","current":{"rev":9,"source":"person","importedAt":null,"values":{"policy":{"qa":"web"}},"effective":{},"secrets":[]}}"#)
        #expect(await desk.save() == false)
        #expect(desk.read?.rev == 9 && desk.shown.number("policy", "max_concurrent") == nil, "the settings are the machine's now")
        #expect(desk.notice == "Not saved: settings, budget (the settings changed on the Harness meanwhile; Luna shows its version).")
        #expect(desk.fields.budget == 55 && m.requests("PUT /budgets/project/\(appID)").isEmpty)
    }

    @Test func aRefusedSettingsStepMarksThemAndKeepsWhatWasTyped() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.edit { $0.setInt(999, "policy", "max_concurrent") }
        m.on("PATCH /projects/\(appID)/settings", 422, #"{"error":"invalid","message":"m","issues":[{"path":["policy","max_concurrent"],"message":"too many"}]}"#)
        #expect(await desk.save() == false)
        #expect(desk.issues.map(\.place) == ["policy › max_concurrent"] && desk.shown.number("policy", "max_concurrent") == 999 && desk.problem == nil)
        #expect(desk.notice == "Not saved: settings (the Harness refused some settings: they are marked, and what you typed stays).")
    }

    @Test func aStaleBudgetIsAdoptedAsSayingSoWhetherItIsAStaleRevOrSeq() async throws {
        for code in ["stale_rev", "stale_seq"] {
            let m = Projects()
            let desk = try await opened(m)
            desk.fields.budget = 55
            m.on("PUT /budgets/project/\(appID)", 409, #"{"error":"\#(code)","message":"m","current":{"scope":"project","id":"\#(appID)","limitUsd":70,"spentUsd":1,"window":"month","rev":9}}"#)
            #expect(await desk.save() == false)
            #expect(desk.fields.budget == 70 && desk.notice == "Not saved: budget (the budget changed on the Harness meanwhile; Luna shows its limit).", "\(code)")
        }
    }

    @Test func aStaleProjectAdoptsOnlyItsOwnFieldsAndKeepsTheRestTyped() async throws {
        let m = Projects()
        let desk = try await editedEverything(m)
        m.on("PATCH /projects/\(appID)", 409, #"{"error":"stale_rev","message":"m","current":{"id":"\#(appID)","repo":"github.com/acme/app","prefix":"THEIRS","rev":9,"checkout":{"linked":true,"cloned":false},"settings":{"rev":7,"source":"imported"},"problems":[]}}"#)
        #expect(await desk.save() == false)
        #expect(desk.fields.prefix == "THEIRS" && desk.project.rev == 9)
        #expect(desk.fields.session.model == "gpt-6" && desk.fields.budget == 55 && desk.shown.number("policy", "max_concurrent") == 4, "the other parts stay typed")
        #expect(desk.notice?.hasPrefix("Not saved: the project's fields, settings, session choices, budget (the project's name, prefix, colour or recipe changed on the Harness meanwhile") == true)
        #expect(m.requests("PATCH /projects/\(appID)/settings").isEmpty)
    }

    @Test func aClientOverTheCapIsRefusedBeforeItIsSent() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.fields.session.model = String(repeating: "m", count: ClientData.limit)
        #expect(await desk.save() == false)
        #expect(desk.problem?.contains("16 KB") == true && m.requests("PATCH /planner/project/\(appID)").isEmpty)
    }

    @Test func aMachineRecipeIsTheProjectsRecipeIdAndNothingElse() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.fields.recipeId = "0b7e2c9d-6a4f-4e1b-8c3a-55aa77bb9902"
        m.on("PATCH /projects/\(appID)", 200, #"{"id":"\#(appID)","repo":"github.com/acme/app","recipeId":"0b7e2c9d-6a4f-4e1b-8c3a-55aa77bb9902","rev":4,"checkout":{"linked":true,"cloned":false},"settings":{"rev":7,"source":"imported"},"problems":[]}"#)
        #expect(await desk.save())
        #expect(m.body("PATCH /projects/\(appID)") == ["recipeId": "0b7e2c9d-6a4f-4e1b-8c3a-55aa77bb9902"])
        #expect(m.requests("PATCH /planner/project/\(appID)").isEmpty && desk.project.recipeId != nil)
    }

    @Test func checkingAdvancedSavesNothingAndSavingItWaitsForTheOtherTabs() async throws {
        let m = Projects()
        let desk = try await opened(m)
        m.on("POST /projects/\(appID)/settings/check", 200, #"{"ok":true,"issues":[]}"#)
        #expect(await desk.checkAdvanced(#"{"triage":{"max_questions":4}}"#))
        #expect(m.requests("PATCH /projects/\(appID)/settings").isEmpty && !desk.isDirty)
        desk.edit { $0.setInt(4, "policy", "max_concurrent") }
        #expect(await desk.saveAdvanced(#"{"triage":{"max_questions":4}}"#) == false, "the other tabs' edit is not saved invisibly with it")
        #expect(m.requests("PATCH /projects/\(appID)/settings").isEmpty)
    }

    @Test func secretsAreWrittenNeverReadAndImportSaysWhenThereIsNoFile() async throws {
        let m = Projects()
        let desk = try await opened(m)
        #expect(await desk.setSecret("bad name", value: "x") != nil)
        #expect(await desk.setSecret("NPM_TOKEN", value: "  ") != nil)
        m.on("PUT /projects/\(appID)/secrets/NPM_TOKEN", 204, "")
        #expect(await desk.setSecret("NPM_TOKEN", value: " npm_abc ") == nil)
        #expect(m.body("PUT /projects/\(appID)/secrets/NPM_TOKEN") == ["value": "npm_abc"])
        m.on("POST /projects/\(appID)/settings/import", 404, #"{"error":"no_file","message":"no luna.yaml"}"#)
        await desk.importFile()
        #expect(desk.problem == "The repository has no luna.yaml to import.")
        m.on("POST /projects/\(appID)/settings/reset", 200, #"{"rev":8,"source":"person","importedAt":null,"values":{},"effective":{},"secrets":[]}"#)
        desk.edit { $0.setInt(9, "policy", "max_concurrent") }
        await desk.reset()
        #expect(desk.shown.values.isEmpty && !desk.isDirty && desk.notice?.hasPrefix("Reset") == true)
    }

    @Test func proveChecksPostsTheRepositoryAndReadsUntilItIsDone() async throws {
        let m = Projects()
        let desk = try await opened(m)
        m.on("POST /repos/config/prove", 202, #"{"id":"pr1","state":"running"}"#)
        m.on("GET /repos/config/prove/pr1", 200, #"{"id":"pr1","state":"running"}"#)
        m.on("GET /repos/config/prove/pr1", 200, #"{"id":"pr1","state":"done","proof":{"proof":[{"name":"unit","cmd":"pnpm test","ok":true,"tail":""}],"refused":[]}}"#)
        await desk.prove(pause: {})
        #expect(m.body("POST /repos/config/prove") == ["repo": "github.com/acme/app"])
        #expect(desk.proof?.state == .done && desk.proof?.checks.first?.ok == true && m.requests("GET /repos/config/prove/pr1").count == 2)
    }

    @Test func aChangeThereWhileAnEditIsOpenIsSaidNotTaken() async throws {
        let m = Projects()
        let desk = try await opened(m)
        desk.edit { $0.setInt(5, "policy", "max_concurrent") }
        await desk.heardChanged(nil)
        #expect(desk.changedThere && desk.shown.number("policy", "max_concurrent") == 5)
        desk.discard()
        await desk.heardChanged(nil)
        #expect(!desk.changedThere && m.requests("GET /projects/\(appID)/settings").count == 2)
    }
}

@Suite struct UnsupportedTests {
    @Test func onlyAnAnswerThatSaysThereIsNoSuchThingIsUnsupported() {
        #expect(MachineError.api(status: 404, code: "not_found", message: "m").isUnsupported)
        for failure in [MachineError.noAnswer, .unauthorized, .api(status: 500, code: "boom", message: "m"), .api(status: 503, code: "http_503", message: "m"),
                        .unreachable("x"), .undecodable("x"), .api(status: 400, code: "unknown_entity", message: "m")] {
            #expect(!failure.isUnsupported, "\(failure)")
        }
    }
}

/// The packs a repository may set an engine, effort or limits for are the machine's own list. To refresh the
/// fixture, in luna-tui's `packages/contracts`:
/// `node --experimental-strip-types -e 'import("./src/packs.ts").then(m=>console.log(JSON.stringify({packs:Object.entries(m.PACKS).filter(([,p])=>p.kind!=="decision").map(([id])=>id)},null,1)))' > <this folder>/Fixtures/packs.json`
@Suite struct PackListTests {
    @Test func lunasPacksAreTheMachinesNonDecisionPacks() throws {
        let url = try #require(Bundle.module.url(forResource: "packs", withExtension: "json", subdirectory: "Fixtures"))
        let machine = try JSONDecoder().decode([String: [String]].self, from: Data(contentsOf: url))["packs"] ?? []
        #expect(!machine.isEmpty && Set(machine).count == machine.count)
        #expect(Set(ProjectChoices.packs) == Set(machine), "missing: \(Set(machine).subtracting(ProjectChoices.packs).sorted()); not the machine's: \(Set(ProjectChoices.packs).subtracting(machine).sorted())")
        #expect(Set(ProjectChoices.packs).count == ProjectChoices.packs.count)
    }
}

@Suite struct ClientDataTests {
    @Test func theMachineKeepsAClientObjectUpToSixteenKilobytes() {
        #expect(ClientData.refusal(.object(["a": "b"]), what: "The board's view") == nil)
        let big: WireValue = .object(["x": .string(String(repeating: "a", count: ClientData.limit))])
        let why = ClientData.refusal(big, what: "The board's view")
        #expect(why?.contains("The board's view") == true && why?.contains("16 KB") == true)
    }
}

@MainActor
@Suite struct SettingsAreaDeskTests {
    @Test func machineWideSavesEachChangedSectionWholeAndAdoptsAStaleRev() async throws {
        let m = Projects()
        m.on("GET /settings/machine", 200, try fixture("settings-machine"))
        let desk = SettingsAreaDesk(.machine) { m.client }
        await desk.load()
        #expect(desk.isRead && desk.area?.fixed.count == 3)
        desk.edit { var v = MachineWideValues(values: $0); v.maxConcurrent = 5; v.slaGate = "2h"; $0 = v.values }
        m.on("PATCH /settings/machine", 409, #"{"error":"stale_rev","message":"m","current":{"area":"machine","rev":5,"enabled":true,"values":{"maxConcurrent":4}}}"#)
        #expect(await desk.save() == false)
        guard case .object(let sent)? = m.body("PATCH /settings/machine")?.objectValue?["values"] else { Issue.record("values sent"); return }
        #expect(sent == ["maxConcurrent": 5, "sla": ["gate": "2h", "cycle": "off"]])
        #expect(desk.area?.rev == 5 && !desk.isDirty && desk.notice != nil && MachineWideValues(values: desk.shown).maxConcurrent == 4)
    }

    /// Another client changes a key you didn't touch while you edit: Save meets the machine's 409 and adopts its
    /// version, never writes the old one back over it.
    @Test func aRemoteChangeToAnUntouchedKeyIsNeverRevertedBySave() async throws {
        let m = Projects()
        m.on("GET /settings/machine", 200, try fixture("settings-machine"))
        let desk = SettingsAreaDesk(.machine) { m.client }
        await desk.load()
        desk.edit { var v = MachineWideValues(values: $0); v.maxConcurrent = 5; $0 = v.values }
        let theirs = try fixture("settings-machine").replacingOccurrences(of: #""rev":4"#, with: #""rev":5"#).replacingOccurrences(of: #""dayBudgetUsd":25.5"#, with: #""dayBudgetUsd":30"#)
        m.now("GET /settings/machine", 200, theirs)
        desk.heard(MachineChange(area: .settings, name: "settings", settingsArea: "machine", rev: 5))
        try await Task.sleep(for: .milliseconds(50))
        #expect(desk.area?.rev == 4 && desk.changedThere && MachineWideValues(values: desk.shown).maxConcurrent == 5, "an edit open: nothing is read over it")
        m.on("PATCH /settings/machine", 409, "{\"error\":\"stale_rev\",\"message\":\"m\",\"current\":" + theirs + "}")
        _ = await desk.save()
        #expect(m.requests("PATCH /settings/machine").last?.value(forHTTPHeaderField: "If-Match") == "4")
        guard case .object(let sent)? = m.body("PATCH /settings/machine")?.objectValue?["values"] else { Issue.record("values sent"); return }
        #expect(sent.keys.sorted() == ["maxConcurrent"], "only what was touched goes")
    }

    @Test func aClientObjectOverTheCapIsRefusedBeforeItIsSentAndTheDraftStays() async throws {
        let m = Projects()
        m.on("GET /settings/planner", 200, #"{"area":"planner","rev":2,"enabled":true,"values":{"timeZone":"UTC"}}"#)
        let desk = SettingsAreaDesk(.planner) { m.client }
        await desk.load()
        desk.edit { $0["client"] = .object(["x": .string(String(repeating: "a", count: ClientData.limit))]) }
        #expect(await desk.save() == false)
        #expect(desk.problem?.contains("16 KB") == true && desk.isDirty && m.requests("PATCH /settings/planner").isEmpty)
    }

    @Test func aSettingsChangeForItsAreaReadsAgain() async throws {
        let m = Projects()
        m.on("GET /settings/planner", 200, #"{"area":"planner","rev":2,"enabled":true,"values":{"timeZone":"Europe/Lisbon"}}"#)
        let desk = SettingsAreaDesk(.planner) { m.client }
        await desk.load()
        desk.heard(MachineChange(area: .settings, name: "settings", settingsArea: "planner", rev: 2))
        desk.heard(MachineChange(area: .settings, name: "settings", settingsArea: "jira", rev: 9))
        try await Task.sleep(for: .milliseconds(50))
        #expect(m.requests("GET /settings/planner").count == 1, "its own rev, or another area's, reads nothing")
        #expect(PlannerValues(values: desk.shown).timeZone == "Europe/Lisbon")
    }

    @Test func budgetsAreSetOnTheirRev() async throws {
        let m = Projects()
        m.on("GET /budgets", 200, #"{"budgets":[{"scope":"day","id":"today","limitUsd":20,"spentUsd":3.5,"window":"day","rev":2},{"scope":"project","id":"p1","limitUsd":null,"spentUsd":0,"window":"month","rev":1}]}"#)
        m.on("PUT /budgets/day/today", 200, #"{"scope":"day","id":"today","limitUsd":30,"spentUsd":3.5,"window":"day","rev":3}"#)
        let desk = BudgetDesk { m.client }
        await desk.load()
        #expect(desk.day?.limitUsd == 20 && desk.project("p1")?.rev == 1)
        #expect(await desk.set(.day, "today", limitUsd: 30) == nil)
        #expect(desk.day?.limitUsd == 30 && m.requests("PUT /budgets/day/today").last?.value(forHTTPHeaderField: "If-Match") == "2")
        m.on("PUT /budgets/project/p1", 409, #"{"error":"stale_rev","message":"m","current":{"scope":"project","id":"p1","limitUsd":50,"spentUsd":0,"window":"month","rev":2}}"#)
        #expect(await desk.set(.project, "p1", limitUsd: 10) == nil)
        #expect(desk.project("p1")?.limitUsd == 50 && desk.notice != nil)
    }
}

extension WireValue {
    fileprivate var objectValue: [String: WireValue]? { if case .object(let o) = self { o } else { nil } }
}
