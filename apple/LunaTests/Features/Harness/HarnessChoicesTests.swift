import Testing
import LunaCore
import AppKit
import Foundation
@testable import Luna
import LunaDesign

/// The five engine choices: what each is, its readiness from the facts, the
/// menus' rows, the Defaults, old agent values, the keys' facts and spend.
/// No network, no Keychain, no process: every input is handed in.
struct HarnessChoicesTests {
    private let signedIn: [AssistantProvider: AssistantSignIn.Status] = [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "ChatGPT")]
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func date(_ s: String) -> Date { ISO8601DateFormatter().date(from: s)! }

    private func choices(signIn: [AssistantProvider: AssistantSignIn.Status]? = nil, keys: Set<AssistantProvider> = [.codex],
                         apple: AppleAvailability = .available, runsCLIs: Bool = true,
                         settings: HarnessSettings = HarnessSettings(), spend: HarnessSpend = HarnessSpend(),
                         now: String = "2026-11-02T10:00:00Z") -> HarnessChoices {
        HarnessChoices(settings: settings, facts: HarnessFacts(signIn: signIn ?? signedIn, keys: keys, apple: apple, runsCLIs: runsCLIs),
                       spend: spend, now: date(now), calendar: utc)
    }

    // MARK: - The five

    @Test func theFiveAreNamedAsTheMenusShowThem() {
        #expect(HarnessChoice.allCases.map(\.name) == ["Claude Code", "Claude Code · API", "Codex", "Codex · API", "Apple Intelligence"])
        #expect(HarnessChoice.allCases.map(\.engine) == [.claude, .claude, .codex, .codex, .apple])
        #expect(HarnessChoice.allCases.map(\.payment) == [.subscription, .perToken, .subscription, .perToken, .free])
        #expect(HarnessChoice.allCases.filter(\.isLighter) == [.apple])
        #expect(HarnessChoice.apple.rowName == "On this Mac" && HarnessChoice.codexAPI.rowName == "Codex · API")
        #expect(HarnessChoice.claudeCode.line == "Your Claude subscription, signed in through Claude Code · stops at your plan's usage limits")
        #expect(HarnessChoice.claudeCodeAPI.paying(.subscription) == .claudeCode && HarnessChoice.codex.paying(.perToken) == .codexAPI)
        #expect(HarnessChoice.apple.paying(.perToken) == .apple)
    }

    /// Each engine draws its own logo from the assets; Apple, which has none, its symbol.
    @Test func claudeAndCodexDrawTheirSavedLogos() {
        #expect(HarnessEngine.claude.logo == "Logo-claude")
        #expect(HarnessEngine.codex.logo == "Logo-codex")
        #expect(HarnessEngine.apple.logo == nil)
        for engine in HarnessEngine.allCases { if let name = engine.logo { #expect(NSImage(named: name) != nil, "\(name) is in the assets") } }
        #expect(HarnessEngine.claude.logo == AgentKind.claudeCode.logo && HarnessEngine.codex.logo == AgentKind.codex.logo)
    }

    @Test func theStudysStateIsFourOfFiveReady() {
        let c = choices()
        #expect(c.ready == [.claudeCode, .codex, .codexAPI, .apple])
        #expect(c.readiness(.claudeCodeAPI) == .notSetUp)
        #expect(c.readyLine == "4 of 5 ready.")
    }

    @Test func readinessFollowsTheSignInTheKeysAndTheMac() {
        let c = choices(signIn: [.claude: .signedOut, .codex: .notInstalled], keys: [.claude, .codex],
                        apple: .unavailable(.deviceNotEligible))
        #expect(c.readiness(.claudeCode) == .signedOut)
        #expect(c.readiness(.claudeCodeAPI) == .ready)   // a key needs no sign-in, only the CLI
        #expect(c.readiness(.codex) == .notInstalled)
        #expect(c.readiness(.codexAPI) == .notInstalled)
        #expect(c.readiness(.apple) == .appleUnavailable(.deviceNotEligible))
        #expect(c.readiness(.apple).pill() == "Not available on this Mac")
        #expect(choices(signIn: [:]).readiness(.claudeCode) == .checking)
    }

    @Test func theAppStoreBuildRunsOnlyApple() {
        let c = choices(keys: [.claude, .codex], runsCLIs: false)
        #expect(c.ready == [.apple])
        #expect(c.readiness(.codexAPI) == .directBuildOnly && c.readiness(.codexAPI).pill() == "Direct build only")
        #expect(AgentsPane.cardLine(.claude, directBuild: false).contains("direct build"))
        #expect(AgentsPane.cardLine(.apple, directBuild: false) == "Apple's model, on this Mac")
    }

    // MARK: - The menu

    @Test func theMenuListsEveryChoiceReadyOnesPickableAndAKeylessOneAsksForAKey() {
        var spend = HarnessSpend()
        spend.add(12, for: .codex, at: date("2026-11-01T09:00:00Z"), calendar: utc)
        let items = choices(signIn: [.claude: .signedIn(plan: "Max"), .codex: .signedOut], spend: spend).menu()
        #expect(items.map(\.choice) == HarnessChoice.allCases)
        #expect(items.map(\.action) == [.pick, .addKey, .unavailable, .pick, .pick])
        #expect(items.map(\.detail) == ["subscription", "Add a key…", "Signed out", "per token · $12 of $40", HarnessChoices.appleMenuLine])
        #expect(items.map(\.startsEngine) == [false, false, true, false, true])
        #expect(items.last?.lighter == true)
    }

    // MARK: - Defaults

    @Test func settingsDecodeWithDefaultsAndRoundTrip() throws {
        let empty = try JSONDecoder().decode(HarnessSettings.self, from: Data("{}".utf8))
        #expect(empty == HarnessSettings())
        #expect(empty.startOn == .claudeCode && empty.fallback == nil && empty.sayOnTicket)
        #expect(empty.biggerTickets == .ask && empty.biggerTicketsOffer == .claudeCode)
        #expect(empty.limit(for: .claude) == 40 && empty.model(for: .codex) == nil)

        var s = HarnessSettings()
        s.startOn = .apple; s.fallback = .codexAPI; s.setLimit(25, for: .codex); s.setModel("opus", for: .claude)
        s.biggerTickets = .startAnyway; s.sayOnTicket = false; s.recipeEngines = ["builtin.codex": .codexAPI]
        let back = try JSONDecoder().decode(HarnessSettings.self, from: JSONEncoder().encode(s))
        #expect(back == s)
    }

    @Test func aChoiceOrModeANewerLunaWroteReadsAsItsDefault() throws {
        let json = #"{"startOn":"quantum","fallback":"openai","biggerTickets":"later","sayOnTicket":false,"recipeEngines":{"a":"codex","b":"warp"}}"#
        let s = try JSONDecoder().decode(HarnessSettings.self, from: Data(json.utf8))
        #expect(s.startOn == .claudeCode)
        #expect(s.fallback == .codexAPI)          // "openai" read leniently
        #expect(s.biggerTickets == .ask)
        #expect(!s.sayOnTicket)
        #expect(s.recipeEngines == ["a": .codex])  // one unknown value loses only itself
    }

    @Test func theFallbackIsUsedOnlyWhenTheWantedChoiceCantRun() {
        var s = HarnessSettings(); s.fallback = .codex
        let c = choices(signIn: [.claude: .signedOut, .codex: .signedIn(plan: "ChatGPT")], settings: s)
        let p = c.pick(.claudeCode)
        #expect(p.choice == .codex && p.switched && p.why == .signedOut)
        #expect(c.pick(.codex) == HarnessPick(wanted: .codex, choice: .codex, why: nil))
        var none = HarnessSettings(); none.fallback = nil
        #expect(choices(signIn: [.claude: .signedOut], settings: none).pick(.claudeCode).choice == nil)
        // A fallback that is the default itself is no fallback.
        var same = HarnessSettings(); same.fallback = .claudeCode
        #expect(choices(settings: same).fallback == nil)
    }

    // MARK: - Recipes, projects, tickets

    @Test func aRecipeFollowsTheDefaultUnlessItsCLIDiffersOrItWasPicked() {
        let claude = HarnessRecipe.builtIns[0], codex = HarnessRecipe.builtIns[1]
        var s = HarnessSettings()
        #expect(choices(settings: s).recipeChoice(claude) == .claudeCode)
        #expect(choices(settings: s).recipeChoice(codex) == .codex)
        s.startOn = .claudeCodeAPI
        #expect(choices(settings: s).recipeChoice(claude) == .claudeCodeAPI)
        #expect(choices(settings: s).recipeChoice(codex) == .codexAPI)   // the default's way of paying, on its own CLI
        s.startOn = .apple
        #expect(choices(settings: s).recipeChoice(codex) == .apple)      // Apple runs any ticket
        s.recipeEngines[codex.id] = .codex
        #expect(choices(settings: s).recipeChoice(codex) == .codex)
    }

    @Test func aTicketsPickBeatsItsProjectsWhichBeatsTheRecipes() {
        let c = choices()
        let recipe = HarnessRecipe.builtIns[0]
        var project = BoardProject(name: "Luna")
        var task = BoardTask(number: 1, title: "T", columnId: BoardStage.intake.rawValue, order: 0)
        #expect(c.choice(task: task, project: project, recipe: recipe) == .claudeCode)
        project.engine = .codexAPI
        #expect(c.choice(task: task, project: project, recipe: recipe) == .codexAPI)
        task.engine = .apple
        #expect(c.choice(task: task, project: project, recipe: recipe) == .apple)
    }

    // MARK: - Old values

    @Test func oldAgentValuesMapOntoTheChoices() {
        #expect(HarnessChoice(agent: .claudeCode) == .claudeCode && HarnessChoice(agent: .codex) == .codex)
        for raw in ["claude-code", "claudeCode", "Claude Code", "claude"] { #expect(HarnessChoice.lenient(raw) == .claudeCode) }
        for raw in ["claude-code-api", "anthropic", "Claude Code · API"] { #expect(HarnessChoice.lenient(raw) == .claudeCodeAPI) }
        for raw in ["codex", "ChatGPT"] { #expect(HarnessChoice.lenient(raw) == .codex) }
        for raw in ["codex-api", "openai", "Codex · API"] { #expect(HarnessChoice.lenient(raw) == .codexAPI) }
        for raw in ["apple", "onDevice", "Apple Intelligence"] { #expect(HarnessChoice.lenient(raw) == .apple) }
        #expect(HarnessChoice.lenient("gemini") == nil && HarnessChoice.lenient(nil) == nil)
    }

    @Test func ticketsProjectsAndRunsKeepTheirEngineLeniently() throws {
        let old = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","number":3,"title":"Old","columnId":"intake","agent":"codex"}"#
        let t = try JSONDecoder().decode(BoardTask.self, from: Data(old.utf8))
        #expect(t.engine == nil && t.agent == .codex)
        let picked = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","number":3,"title":"New","columnId":"intake","engine":"claudeCode"}"#
        #expect(try JSONDecoder().decode(BoardTask.self, from: Data(picked.utf8)).engine == .claudeCode)
        let unknown = #"{"id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","number":3,"title":"New","columnId":"intake","engine":"warp"}"#
        #expect(try JSONDecoder().decode(BoardTask.self, from: Data(unknown.utf8)).engine == nil)

        var p = BoardProject(name: "Luna"); p.engine = .codexAPI
        let back = try JSONDecoder().decode(BoardProject.self, from: JSONEncoder().encode(p))
        #expect(back.engine == .codexAPI)
        var run = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: Date(timeIntervalSince1970: 0)); run.engine = .apple
        #expect(try JSONDecoder().decode(BoardRun.self, from: JSONEncoder().encode(run)).engine == .apple)
    }

    // MARK: - Spend

    @Test func spendStartsOverEachMonth() {
        var s = HarnessSpend()
        s.add(30, for: .claude, at: date("2026-11-03T12:00:00Z"), calendar: utc)
        s.add(12.5, for: .claude, at: date("2026-11-20T12:00:00Z"), calendar: utc)
        s.add(-4, for: .claude, at: date("2026-11-20T12:00:00Z"), calendar: utc)   // nothing negative
        #expect(s.spent(.claude, at: date("2026-11-30T23:00:00Z"), calendar: utc) == 42.5)
        #expect(s.spent(.codex, at: date("2026-11-30T23:00:00Z"), calendar: utc) == 0)
        #expect(s.spent(.claude, at: date("2026-12-01T00:00:00Z"), calendar: utc) == 0)
        s.add(5, for: .claude, at: date("2026-12-02T00:00:00Z"), calendar: utc)
        #expect(s.spent(.claude, at: date("2026-12-02T00:00:00Z"), calendar: utc) == 5)
        #expect(HarnessSpend.monthKey(date("2026-12-02T00:00:00Z"), calendar: utc) == "2026-12")
        #expect(HarnessSpend.nextMonth(after: date("2026-12-31T23:59:00Z"), calendar: utc) == date("2027-01-01T00:00:00Z"))
    }

    @Test func atItsLimitAKeyRestsUntilNextMonth() {
        var spend = HarnessSpend()
        spend.add(40, for: .codex, at: date("2026-11-02T09:00:00Z"), calendar: utc)
        let c = choices(spend: spend)
        #expect(c.readiness(.codexAPI) == .resting(until: date("2026-12-01T00:00:00Z")))
        #expect(c.readiness(.codexAPI).pill(calendar: utc) == "Rests until Dec 1")
        #expect(c.menu().first { $0.choice == .codexAPI }?.action == .unavailable)
        var higher = HarnessSettings(); higher.setLimit(60, for: .codex)
        #expect(choices(settings: higher, spend: spend).isReady(.codexAPI))
        #expect(choices(spend: spend, now: "2026-12-01T00:00:01Z").isReady(.codexAPI))
        #expect(HarnessChoices.dollars(12.5) == "$12.50" && HarnessChoices.dollars(40) == "$40")
    }
}

/// The keys' facts: the Keychain's item shared with the Assistant, the last
/// four in defaults, never the key. A memory Keychain and a defaults suite of
/// the test's own: nothing of the user's.
@MainActor
struct HarnessSetupTests {
    private func suite() -> UserDefaults {
        let name = "HarnessSetupTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func aKeyShowsMaskedAndOnlyItsLastFourAreKept() throws {
        let defaults = suite()
        let keychain = KeychainStore(memory: [:])
        let setup = HarnessSetup(defaults: defaults, keychain: keychain)
        #expect(setup.masked(.codex) == nil && !setup.hasKey(.codex))
        setup.saveKey("  sk-proj-abcdefghijkl4f2a \n", for: .codex)
        #expect(keychain.get(AssistantProvider.codex.keyItem) == "sk-proj-abcdefghijkl4f2a")   // the Assistant's own item
        #expect(setup.masked(.codex) == "sk-…4f2a" && setup.keyed == [.codex])
        let stored = try #require(defaults.data(forKey: Preference.harnessKeys.rawValue))
        #expect(!String(decoding: stored, as: UTF8.self).contains("abcdefgh"))
        // Another launch reads the flag back without the key.
        let again = HarnessSetup(defaults: defaults, keychain: keychain)
        #expect(again.masked(.codex) == "sk-…4f2a")
        setup.removeKey(.codex)
        #expect(keychain.get(AssistantProvider.codex.keyItem) == nil && !setup.hasKey(.codex))
    }

    @Test func aKeyTheAssistantSavedIsAChoiceAndOneRemovedElsewhereIsNot() {
        let defaults = suite()
        let keychain = KeychainStore(memory: [AssistantProvider.claude.keyItem: "sk-ant-api03-zzzz9a1b"])
        let setup = HarnessSetup(defaults: defaults, keychain: keychain)
        #expect(setup.masked(.claude) == "sk-…9a1b")
        keychain.remove(AssistantProvider.claude.keyItem)
        #expect(!HarnessSetup(defaults: defaults, keychain: keychain).hasKey(.claude))
        let revision = setup.keyRevision
        setup.noteSaved("sk-ant-api03-yyyy0c0d", for: .claude)
        #expect(setup.masked(.claude) == "sk-…0c0d" && setup.keyRevision == revision + 1)
    }

    @Test func settingsAndSpendPersistInTheirOwnDefaults() {
        let defaults = suite()
        let setup = HarnessSetup(defaults: defaults, keychain: KeychainStore(memory: [:]))
        setup.edit { $0.startOn = .apple; $0.fallback = .codex }
        setup.addSpend(3.25, for: .claude)
        let again = HarnessSetup(defaults: defaults, keychain: KeychainStore(memory: [:]))
        #expect(again.settings.startOn == .apple && again.settings.fallback == .codex)
        #expect(again.spend.spent(.claude, at: Date()) == 3.25)
        // Nil defaults (the test host's shared one) write nothing.
        let nowhere = HarnessSetup(defaults: nil, keychain: KeychainStore(memory: [:]))
        nowhere.edit { $0.startOn = .codex }
        #expect(nowhere.settings.startOn == .codex)
    }
}

/// Test's call, shaped for each provider, against a transport that records it.
struct HarnessKeyCheckTests {
    private final class Box: @unchecked Sendable { var request: URLRequest? }

    private func transport(_ box: Box, status: Int, body: String) -> HarnessKeyCheck.Transport {
        { request in
            box.request = request
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
    }

    @Test func anthropicIsAskedForOneModelWithItsKeyAndVersion() async {
        let box = Box()
        let v = await HarnessKeyCheck.check("sk-ant-api03-abc", provider: .claude, transport: transport(box, status: 200, body: #"{"data":[]}"#))
        #expect(v == .works && v.line == "The key works.")
        let r = box.request
        #expect(r?.httpMethod == "GET" && r?.url?.absoluteString == "https://api.anthropic.com/v1/models?limit=1")
        #expect(r?.value(forHTTPHeaderField: "x-api-key") == "sk-ant-api03-abc")
        #expect(r?.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
        #expect(r?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(r?.httpBody == nil)
    }

    @Test func openAIIsAskedForItsModelsWithABearer() async {
        let box = Box()
        let v = await HarnessKeyCheck.check("sk-proj-xyz", provider: .codex, transport: transport(box, status: 200, body: "{}"))
        #expect(v == .works)
        #expect(box.request?.url?.absoluteString == "https://api.openai.com/v1/models")
        #expect(box.request?.value(forHTTPHeaderField: "Authorization") == "Bearer sk-proj-xyz")
        #expect(box.request?.value(forHTTPHeaderField: "x-api-key") == nil)
    }

    @Test func aRefusalIsSaidInTheProvidersWords() async {
        let box = Box()
        let anthropic = await HarnessKeyCheck.check("sk-ant-bad", provider: .claude, transport: transport(box, status: 401,
            body: #"{"type":"error","error":{"type":"authentication_error","message":"invalid x-api-key"}}"#))
        #expect(anthropic == .refused("Anthropic says: invalid x-api-key"))
        let openai = await HarnessKeyCheck.check("sk-bad", provider: .codex, transport: transport(box, status: 401,
            body: #"{"error":{"message":"Incorrect API key provided.","type":"invalid_request_error"}}"#))
        #expect(openai == .refused("OpenAI says: Incorrect API key provided."))
        #expect(HarnessKeyCheck.verdict(status: 500, body: Data(), provider: .codex) == .refused("OpenAI refused the key (HTTP 500)."))
    }

    @Test func aKeyOfTheWrongShapeIsNeverSent() async {
        let box = Box()
        let v = await HarnessKeyCheck.check("sk-proj-123", provider: .claude, transport: transport(box, status: 200, body: "{}"))
        #expect(v == .refused("An Anthropic key starts with sk-ant-.") && box.request == nil)
        #expect(HarnessKeyCheck.shapeProblem("sk-a b", provider: .codex) != nil)
        #expect(HarnessKeySheet.canSave(key: "", provider: .claude, editing: true))
        #expect(!HarnessKeySheet.canSave(key: "", provider: .claude, editing: false))
        #expect(HarnessKeySheet.canSave(key: "sk-ant-api03-x", provider: .claude, editing: false))
    }

    @Test func theLiveCallIsRefusedInTheTestHost() async {
        let v = await HarnessKeyCheck.check("sk-ant-api03-abc", provider: .claude)
        guard case .unreachable = v else { Issue.record("The test host reached \(v)"); return }
    }
}

/// The pane's words and recipe rows.
struct HarnessesPaneTests {
    @Test func refusedRecipesAreListedWithWhy() {
        var orc = HarnessRecipe(id: "plugin.orc", name: "orc flow", agent: .claudeCode, start: "{{task.brief}}", source: .plugin("orc"))
        orc.phases = (1...9).map { "p\($0)" }
        let mine = HarnessRecipe(id: "user.1", name: "Tidy and label", agent: .claudeCode, start: "{{task.title}}", source: .user)
        let rows = HarnessesPane.rows(recipes: HarnessRecipe.builtIns + [orc, mine],
                                      refused: [HarnessCatalog.Refused(plugin: "superpowers", why: "Its luna-harness.json says schema 2; Luna reads 1.")])
        #expect(rows.map(\.name) == ["Claude Code", "Codex", "orc flow", "Tidy and label", "superpowers"])
        #expect(rows.map(\.line) == ["Built in · sends the ticket as written", "Built in · sends the ticket as written",
                                     "From the orc plugin · 9 phases", "Yours · kept with the board",
                                     "Its luna-harness.json says schema 2; Luna reads 1."])
        #expect(rows.map(HarnessesPane.isRefused) == [false, false, false, false, true])
    }

    @Test func aPluginsRecipeOfAnotherSchemaIsRefusedInTheStudysWords() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "harness-\(UUID().uuidString)")
        let plugin = dir.appending(path: "superpowers")
        try FileManager.default.createDirectory(at: plugin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(#"{"schema":2,"name":"superpowers","start":"{{task.brief}}"}"#.utf8).write(to: plugin.appending(path: "luna-harness.json"))
        let registry = dir.appending(path: "installed_plugins.json")
        try Data(#"{"plugins":{"superpowers@m":[{"installPath":"\#(plugin.path)"}]}}"#.utf8).write(to: registry)
        let found = HarnessCatalog.scan(pluginsFile: registry)
        #expect(found.recipes.isEmpty)
        #expect(found.refused == [HarnessCatalog.Refused(plugin: "superpowers", why: "Its luna-harness.json says schema 2; Luna reads 1.")])
    }

    @Test func theWordsFollowTheSettings() {
        #expect(AgentsPane.wayLine(.codexAPI, hasKey: true) == "Your OpenAI API key, handed to Codex · billed per token · in the Keychain")
        #expect(AgentsPane.wayLine(.claudeCodeAPI, hasKey: false) == "Your Anthropic API key, handed to Claude Code · billed per token")
        #expect(AgentsPane.asksLine(.ask) == "Luna asks before starting a big ticket on it.")
        #expect(HarnessSettings.biggerTicketsLabel(.ask, offer: .claudeCode) == "Ask, and offer Claude Code")
        #expect(HarnessKeySheet.title(.claudeCodeAPI, editing: false) == "Add Claude Code · API")
        #expect(HarnessKeySheet.line(.codexAPI) == "A second Codex choice beside your subscription, in every engine menu. Codex still runs it.")
        #expect(HarnessKeySheet.keptLine(.claude).hasPrefix("Kept in the Keychain. Only Claude Code sends it, and only to Anthropic."))
        #expect(HarnessKeyFacts(key: "sk-ant-api03-1234abcd").masked == "sk-…abcd")
    }

    @Test func harnessesSitsBetweenAgentsAndAssistant() {
        #expect(SettingsPane.Group.claudeCode.panes == [.mod, .agents, .sessions, .mcp, .assistant, .usage])
    }
}

/// `billing.api` off (Labs): the two · API choices are not offered anywhere,
/// and a ticket, project or default that picked one falls back as if it had no key.
struct HarnessAPIBillingFlagTests {
    private func choices(apiBilling: Bool, settings: HarnessSettings = HarnessSettings()) -> HarnessChoices {
        var facts = HarnessFacts(signIn: [.claude: .signedIn(plan: "Max"), .codex: .signedIn(plan: "Plus")],
                                 keys: [.claude, .codex], apple: .available, runsCLIs: true)
        facts.apiBilling = apiBilling
        return HarnessChoices(settings: settings, facts: facts)
    }

    @Test func onEveryChoiceIsOffered() {
        let c = choices(apiBilling: true)
        #expect(c.all == HarnessChoice.allCases)
        #expect(c.isReady(.claudeCodeAPI))
    }

    @Test func offTheAPIChoicesLeaveEveryMenu() {
        let c = choices(apiBilling: false)
        #expect(c.all == [.claudeCode, .codex, .apple])
        #expect(c.menu().map(\.choice) == [.claudeCode, .codex, .apple])
        #expect(c.readyLine == "3 of 3 ready.")
        #expect(!c.offers(.codexAPI) && c.offers(.codex))
    }

    @Test func offAnAPIChoiceCannotRunAndStartFallsBack() {
        var settings = HarnessSettings()
        settings.startOn = .claudeCodeAPI
        settings.fallback = .claudeCode
        let c = choices(apiBilling: false, settings: settings)
        #expect(c.readiness(.claudeCodeAPI) == .off)
        let pick = c.pick(.claudeCodeAPI)
        #expect(pick.choice == .claudeCode && pick.switched)
        #expect(HarnessStart.restingLine(.claudeCodeAPI, c) == "Claude Code · API isn't available")
    }
}
