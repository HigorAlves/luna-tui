import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
import LunaRuntime
@testable import BuddyEngine

/// Runs on the engine picked: the key handed to its own CLI only, never in
/// argv or a spare's match key; subscription runs on no key at all; spend at
/// each turn's end and the rest at the limit; Start's fallback and its words;
/// the menus' rows; Apple Intelligence on the same Start path; the gate's
/// question. No process, no Keychain, no network.
@MainActor
@Suite(.tags(.serial))
struct HarnessRunsTests {
    /// What a shell may have exported before Luna started.
    private let parent = ["HOME": "/Users/me", "ANTHROPIC_API_KEY": "sk-ant-shell", "ANTHROPIC_AUTH_TOKEN": "bearer-shell",
                          "OPENAI_API_KEY": "sk-openai-shell", "CODEX_API_KEY": "sk-codex-shell", "CLAUDE_CODE_USE_BEDROCK": "1"]
    private let claudeKey = "sk-ant-api03-SECRET-claude-1234"
    private let openAIKey = "sk-proj-SECRET-openai-4f2a"

    private static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    /// 2026-11-20 10:00 UTC.
    private let now = Date(timeIntervalSince1970: 1_795_168_800)

    private func choices(signIn: [AssistantProvider: AssistantSignIn.Status] = [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "ChatGPT")],
                         keys: Set<AssistantProvider> = [], limited: [AssistantProvider: Date] = [:], spent: [AssistantProvider: Double] = [:],
                         _ change: (inout HarnessSettings) -> Void = { _ in }) -> HarnessChoices {
        var settings = HarnessSettings()
        change(&settings)
        var facts = HarnessFacts(signIn: signIn, keys: keys, apple: .available, runsCLIs: true)
        facts.limited = limited
        var spend = HarnessSpend()
        for (p, usd) in spent { spend.add(usd, for: p, at: now, calendar: Self.utc) }
        return HarnessChoices(settings: settings, facts: facts, spend: spend, now: now, calendar: Self.utc)
    }

    // MARK: - The child's environment

    @Test func aSubscriptionRunGetsNoKeyEvenWhenLunasEnvironmentHasThem() {
        let claude = LineProcess.environment(adding: ClaudeCodeTransport.childEnvironment(path: "/bin", extra: ["LUNA_TASK": "t"],
                                                                                          billing: .subscription, secret: nil), to: parent)
        let codex = LineProcess.environment(adding: CodexAppServerTransport.command(direct: false, path: "/bin", extra: [:],
                                                                                    billing: .subscription, secret: nil).environment, to: parent)
        for env in [claude, codex] {
            for name in HarnessCredentials.billingVariables { #expect(env[name] == nil, "\(name) was inherited") }
            #expect(env["HOME"] == "/Users/me")
        }
        #expect(claude["LUNA_TASK"] == "t")
    }

    @Test func aTicketsVariablesCantSlipAKeyIntoASubscriptionRun() {
        let env = ClaudeCodeTransport.childEnvironment(path: nil, extra: ["ANTHROPIC_API_KEY": "sk-sneaky"], billing: .subscription, secret: nil)
        #expect(LineProcess.environment(adding: env, to: [:])["ANTHROPIC_API_KEY"] == nil)
    }

    @Test func claudeCodeAPIGetsOnlyAnthropicsKeyAndNothingThatOutranksIt() {
        let env = LineProcess.environment(adding: ClaudeCodeTransport.childEnvironment(path: "/bin", extra: [:], billing: .apiKey(.claude),
                                                                                       secret: claudeKey), to: parent)
        #expect(env["ANTHROPIC_API_KEY"] == claudeKey)
        for name in ["ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY", "CLAUDE_CODE_USE_BEDROCK"] { #expect(env[name] == nil, "\(name)") }
    }

    @Test func codexAPIGetsOnlyOpenAIsKeyThroughItsOwnProvider() {
        let cmd = CodexAppServerTransport.command(direct: false, path: "/bin", extra: [:], billing: .apiKey(.codex), secret: openAIKey)
        let env = LineProcess.environment(adding: cmd.environment, to: parent)
        #expect(env["OPENAI_API_KEY"] == openAIKey)
        for name in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CODEX_API_KEY"] { #expect(env[name] == nil, "\(name)") }
        #expect(cmd.arguments.first == "app-server")
        #expect(cmd.arguments.contains("model_provider=\"luna_openai\""))
        #expect(cmd.arguments.contains { $0.contains("env_key=\"OPENAI_API_KEY\"") && $0.contains("wire_api=\"responses\"") })
        #expect(!cmd.arguments.joined(separator: " ").contains(openAIKey), "the argv names the variable, never the key")
        #expect(CodexAppServerTransport.command(direct: false, path: nil, extra: [:], billing: .subscription, secret: nil).arguments == ["app-server"])
    }

    @Test func aKeyNeverReachesTheOtherProvidersCLI() {
        let claudeOnCodexKey = HarnessCredentials.overrides(kind: .claudeCode, billing: .apiKey(.codex), key: openAIKey)
        let codexOnClaudeKey = HarnessCredentials.overrides(kind: .codex, billing: .apiKey(.claude), key: claudeKey)
        #expect(!claudeOnCodexKey.values.contains(openAIKey) && !codexOnClaudeKey.values.contains(claudeKey))
        #expect(!ClaudeCodeTransport(cwd: URL(fileURLWithPath: "/tmp")).setBilling(.apiKey(.codex)))
        #expect(!CodexAppServerTransport(cwd: URL(fileURLWithPath: "/tmp")).setBilling(.apiKey(.claude)))
        #expect(ClaudeCodeTransport(cwd: URL(fileURLWithPath: "/tmp")).setBilling(.apiKey(.claude)))
    }

    @Test func theArgvAndASparesMatchKeyNeverHoldTheKeyAndDifferByChoice() {
        func launch(_ billing: AgentBilling, _ secret: String?) -> (ClaudeRun.Launch, key: String) {
            ClaudeCodeTransport.launch(executable: URL(fileURLWithPath: "/opt/homebrew/bin/claude"), path: "/bin",
                                       arguments: ClaudeStream.arguments(resume: "s-1", permissionMode: "default", model: nil),
                                       mcpConfig: "{}", cwd: URL(fileURLWithPath: "/w"), extra: [:], billing: billing, secret: secret)
        }
        let sub = launch(.subscription, nil), api = launch(.apiKey(.claude), claudeKey), other = launch(.apiKey(.claude), "sk-ant-api03-another")
        #expect(!api.0.arguments.joined(separator: " ").contains(claudeKey))
        #expect(!api.key.contains(claudeKey) && !api.key.contains("SECRET"))
        #expect(api.0.environment["ANTHROPIC_API_KEY"] == claudeKey)
        #expect(Set([sub.key, api.key, other.key]).count == 3, "a subscription spare never serves an API run, nor a spare on an old key")
        #expect(launch(.apiKey(.claude), claudeKey).key == api.key, "the same choice and key still match")
    }

    // MARK: - Spend and the rest

    @Test func aTurnOnAKeyAddsItsCostAndASubscriptionTurnDoesnt() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, archive: nil, held: HookServer.HeldRequests())
        var spent: [(AssistantProvider, Double)] = []
        var lifted: [AssistantProvider] = []
        var limits: [AssistantProvider] = []
        store.onKeySpend = { spent.append(($0, $1)) }
        store.onSubscriptionTurn = { lifted.append($0) }
        store.onSubscriptionLimit = { p, _ in limits.append(p) }
        let api = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"), harness: .claudeCodeAPI)
        #expect(fake.billing == .apiKey(.claude) && store.sessions.first { $0.id == api }?.harness == .claudeCodeAPI)
        fake.feed.yield(.limited(resetsAt: nil))
        fake.feed.yield(.turnEnded(TurnSummary(costUSD: 0.42)))
        await eventually("the key's turn is counted") { spent.count == 1 }
        #expect(spent.count == 1 && spent[0].0 == .claude && spent[0].1 == 0.42)
        #expect(limits.isEmpty && lifted.isEmpty, "a key's limits are the API's, not the plan's")

        let subFake = FakeTransport()
        let sub = AgentSessionStore(makeTransport: { _, _, _, _, _ in subFake }, archive: nil, held: HookServer.HeldRequests())
        sub.onKeySpend = { spent.append(($0, $1)) }
        sub.onSubscriptionTurn = { lifted.append($0) }
        sub.onSubscriptionLimit = { p, _ in limits.append(p) }
        _ = try await sub.open(kind: .codex, cwd: URL(fileURLWithPath: "/w"))
        #expect(subFake.billing == .subscription)
        subFake.feed.yield(.limited(resetsAt: now))
        subFake.feed.yield(.turnEnded(TurnSummary(costUSD: 1)))
        await eventually("the subscription's turn is lifted") { limits == [.codex] && lifted == [.codex] }
        #expect(spent.count == 1 && limits == [.codex] && lifted == [.codex])
    }

    @Test func anEngineForTheOtherCLIIsRefusedBeforeAnythingStarts() async {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, archive: nil, held: HookServer.HeldRequests())
        await #expect(throws: AgentSessionStore.CannotBill.self) {
            try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"), harness: .codexAPI)
        }
        #expect(fake.starts == 0 && store.sessions.isEmpty)
    }

    @Test func codexReportsTokensAndTheTurnIsCostedAtLunasRates() {
        var s = CodexStream(threadId: "t")
        func usage(total: [String: Int], last: [String: Int]) -> JSONRPC.Incoming {
            .notification(method: "thread/tokenUsage/updated", params: JSONValue.wrap([
                "threadId": "t", "turnId": "u",
                "tokenUsage": ["total": total.merging(["reasoningOutputTokens": 0, "totalTokens": 0]) { a, _ in a },
                               "last": last.merging(["reasoningOutputTokens": 0, "totalTokens": 1]) { a, _ in a }]]))
        }
        // A resumed thread: its totals start with the turns before.
        _ = s.receive(usage(total: ["inputTokens": 5000, "cachedInputTokens": 1000, "outputTokens": 500],
                            last: ["inputTokens": 1000, "cachedInputTokens": 200, "outputTokens": 100]))
        _ = s.receive(usage(total: ["inputTokens": 6500, "cachedInputTokens": 1500, "outputTokens": 700],
                            last: ["inputTokens": 1500, "cachedInputTokens": 500, "outputTokens": 200]))
        let end = s.receive(.notification(method: "turn/completed", params: JSONValue.wrap(["threadId": "t", "turn": ["id": "u", "status": "completed"]])))
        guard case .turnEnded(let summary)? = end.events.last else { Issue.record("no turn end"); return }
        #expect(summary.tokens == TokenCounts(input: 1800, output: 300, cacheRead: 700))
        let usd = HarnessSpendMeter.cost(summary, kind: .codex, model: "gpt-5.5")
        #expect(usd != nil && usd! > 0)
        #expect(HarnessSpendMeter.cost(TurnSummary(costUSD: 0.3), kind: .claudeCode, model: nil) == 0.3)
        #expect(HarnessSpendMeter.cost(TurnSummary(), kind: .codex, model: nil) == nil)
    }

    @Test func eightyNinetyAndAHundredAreSaidOnceAndTheKeyRestsUntilTheMonthTurns() throws {
        let setup = HarnessSetup(defaults: nil, keychain: KeychainStore(memory: [AssistantProvider.claude.keyItem: claudeKey]))
        let nov = Date(timeIntervalSince1970: 1_794_744_000) // 2026-11-15 12:00 UTC
        #expect(try setup.keyForRun(.claude, now: nov) == claudeKey)
        #expect(setup.recordTurn(32, for: .claude, at: nov)?.text == "Claude Code · API: 80% of its month")
        #expect(setup.recordTurn(0.5, for: .claude, at: nov) == nil, "80 % is said once")
        #expect(setup.recordTurn(4, for: .claude, at: nov)?.text == "Claude Code · API: 91% of its month")
        let full = setup.recordTurn(4, for: .claude, at: nov)
        #expect(full?.text == "Claude Code · API is resting until next month" && full?.detail == "$40.50 of $40")
        #expect(throws: HarnessCredentials.KeyRefused.self) { try setup.keyForRun(.claude, now: nov) }
        do { _ = try setup.keyForRun(.claude, now: nov) } catch {
            #expect(error.localizedDescription.hasPrefix("Claude Code · API is resting until Dec 1 ($40.50 of $40)"))
        }
        let dec = Date(timeIntervalSince1970: 1_796_212_800) // 2026-12-02 12:00 UTC
        #expect(try setup.keyForRun(.claude, now: dec) == claudeKey, "a new month starts at zero")
        #expect(setup.spend.spent(.claude, at: dec) == 0)
        #expect(throws: HarnessCredentials.KeyRefused.self) { try setup.keyForRun(.codex, now: nov) }
    }

    // MARK: - Start's decision

    @Test func aRestingKeyWithNoFallbackWaitsSaysWhyAndOffersTheSubscription() {
        let c = choices(keys: [.codex], spent: [.codex: 40])
        #expect(HarnessStart.decide(.codexAPI, choices: c)
                == .wait("Codex · API is resting until Dec 1 ($40 of $40). Set a fallback in Settings → Sessions → Start on this Mac, or pick another engine for this ticket.",
                         offer: .codex))
    }

    @Test func signedOutOrAtItsUsageLimitStartMovesToTheFallbackAndSaysSo() {
        let signedOut = choices(signIn: [.claude: .signedOut, .codex: .signedIn(plan: "ChatGPT")]) { $0.fallback = .codex }
        #expect(HarnessStart.decide(.claudeCode, choices: signedOut) == .run(.codex, switched: "Switched to Codex: Claude Code is signed out"))
        let limited = choices(limited: [.claude: now.addingTimeInterval(4 * 3600)]) { $0.fallback = .codex }
        #expect(limited.readiness(.claudeCode) == .limited(until: now.addingTimeInterval(4 * 3600)))
        #expect(HarnessStart.decide(.claudeCode, choices: limited)
                == .run(.codex, switched: "Switched to Codex: Claude Code reached its usage limit until 14:00"))
        let rested = choices(keys: [.claude, .codex], spent: [.codex: 41]) { $0.startOn = .codexAPI; $0.fallback = .claudeCode }
        #expect(HarnessStart.decide(.codexAPI, choices: rested)
                == .run(.claudeCode, switched: "Switched to Claude Code: Codex · API is resting until Dec 1 ($41 of $40)"))
        #expect(HarnessStart.decide(.claudeCode, choices: choices(limited: [.claude: now.addingTimeInterval(-60)])) == .run(.claudeCode, switched: nil),
                "a limit whose time has passed is lifted")
    }

    @Test func startNeverMovesToAnAPIChoiceTheUserDidntSet() {
        // Claude Code · API is ready, but nobody set it as the fallback.
        let c = choices(signIn: [.claude: .signedOut, .codex: .signedOut], keys: [.claude])
        guard case .wait(let why, let offer) = HarnessStart.decide(.claudeCode, choices: c) else { Issue.record("it ran"); return }
        #expect(why.hasPrefix("Claude Code is signed out.") && offer == nil, "no · API choice offered either")
        // Set as the fallback, it is the user's choice.
        let set = choices(signIn: [.claude: .signedOut], keys: [.claude]) { $0.fallback = .claudeCodeAPI }
        #expect(HarnessStart.decide(.claudeCode, choices: set) == .run(.claudeCodeAPI, switched: "Switched to Claude Code · API: Claude Code is signed out"))
        // A fallback that can't run either says so.
        let both = choices(signIn: [.claude: .signedOut, .codex: .signedOut]) { $0.fallback = .codex }
        guard case .wait(let line, _) = HarnessStart.decide(.claudeCode, choices: both) else { Issue.record("it ran"); return }
        #expect(line == "Claude Code is signed out. Its fallback, Codex, can't run either: Codex is signed out.")
    }

    @Test func aSignInNotYetAskedIsTriedTheCLISaysIfItsSignedOut() {
        #expect(HarnessStart.decide(.claudeCode, choices: choices(signIn: [:])) == .run(.claudeCode, switched: nil))
    }

    // MARK: - The menus

    @Test func theMenuListsEveryChoiceSideBySideWithSpendAndAddAKey() {
        let items = choices(keys: [.codex], spent: [.codex: 12]).menu()
        #expect(items.map(\.choice) == HarnessChoice.allCases)
        #expect(items.map(\.detail) == ["subscription", "Add a key…", "subscription", "per token · $12 of $40", HarnessChoices.appleMenuLine])
        #expect(items.map(\.action) == [.pick, .addKey, .pick, .pick, .pick])
        #expect(items.filter(\.startsEngine).map(\.choice) == [.codex, .apple] && items.last?.lighter == true)
        let limited = choices(limited: [.claude: now.addingTimeInterval(4 * 3600)]).menu()
        #expect(limited[0].action == .unavailable && limited[0].detail == "Limit until 14:00")
        let composer = EngineMenus.composerItems(items)
        #expect(composer.last?.action == .unavailable && composer.dropLast().map(\.action) == items.dropLast().map(\.action))
    }

    // MARK: - Start on the board

    private final class Box { var choices: HarnessChoices; init(_ c: HarnessChoices) { choices = c } }

    private struct Rig {
        let store: BoardStore
        let sessions: AgentSessionStore
        let fake: FakeTransport
        let runs: RunController
        let project: BoardProject
        let box: Box
        var kinds: () -> [AgentKind]
    }

    private func rig(_ c: HarnessChoices) -> Rig {
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let fake = FakeTransport()
        final class Kinds { var all: [AgentKind] = [] }
        let kinds = Kinds()
        let sessions = AgentSessionStore(makeTransport: { kind, _, _, _, _ in kinds.all.append(kind); return fake }, archive: nil,
                                         held: HookServer.HeldRequests())
        let box = Box(c)
        let runs = RunController(store: { store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")),
                                 device: "mac-1", harness: { box.choices })
        let project = store.addProject(named: "luna-notch", folder: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"))
        return Rig(store: store, sessions: sessions, fake: fake, runs: runs, project: project, box: box, kinds: { kinds.all })
    }

    @Test func startOnARestingKeySaysWhyOnTheTicketAndOffersTheFallback() async {
        let r = rig(choices(keys: [.codex], spent: [.codex: 40]))
        let t = r.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: r.project.id)
        r.store.edit(t.id) { $0.engine = .codexAPI }
        r.store.letASessionWork(t.id); r.runs.startHere(t.id)
        await eventually("the refusal is said") { r.runs.lastError != nil }
        #expect(r.runs.lastError?.message.hasPrefix("Codex · API is resting until Dec 1 ($40 of $40)") == true)
        #expect(r.runs.lastError?.offer == .codex)
        #expect(r.store.task(t.id)?.comments.last?.body.hasPrefix("Did not start: Codex · API is resting until Dec 1 ($40 of $40)") == true)
        #expect(r.fake.starts == 0 && r.store.task(t.id)?.runs.isEmpty == true)
        // The user's click on the offer runs it there, on the subscription.
        r.store.letASessionWork(t.id); r.runs.startHere(t.id, on: .codex)
        await eventually("the run starts on the fallback") { r.store.task(t.id)?.runs.last != nil }
        #expect(r.store.task(t.id)?.runs.last?.engine == .codex && r.fake.billing == .subscription && r.kinds() == [.codex])
    }

    @Test func aSignedOutChoiceStartsOnTheFallbackAndTheTicketSaysItSwitched() async {
        let r = rig(choices(signIn: [.claude: .signedOut, .codex: .signedIn(plan: "ChatGPT")]) { $0.fallback = .codex })
        let t = r.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: r.project.id)
        r.store.letASessionWork(t.id); r.runs.startHere(t.id)
        await eventually("the run starts on the fallback") { r.store.task(t.id)?.runs.last != nil }
        let ticket = r.store.task(t.id)
        #expect(ticket?.runs.last?.engine == .codex && ticket?.runs.last?.kind == .codex && r.kinds() == [.codex])
        #expect(ticket?.comments.contains { $0.body == "Switched to Codex: Claude Code is signed out" && $0.runId == ticket?.runs.last?.id } == true)
        #expect(ticket?.comments.contains { $0.body == "You pressed Start · Claude Code on Codex" } == true)
    }

    @Test func anAPIChoiceStartsItsCLIOnItsKeyWithTheKeysModel() async throws {
        let r = rig(choices(keys: [.claude]) { $0.setModel("claude-opus-5-5", for: .claude) })
        let t = r.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: r.project.id)
        r.store.edit(t.id) { $0.engine = .claudeCodeAPI }
        let id = try await r.runs.launch(t.id)
        #expect(r.fake.billing == .apiKey(.claude))
        let session = try #require(r.sessions.sessions.first { $0.id == id })
        #expect(session.harness == .claudeCodeAPI && session.chosenModel == "claude-opus-5-5")
        #expect(r.store.task(t.id)?.runs.last?.engine == .claudeCodeAPI)
    }

    @Test func aRunsNextTurnIsntSentWhileItsKeyRests() async throws {
        let r = rig(choices(keys: [.claude]))
        let t = r.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: r.project.id)
        r.store.edit(t.id) { $0.engine = .claudeCodeAPI }
        _ = try await r.runs.launch(t.id)
        var spent = 0
        r.sessions.onKeySpend = { _, _ in spent += 1 }
        r.fake.feed.yield(.turnEnded(TurnSummary(costUSD: 0.1)))
        await eventually("the turn's spend is counted") { spent == 1 }
        let sent = r.fake.sent.count
        r.box.choices = choices(keys: [.claude], spent: [.claude: 40])
        r.runs.reply(to: t.id, "Go on.", send: true)
        await eventually("the refusal lands on the ticket") { r.store.task(t.id)?.comments.last?.body.hasPrefix("Not sent:") == true }
        #expect(r.fake.sent.count == sent, "never a turn on a resting key")
        #expect(r.store.task(t.id)?.comments.last?.body.hasPrefix("Not sent: Claude Code · API is resting until Dec 1 ($40 of $40)") == true)
    }

    @Test func appleIntelligenceStartsOnTheSamePathWithNoKeyAndNoSpend() async throws {
        let r = rig(choices())
        var spent: [(AssistantProvider, Double)] = []
        r.sessions.onKeySpend = { spent.append(($0, $1)) }
        let t = r.store.addTask(title: "Summarize", column: BoardStage.plan.rawValue, project: r.project.id)
        r.store.edit(t.id) { $0.engine = .apple }
        let id = try await r.runs.launch(t.id)
        let session = try #require(r.sessions.sessions.first { $0.id == id })
        #expect(r.kinds() == [.apple] && session.kind == .apple && session.harness == nil)
        #expect(r.fake.billingAsked == 0, "Apple's runner is never asked who pays")
        #expect(r.fake.sent.count == 1 && r.fake.sent[0].hasPrefix("Summarize"), "Start's prompt, as any run's")
        #expect(r.store.task(t.id)?.runs.last?.engine == .apple && r.store.task(t.id)?.runs.last?.kind == .apple)
        r.fake.feed.yield(.turnEnded(TurnSummary(costUSD: 0.5)))
        await eventually("the turn ends") { r.sessions.sessions.first { $0.id == id }?.status == .idle }
        #expect(spent.isEmpty, "its turns cost nothing and go on no key's month")
    }

    @Test func theGateHoldsAStartForItsQuestionAndTheAnswerStartsIt() async {
        let r = rig(choices())
        let t = r.store.addTask(title: "T", column: BoardStage.plan.rawValue, project: r.project.id)
        let q = HarnessStartGate.Question(title: "This ticket may be too much for Apple Intelligence", reasons: ["6 subtasks"],
                                          anyway: .apple, offer: .claudeCode)
        r.runs.gate = HarnessStartGate { $0.choice == .claudeCode ? .ask(q) : .allow }
        r.store.letASessionWork(t.id); r.runs.startHere(t.id)
        await eventually("the gate asks") { r.runs.gateQuestion != nil }
        #expect(r.runs.gateQuestion?.task == t.id && r.runs.gateQuestion?.question == q && r.fake.starts == 0)
        r.store.letASessionWork(t.id); r.runs.startHere(t.id, on: .claudeCode, confirmed: true)
        await eventually("the answer starts it") { r.fake.starts == 1 }
        #expect(r.store.task(t.id)?.runs.count == 1 && r.fake.starts == 1)
    }

    @Test func aSwitchedTicketDropsTheOtherCLIsFlags() {
        var task = BoardTask(number: 1, title: "T", columnId: BoardStage.plan.rawValue, order: 0)
        task.model = "claude-opus-5-5"; task.mode = "acceptEdits"; task.effort = "high"
        let claude = HarnessRecipe.builtIns.first { $0.agent.kind == .claudeCode }!
        let onCodex = RunController.flags(task: task, project: nil, recipe: claude, choice: .codex, settings: HarnessSettings())
        #expect(onCodex.model == nil && onCodex.mode == nil && onCodex.effort == nil)
        let onClaude = RunController.flags(task: task, project: nil, recipe: claude, choice: .claudeCodeAPI, settings: HarnessSettings())
        #expect(onClaude.model == "claude-opus-5-5" && onClaude.mode == "acceptEdits" && onClaude.effort == "high")
        var keyModel = HarnessSettings()
        keyModel.setModel("gpt-5.5", for: .codex)
        #expect(RunController.flags(task: BoardTask(number: 1, title: "T", columnId: BoardStage.plan.rawValue, order: 0), project: nil, recipe: claude, choice: .codexAPI, settings: keyModel).model == "gpt-5.5")
    }
}
