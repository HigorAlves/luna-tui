import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Start on a ticket whose engine is Apple Intelligence: a big ticket asks
/// first through Start's one gate (Bigger tickets: Ask, `HarnessStartGate.apple`),
/// starts anyway with a note, or starts as any other; the answer is only ever
/// the user's click, a new Start; the run is an ordinary session of kind
/// `.apple` in Apple's own mode, opened on Start's one path, never billed.
@MainActor
@Suite(.tags(.process))
struct RunControllerAppleTests {
    private struct Rig {
        let store: BoardStore
        let sessions: AgentSessionStore
        let fake: FakeTransport
        let runs: RunController
        let project: BoardProject
        let kinds: Kinds
    }

    final class Kinds { var opened: [(AgentKind, String)] = [] }

    private func make(_ bigger: HarnessSettings.BiggerTickets, startOn: HarnessChoice = .apple) -> Rig {
        let store = BoardStore(folders: ProjectFolders(defaults: nil))
        let fake = FakeTransport()
        let kinds = Kinds()
        let sessions = AgentSessionStore(makeTransport: { kind, _, _, _, mode in kinds.opened.append((kind, mode)); return fake },
                                         held: HookServer.HeldRequests())
        var settings = HarnessSettings()
        settings.startOn = startOn
        settings.biggerTickets = bigger
        settings.biggerTicketsOffer = .claudeCode
        let facts = HarnessFacts(signIn: [.claude: .signedIn(plan: "Claude Max"), .codex: .signedIn(plan: "ChatGPT")], apple: .available, runsCLIs: true)
        let choices = HarnessChoices(settings: settings, facts: facts)
        let runs = RunController(store: { store }, sessions: sessions, catalog: HarnessCatalog(pluginsFile: URL(fileURLWithPath: "/nonexistent")),
                                 device: "mac-1", harness: { choices })
        let project = store.addProject(named: "luna-notch", folder: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"))
        return Rig(store: store, sessions: sessions, fake: fake, runs: runs, project: project, kinds: kinds)
    }

    private func big(_ rig: Rig) -> BoardTask {
        let t = rig.store.addTask(title: "Move the board onto eight stages", column: BoardStage.plan.rawValue, project: rig.project.id,
                                  checklist: (1...6).map { "step \($0)" })
        rig.store.edit(t.id) { $0.acceptance = (1...4).map { BoardCheck(text: "true \($0)") } }
        return rig.store.task(t.id)!
    }

    /// A wait for a "nothing starts" check: the press is answered first, then this proves nothing came after it.
    private func quiet() async { try? await Task.sleep(for: .milliseconds(30)) }

    @Test func aBigTicketAsksAndStartsNothing() async throws {
        let rig = make(.ask)
        let t = big(rig)
        #expect(rig.runs.engine(for: t) == .apple)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("asked") { rig.runs.appleQuestion != nil }
        let q = try #require(rig.runs.appleQuestion)
        #expect(q.ticket == "LUNA-1 · Move the board onto eight stages")
        #expect(q.reasons == ["6 subtasks and 4 acceptance criteria"])
        #expect(q.offer == .claudeCode)
        #expect(rig.runs.gateQuestion?.task == t.id && rig.runs.gateQuestion?.question.anyway == .apple)
        #expect(rig.sessions.sessions.isEmpty && rig.store.task(t.id)!.runs.isEmpty && rig.runs.queued.isEmpty)
        rig.runs.clearGateQuestion()
        await quiet()
        #expect(rig.runs.appleQuestion == nil && rig.runs.gateQuestion == nil && rig.sessions.sessions.isEmpty, "closed without a choice: nothing starts")
    }

    @Test func runOnTheOfferStartsClaudeCodeAndLeavesTheTicketsEngine() async throws {
        let rig = make(.ask)
        let t = big(rig)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("asked") { rig.runs.gateQuestion != nil }
        rig.runs.answerGateQuestion(anyway: false)
        await eventually("started") { rig.store.task(t.id)?.runs.last?.kind == .claudeCode }
        #expect(rig.kinds.opened.first?.0 == .claudeCode)
        let ticket = try #require(rig.store.task(t.id))
        #expect(ticket.runs.last?.kind == .claudeCode && ticket.runs.last?.engine == .claudeCode, "the switch the user made is the run's engine")
        #expect(ticket.engine == nil, "this Start only: the ticket's own engine is left as it was")
        #expect(rig.runs.gateQuestion == nil)
        #expect(ticket.comments.contains { $0.body.hasPrefix("You pressed Start · ") })
        #expect(!ticket.comments.contains { $0.body.hasPrefix("Started on Apple Intelligence") })
    }

    @Test func startOnAppleAnywayRunsOnAppleAndNotesIt() async throws {
        let rig = make(.ask)
        let t = big(rig)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("asked") { rig.runs.gateQuestion != nil }
        rig.runs.answerGateQuestion(anyway: true)
        await eventually("started") { rig.store.task(t.id)?.runs.last?.kind == .apple && rig.fake.sent.count == 1 }
        #expect(rig.kinds.opened.first?.0 == .apple)
        #expect(rig.kinds.opened.first?.1 == "default", "Apple's runner asks before each write")
        let ticket = try #require(rig.store.task(t.id))
        #expect(ticket.runs.last?.kind == .apple && ticket.runs.last?.engine == .apple && ticket.agent == .apple)
        #expect(ticket.comments.contains { $0.body.hasPrefix("You pressed Start · ") && $0.body.hasSuffix(" on Apple Intelligence") })
        #expect(ticket.comments.contains { $0.body == "Started on Apple Intelligence though it looks big: 6 subtasks and 4 acceptance criteria." })
        #expect(rig.fake.models.isEmpty || rig.fake.models.allSatisfy { $0 == nil }, "one model on device: none is chosen")
        #expect(rig.fake.billingAsked == 0, "Apple's runner is never asked who pays")
        #expect(rig.sessions.sessions.first?.harness == nil && rig.fake.sent.count == 1, "no key, no billing; the Start prompt is sent")
    }

    @Test func startAnywaySettingNeverAsksButNotes() async throws {
        let rig = make(.startAnyway)
        let t = big(rig)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("started") { rig.kinds.opened.first != nil && rig.store.task(t.id)?.runs.last?.kind == .apple }
        #expect(rig.runs.appleQuestion == nil)
        #expect(rig.kinds.opened.first?.0 == .apple)
        #expect(rig.store.task(t.id)!.comments.contains { $0.body.hasPrefix("Started on Apple Intelligence though it looks big") })
    }

    @Test func neverAskStartsWithNoNote() async throws {
        let rig = make(.neverAsk)
        let t = big(rig)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("started") { rig.kinds.opened.first != nil && rig.store.task(t.id)?.runs.last?.kind == .apple }
        #expect(rig.runs.appleQuestion == nil)
        #expect(rig.kinds.opened.first?.0 == .apple)
        #expect(!rig.store.task(t.id)!.comments.contains { $0.body.hasPrefix("Started on Apple Intelligence though") })
    }

    @Test func aSmallTicketOnAppleStartsInAppleModes() async throws {
        let rig = make(.ask)
        let t = rig.store.addTask(title: "Fix the typo", column: BoardStage.plan.rawValue, project: rig.project.id)
        rig.store.edit(t.id) { $0.mode = "acceptEdits" }
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("started") { rig.kinds.opened.first != nil }
        #expect(rig.runs.appleQuestion == nil)
        #expect(rig.kinds.opened.first?.0 == .apple && rig.kinds.opened.first?.1 == "acceptEdits")
    }

    @Test func aTicketNotOnAppleNeverAsks() async throws {
        let rig = make(.ask, startOn: .claudeCode)
        let t = big(rig)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("started") { rig.kinds.opened.first != nil && rig.store.task(t.id)?.runs.last?.engine == .claudeCode }
        #expect(rig.runs.appleQuestion == nil)
        #expect(rig.kinds.opened.first?.0 == .claudeCode)
        #expect(rig.store.task(t.id)!.runs.last?.engine == .claudeCode, "the gate asks only about Apple")
    }

    @Test func aQueuedTicketAnsweredOnceIsNotAskedAgainWhenItsSlotFrees() async throws {
        let rig = make(.ask)
        rig.store.editProject(rig.project.id) { $0.maxRuns = 1 }
        let busy = rig.store.addTask(title: "Busy", column: BoardStage.plan.rawValue, project: rig.project.id)
        rig.store.edit(busy.id) { $0.engine = .codex }
        rig.store.letASessionWork(busy.id); rig.runs.startHere(busy.id)
        await eventually("busy started") { rig.store.task(busy.id)?.runs.last != nil }
        let t = big(rig)
        rig.store.letASessionWork(t.id); rig.runs.startHere(t.id)
        await eventually("asked") { rig.runs.gateQuestion?.task == t.id }
        #expect(rig.runs.queued.isEmpty, "asked at the press, before the queue")
        rig.runs.answerGateQuestion(anyway: true)
        await eventually("queued") { rig.runs.queued == [t.id] }
        #expect(rig.runs.gateQuestion == nil)
        rig.runs.stop(busy.id)
        await eventually("started when the slot freed") { rig.store.task(t.id)?.runs.last?.kind == .apple }
        #expect(rig.runs.gateQuestion == nil, "never asked again when the slot frees")
    }

    @Test func appleAsTheFallbackIsChosenAndGatedLikeAnyApple() {
        var settings = HarnessSettings()
        settings.startOn = .claudeCode
        settings.fallback = .apple
        let facts = HarnessFacts(signIn: [.claude: .signedOut, .codex: .signedOut], apple: .available, runsCLIs: true)
        #expect(HarnessStart.decide(.claudeCode, choices: HarnessChoices(settings: settings, facts: facts))
                == .run(.apple, switched: "Switched to Apple Intelligence: Claude Code is signed out"))
        let gate = HarnessStartGate.apple
        let task = BoardTask(number: 1, title: "T", columnId: BoardStage.plan.rawValue, order: 0)
        let recipe = HarnessRecipe.builtIns[0]
        #expect(gate.check(.init(task: task, recipe: recipe, choice: .claudeCode, settings: settings)) == .allow)
        var ask = settings
        ask.biggerTickets = .ask
        var bigTask = task
        bigTask.checklist = (1...6).map { BoardCheck(text: "step \($0)") }
        guard case .ask(let q) = gate.check(.init(task: bigTask, recipe: recipe, choice: .apple, settings: ask)) else { Issue.record("not asked"); return }
        #expect(q.title == AppleStartQuestion.title && q.anyway == .apple && q.offer != nil && q.reasons.first == "6 subtasks")
    }
}
