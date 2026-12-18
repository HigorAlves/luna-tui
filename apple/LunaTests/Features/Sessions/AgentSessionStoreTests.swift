import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A transport the test drives by hand.
final class FakeTransport: AgentTransport, @unchecked Sendable {
    let events: AsyncStream<AgentEvent>
    let feed: AsyncStream<AgentEvent>.Continuation
    var sent: [String] = []
    var models: [String?] = []
    var modes: [String] = []
    var efforts: [String?] = []
    var stopped = false
    var startThrows: Error?
    /// Each send from this one on throws (the next turn would not start).
    var sendThrows: Error?
    /// Held at the start of `start`, `send` and `setModel` until the test lets go.
    var gate: (@MainActor () async -> Void)?
    var starts = 0
    var expected = 0
    func expectTurn() { expected += 1 }
    var environment: [String: String] = [:]
    /// Whether a message sent mid-turn joins it; what was steered.
    var steers = true
    var steered: [(String, UUID)] = []
    var formAnswers: [(String, McpForm.Answer)] = []
    func answer(form id: String, _ answer: McpForm.Answer) async { formAnswers.append((id, answer)) }

    init() { (events, feed) = AsyncStream.makeStream(of: AgentEvent.self) }
    func start() async throws {
        starts += 1
        await gate?()
        if let startThrows { throw startThrows }
    }
    func send(_ text: String) async throws {
        await gate?()
        if let sendThrows { throw sendThrows }
        sent.append(text)
    }
    func steer(_ text: String, id: UUID) async -> Bool {
        guard steers else { return false }
        steered.append((text, id))
        return true
    }
    func setModel(_ model: String?) async throws { await gate?(); models.append(model) }
    func setMode(_ mode: String) async throws { modes.append(mode) }
    func setEffort(_ effort: String?) async throws { efforts.append(effort) }
    /// The names the store gave the session's agent.
    var names: [String] = []
    func setName(_ name: String) async { names.append(name) }
    func interrupt() async {}
    func stop() { stopped = true; feed.finish() }
    func setEnvironment(_ environment: [String: String]) { self.environment = environment }
    /// Who pays, as the store told it; `bills` false plays an agent that can't take a key.
    var billing: AgentBilling = .subscription
    var bills = true
    /// How many times the store asked who pays.
    var billingAsked = 0
    func setBilling(_ billing: AgentBilling) -> Bool { billingAsked += 1; self.billing = billing; return bills || billing == .subscription }
    /// The deny rules it was given; `denies` false plays an agent that can't keep them.
    var denied: [String]?
    var denies = true
    func deny(_ rules: [String]) -> Bool { denied = rules; return denies || rules.isEmpty }
    /// The session's secrets, as each spawn would read them.
    var secrets: (@Sendable () async -> [String: String])?
    func setSecrets(_ lookup: @escaping @Sendable () async -> [String: String]) { secrets = lookup }
}

/// The store: every session Luna runs, as the window reads it.
@MainActor
@Suite(.tags(.process))
struct AgentSessionStoreTests {
    private func make() -> (AgentSessionStore, FakeTransport) {
        let fake = FakeTransport()
        return (AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, streamSleep: streamSleep), fake)
    }

    /// The streamed beat waits here until `settle` ends it.
    private let beat = ManualSleeper()
    private var streamSleep: @MainActor (Duration) async -> Void { { [beat] in await beat.sleep($0) } }

    /// Lets the store's event task run, and a streamed beat land.
    private func settle() async {
        for round in 0..<500 {
            await Task.yield()
            if round % 25 == 24 { beat.fire() }
        }
    }

    /// `--include-partial-messages` hands over a reply a few characters at a
    /// time, and every piece changed `sessions`: the whole window, the board
    /// and the sidebar re-read themselves for each. The pieces gather for a
    /// beat and land as one change.
    @Test func aStreamedReplyLandsInBeatsNotPieces() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("go", to: id)
        await settle()
        let counter = ChangeCounter()
        counter.watch(store)
        let pieces = (0..<60).map { "w\($0) " }
        for p in pieces { fake.feed.yield(.textDelta(p)) }
        await settle()
        #expect(store.sessions[0].messages.last?.text == pieces.joined())
        #expect(store.sessions[0].streaming)
        #expect(counter.changes <= 3, "sixty pieces, one beat: \(counter.changes) changes")
        #expect(AgentSessionStore.streamBeat >= 1.0 / 60 && AgentSessionStore.streamBeat <= 1.0 / 20)
    }

    /// A tool call or a settled message that follows the pieces lands after them, in order.
    @Test func whatFollowsTheStreamKeepsItsPlace() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("go", to: id)
        fake.feed.yield(.textDelta("Look")); fake.feed.yield(.textDelta("ing."))
        fake.feed.yield(.toolStarted(ToolRecord(id: "t1", kind: .read, label: "Read · a.swift", detail: "a.swift")))
        fake.feed.yield(.textDelta("Do")); fake.feed.yield(.textDelta("ne."))
        fake.feed.yield(.message("Done!"))
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(store.sessions[0].messages.map(\.text) == ["go", "Looking.", "Read · a.swift", "Done!"])
        #expect(!store.sessions[0].streaming && store.sessions[0].status == .idle)
    }

    /// Sent while it works, a message joins the turn; Claude's echo delivers it.
    @Test func aMessageSentMidTurnSteersIt() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("also banana", to: id)
        #expect(fake.sent == ["go"] && fake.steered.map(\.0) == ["also banana"])
        let steer = try #require(store.sessions[0].messages.last)
        #expect(steer.waiting == .steering && steer.id == fake.steered.first?.1)
        fake.feed.yield(.steer(id: steer.id, delivered: true))
        await settle()
        #expect(store.sessions[0].messages.last?.waiting == nil)
    }

    /// One Claude never took goes back to the front of the queue, and out as the next turn.
    @Test func aSteerNotTakenIsTheNextTurn() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("then this", to: id)
        let steer = try #require(fake.steered.first?.1)
        fake.feed.yield(.steer(id: steer, delivered: false))
        await settle()
        #expect(store.sessions[0].messages.last?.waiting == .queued)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go", "then this"])
        #expect(store.sessions[0].messages.last?.waiting == nil && store.sessions[0].status == .working)
    }

    /// The notch's Cancel: a message queued for the next turn is taken back
    /// and never sent; one already joining the turn is the agent's.
    @Test func aQueuedMessageCanBeCancelled() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("first", to: id, steer: false)
        try await store.send("second", to: id, steer: false)
        let queued = store.sessions[0].queue
        #expect(store.cancelQueued(queued[0], in: id))
        #expect(store.sessions[0].queue == [queued[1]])
        #expect(!store.sessions[0].messages.contains { $0.id == queued[0] }, "out of the thread too")
        #expect(!store.cancelQueued(queued[0], in: id), "twice is nothing")
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go", "second"])
    }

    /// Steer now: a message queued for the next turn joins this one, and the
    /// turn ending does not send it a second time.
    @Test func aQueuedMessageCanSteerNow() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("first", to: id, steer: false)
        try await store.send("second", to: id, steer: false)
        let queued = store.sessions[0].queue
        #expect(queued.count == 2 && fake.steered.isEmpty)
        #expect(await store.steerNow(queued[1], in: id))
        #expect(fake.steered.map(\.0) == ["second"] && fake.steered.first?.1 == queued[1])
        #expect(store.sessions[0].queue == [queued[0]], "the other stays in line")
        #expect(store.sessions[0].messages.first { $0.id == queued[1] }?.waiting == .steering)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go", "first"], "only the one still queued goes as the next turn")
    }

    /// An agent that will not take it leaves it where it was in the line.
    @Test func aSteerNowRefusedGoesBackInItsPlace() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("a", to: id, steer: false)
        try await store.send("b", to: id, steer: false)
        let queued = store.sessions[0].queue
        fake.steers = false
        #expect(await store.steerNow(queued[0], in: id) == false)
        #expect(store.sessions[0].queue == queued)
        #expect(store.sessions[0].messages.first { $0.id == queued[0] }?.waiting == .queued)
        #expect(await store.steerNow(UUID(), in: id) == false, "a message not in the line is left alone")
    }

    @Test func steerNowIsOfferedOnlyForAMessageQueuedBehindABusyTurn() {
        #expect(AgentThreadView.canSteerNow(waiting: .queued, status: .working))
        #expect(AgentThreadView.canSteerNow(waiting: .queued, status: .approval))
        #expect(!AgentThreadView.canSteerNow(waiting: .steering, status: .working))
        #expect(!AgentThreadView.canSteerNow(waiting: .queued, status: .idle))
        #expect(!AgentThreadView.canSteerNow(waiting: nil, status: .working))
    }

    /// A session that opens a pull request itself has it linked as its own;
    /// one it only mentions is not.
    @Test func aPullRequestTheSessionCreatesIsLinkedToIt() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("open a pr", to: id)
        fake.feed.yield(.toolStarted(ToolRecord(id: "v", kind: .command, label: "Run · gh pr view", detail: "gh pr view 69")))
        fake.feed.yield(.toolFinished(id: "v", output: "https://github.com/o/r/pull/69", isError: false))
        await settle()
        #expect(store.sessions[0].linkedPullRequest == nil)
        fake.feed.yield(.toolStarted(ToolRecord(id: "c", kind: .command, label: "Run · gh pr create", detail: "gh pr create --fill")))
        fake.feed.yield(.toolFinished(id: "c", output: "https://github.com/o/r/pull/70\n", isError: false))
        await settle()
        #expect(store.sessions[0].linkedPullRequest?.absoluteString == "https://github.com/o/r/pull/70")
    }

    /// An agent that cannot steer keeps it queued until the turn ends.
    @Test func aMessageForAnAgentThatCannotSteerWaitsItsTurn() async throws {
        let (store, fake) = make()
        fake.steers = false
        let id = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("next", to: id)
        #expect(store.sessions[0].messages.last?.waiting == .queued && fake.sent == ["go"])
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go", "next"])
    }

    /// A subagent's row rides on its Agent call's row; a turn Claude starts itself shows as work.
    @Test func aSubagentRidesOnItsCallsRow() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        fake.feed.yield(.toolStarted(ToolRecord(id: "toolu_A", kind: .other, label: "Agent · Read README", detail: "Read README.md")))
        fake.feed.yield(.subagent(SubagentSnapshot(id: "toolu_A", name: "Read README", status: .done, lastText: "Lantern", tools: 1)))
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(store.sessions[0].messages.last?.tool?.subagent?.lastText == "Lantern")
        #expect(store.sessions[0].status == .idle)
        fake.feed.yield(.messageStarted(id: "m2"))
        await settle()
        #expect(store.sessions[0].status == .working, "Claude took a turn of its own: an agent it waited on finished")
    }

    /// A steer handed back after the turn already ended goes out at once.
    @Test func aSteerHandedBackToAnIdleSessionGoesNow() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("late", to: id)
        let steer = try #require(fake.steered.first?.1)
        fake.feed.yield(.turnEnded(TurnSummary()))
        fake.feed.yield(.steer(id: steer, delivered: false))
        await settle()
        #expect(fake.sent == ["go", "late"])
    }

    /// The token saver rides on what goes to the agent, never on what the thread shows.
    @Test func theSaversGuidanceGoesToTheAgentNotTheThread() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        store.setSaver(TokenSaver.State(packs: [.leanCode]), for: id)
        try await store.send("go", to: id)
        #expect(fake.sent.first?.hasPrefix("go\n\nResponse style (Luna token saver") == true)
        #expect(store.sessions[0].messages.first?.text == "go")
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        try await store.send("again", to: id)
        #expect(fake.sent.last == "again", "said once; restated only every eighth message")
    }

    /// ↩ while it works queues for the next turn; ⌘↩ steers this one (PandaCode's keys).
    @Test func returnQueuesAndCommandReturnSteers() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("later", to: id, steer: false)
        #expect(fake.steered.isEmpty && store.sessions[0].messages.last?.waiting == .queued)
        try await store.send("now", to: id, steer: true)
        #expect(fake.steered.map(\.0) == ["now"])
    }

    /// A form the notch can carry is asked there too; its answer goes back as the form's.
    @Test func aShortFormIsAnsweredFromTheNotch() async throws {
        let (store, fake) = make()
        var held: (payload: [String: Any], reply: HookServer.StreamReply)?
        var released: [UUID] = []
        let token = UUID()
        store.holdForm = { payload, reply in held = (payload, reply); return token }
        store.releaseForm = { released.append($0) }
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        let form = try #require(McpForm.claude(requestId: "r1", ["mcp_server_name": "github", "message": "Which?",
            "requested_schema": ["type": "object", "required": ["colour"], "properties": ["colour": ["type": "string", "enum": ["red", "blue"]]]]]))
        fake.feed.yield(.form(form))
        await settle()
        #expect(held?.payload["tool_name"] as? String == "AskUserQuestion")
        held?.reply.send(#"{"behavior":"allow","updatedInput":{"answers":{"colour":"blue"}}}"#)
        await settle()
        #expect(fake.formAnswers.first?.0 == "r1" && store.sessions[0].pendingForm == nil)
        #expect(released.isEmpty, "answered from the notch: nothing left there to take away")
    }

    // MARK: - Saved chats and forks

    private func archive() throws -> SessionArchive {
        let schema = Schema(versionedSchema: LunaSchemaCurrent.self)
        let container = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true))
        return SessionArchive(context: ModelContext(container))
    }

    /// A Git agent's deny rules reach its agent before it starts, and stay
    /// with the session: a relaunch's wake and a fork start with them too.
    /// An agent that can't keep them never starts.
    @Test func aSessionsDenyRulesStayWithIt() async throws {
        let kept = try archive()
        var made: [FakeTransport] = []
        let first = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, archive: kept, streamSleep: streamSleep)
        let named = UUID()
        let id = try await first.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"), id: named, denied: ["Edit", "Bash(gh api *)"])
        #expect(id == named, "the caller names it before it exists")
        #expect(made.last?.denied == ["Edit", "Bash(gh api *)"])
        await #expect(throws: AgentSessionStore.IdTaken.self) { try await first.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w"), id: named) }
        let fork = try #require(first.fork(id))
        #expect(first.sessions.first { $0.id == fork }?.denied == ["Edit", "Bash(gh api *)"])
        kept.flush()

        let again = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, archive: kept, streamSleep: streamSleep)
        #expect(again.sessions.first { $0.id == id }?.denied == ["Edit", "Bash(gh api *)"], "kept across a relaunch")
        try await again.send("more", to: id)
        #expect(made.last?.denied == ["Edit", "Bash(gh api *)"], "the wake starts with them")
        again.close(id); again.close(fork)

        let cannot = FakeTransport()
        cannot.denies = false
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in cannot }, streamSleep: streamSleep)
        await #expect(throws: AgentSessionStore.CannotDeny.self) {
            try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/w"), denied: ["Edit"])
        }
        #expect(store.sessions.isEmpty && cannot.starts == 0 && cannot.stopped)
        _ = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/w"))
        #expect(store.sessions.count == 1, "no rules asked: any agent starts")
    }

    /// A relaunch brings the chats back at rest; the next message wakes the agent on its own id.
    @Test func aSavedChatComesBackAndResumesOnItsId() async throws {
        let kept = try archive()
        let fake = FakeTransport()
        var resumed: [String?] = []
        let first = AgentSessionStore(makeTransport: { _, _, resume, _, _ in resumed.append(resume); return fake }, archive: kept, streamSleep: streamSleep)
        let id = try await first.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"))
        try await first.send("go", to: id)
        fake.feed.yield(.started(sessionId: "s-42"))
        fake.feed.yield(.message("done"))
        fake.feed.yield(.turnEnded(TurnSummary(costUSD: 0.5)))
        await settle()
        kept.flush()

        // Previous sessions off (Labs: Session tools): Close deletes, as it always did.
        let again = AgentSessionStore(makeTransport: { _, _, resume, _, _ in resumed.append(resume); return fake }, archive: kept,
                                      keepsClosed: { false }, streamSleep: streamSleep)
        let back = try #require(again.sessions.first)
        #expect(back.id == id && back.agentSessionId == "s-42" && back.status == .idle)
        #expect(back.messages.map(\.text) == ["go", "done"] && back.costUSD == 0.5)
        try await again.send("more", to: id)
        #expect(resumed.last == "s-42", "woken on Claude's own session id")
        again.close(id)
        #expect(kept.load().isEmpty, "closing a chat deletes it")
    }

    /// A fork is a new session with the thread; its first message carries the history.
    @Test func aForkCarriesTheConversationInItsFirstMessage() async throws {
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, streamSleep: streamSleep)
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("Fix the ring", to: id)
        made[0].feed.yield(.started(sessionId: "s1"))
        made[0].feed.yield(.message("It was the layer."))
        made[0].feed.yield(.turnEnded(TurnSummary()))
        await settle()
        let forked = try #require(store.fork(id))
        let copy = try #require(store.sessions.first { $0.id == forked })
        #expect(copy.agentSessionId == nil && copy.messages.count == 2 && copy.title.hasPrefix("Fork · "))
        try await store.send("Now the dots", to: forked)
        let fork = try #require(made.last)
        #expect(made.count == 2, "the fork runs its own agent")
        let sent = try #require(fork.sent.last)
        #expect(sent.hasPrefix("Now the dots") && sent.contains("User: Fix the ring") && sent.contains("Assistant: It was the layer."))
        fork.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        try await store.send("And the rest", to: forked)
        #expect(!(fork.sent.last ?? "").contains("Earlier in this conversation"), "said once")
    }

    @Test func aLongHistoryKeepsItsNewestPart() {
        let messages = (0..<300).map { AgentMessage(role: .user, text: "message \($0) " + String(repeating: "x", count: 300)) }
        let handoff = AgentSessionStore.handoff(messages) ?? ""
        #expect(handoff.utf8.count <= AgentSessionStore.handoffBytes + 200)
        #expect(handoff.contains("message 299") && !handoff.contains("message 0 "))
    }

    /// A Claude session Luna runs has no hook: what the notch hears comes from the store.
    @Test func aClaudeSessionTellsTheNotchFromItsStream() async throws {
        let (store, fake) = make()
        var heard: [String] = []
        store.tellNotch = { heard.append($0.name) }
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/demo"))
        try await store.send("go", to: id)
        fake.feed.yield(.started(sessionId: "abc"))
        fake.feed.yield(.toolStarted(ToolRecord(id: "t1", kind: .command, label: "Run · ls", detail: "ls")))
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        store.close(id)
        #expect(heard == ["SessionStart", "UserPromptSubmit", "PreToolUse", "Stop", "SessionEnd"])
    }

    @Test func closingASessionDropsWhatItWasStreaming() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("go", to: id)
        fake.feed.yield(.textDelta("half"))
        store.close(id)
        await settle()
        #expect(store.sessions.isEmpty)
    }

    @Test func openingStartsAndSettlesIdle() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp/work"))
        #expect(store.sessions.first?.status == .starting)
        #expect(store.sessions.first?.title == "work", "the folder's name until there is a prompt")
        #expect(store.sessions.first?.mode == "default")
        fake.feed.yield(.started(sessionId: "abc"))
        await settle()
        #expect(store.sessions.first?.status == .idle)
        #expect(store.sessions.first?.agentSessionId == "abc")
        #expect(store.sessions.first?.id == id)
        #expect(store.sessions.first?.models == AgentKind.claudeCode.builtInModels)
    }

    @Test func aPromptBecomesATurnWithToolsInside() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("hello there\nsecond line", to: id)
        #expect(fake.sent == ["hello there\nsecond line"])
        #expect(store.sessions[0].title == "hello there", "the first prompt's first line names the session")
        #expect(store.sessions[0].messages.map(\.text) == ["hello there\nsecond line"])
        #expect(store.sessions[0].status == .working)
        fake.feed.yield(.textDelta("h")); fake.feed.yield(.textDelta("i"))
        await settle()
        #expect(store.sessions[0].messages.last?.text == "hi")
        fake.feed.yield(.message("hi!"))
        let tool = ToolRecord(id: "t1", kind: .command, label: "Run · ls", detail: "ls")
        fake.feed.yield(.toolStarted(tool))
        fake.feed.yield(.toolFinished(id: "t1", output: "a\nb", isError: false))
        fake.feed.yield(.message("Two files."))
        fake.feed.yield(.turnEnded(TurnSummary(costUSD: 0.5, durationMs: 10, model: "claude-sonnet-5-5")))
        await settle()
        let m = store.sessions[0].messages
        #expect(m.map(\.text) == ["hello there\nsecond line", "hi!", "Run · ls", "Two files."])
        #expect(m[2].tool?.output == "a\nb" && m[2].tool?.finished == true)
        #expect(store.sessions[0].status == .idle)
        #expect(store.sessions[0].unread, "a turn ended while nobody marked it read")
        #expect(store.sessions[0].costUSD == 0.5)
        #expect(store.sessions[0].model == "claude-sonnet-5-5")
        #expect(store.sessions[0].lastTurn == TurnSummary(costUSD: 0.5, durationMs: 10, model: "claude-sonnet-5-5"))
        store.markRead(id)
        #expect(!store.sessions[0].unread)
    }

    /// An approval is HookServer's, held on its one queue; the session mirrors
    /// it and has no way of its own to answer it.
    @Test func anApprovalWaitsOnTheQueueNotTheSession() async throws {
        let held = HookServer.HeldRequests()
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, held: held, streamSleep: streamSleep)
        _ = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/tmp"))
        #expect(store.sessions[0].mode == "workspace-write")
        fake.feed.yield(.started(sessionId: "t1"))
        await settle()
        let info = ApprovalInfo(sessionId: "t1", tool: "Bash", command: "rm -rf build")
        held.approvals = [info]
        await settle()
        #expect(store.sessions[0].status == .approval)
        #expect(store.sessions[0].pendingApproval == AgentApproval(id: info.id.uuidString, kind: .command, detail: "rm -rf build", reason: nil))
        held.approvals = []
        await settle()
        #expect(store.sessions[0].pendingApproval == nil)
    }

    @Test func modelsAndModesComeFromTheAgentAndGoBackToIt() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .codex, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.models([AgentModel(id: "gpt-6-luna", label: "GPT 6 Luna")]))
        await settle()
        #expect(store.sessions[0].models.map(\.id) == ["gpt-6-luna"])
        try await store.setModel("gpt-6-luna", for: id)
        #expect(fake.models == ["gpt-6-luna"] && store.sessions[0].chosenModel == "gpt-6-luna")
        try await store.setMode("read-only", for: id)
        #expect(fake.modes == ["read-only"] && store.sessions[0].mode == "read-only")
        try await store.setEffort("high", for: id)
        #expect(fake.efforts == ["high"] && store.sessions[0].effort == "high")
    }

    @Test func failuresAndExitsShow() async throws {
        let (store, fake) = make()
        _ = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.failed("boom")); await settle()
        #expect(store.sessions[0].status == .failed("boom"))
        fake.feed.yield(.exited(1)); await settle()
        #expect(store.sessions[0].status == .failed("boom"), "an exit after a failure keeps the reason")
    }

    @Test func aStartThatThrowsLeavesNoSession() async {
        let fake = FakeTransport()
        fake.startThrows = ClaudeCodeTransport.NotFound()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake }, streamSleep: streamSleep)
        await #expect(throws: ClaudeCodeTransport.NotFound.self) {
            try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        }
        #expect(store.sessions.isEmpty)
    }

    @Test func closingStopsTheTransport() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        store.close(id)
        #expect(fake.stopped && store.sessions.isEmpty)
    }

    // MARK: - Review fixes

    /// A failed turn is no dead end: the next message starts a turn again,
    /// and what was queued is offered again (Send now), not lost.
    @Test func aFailedSessionTakesTheNextMessage() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("next", to: id, steer: false)
        fake.feed.yield(.failed("boom"))
        await settle()
        #expect(store.sessions[0].status == .failed("boom") && store.sessions[0].queueHeld)
        #expect(fake.sent == ["go"], "the queue is not sent into what failed")
        try await store.send("again", to: id)
        #expect(fake.sent == ["go", "again"] && store.sessions[0].status == .working)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go", "again", "next"], "the user spoke: the line moves again")
    }

    @Test func sendNowTakesUpAHeldLine() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("next", to: id, steer: false)
        fake.feed.yield(.failed("boom"))
        await settle()
        store.resumeQueue(id)
        await settle()
        #expect(fake.sent == ["go", "next"] && store.sessions[0].status == .working && !store.sessions[0].queueHeld)
    }

    /// A queued message the agent will not take: the session says why, and
    /// the message goes back to the head of the line, not lost in "Working".
    @Test func aQueuedMessageThatCannotGoFailsTheSessionAndStaysFirst() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("first", to: id, steer: false)
        try await store.send("second", to: id, steer: false)
        let queued = store.sessions[0].queue
        fake.sendThrows = ClaudeCodeTransport.NotFound()
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(store.sessions[0].status == .failed(ClaudeCodeTransport.NotFound().localizedDescription))
        #expect(store.sessions[0].queue == queued, "back at the head, in its place")
        #expect(store.sessions[0].messages.first { $0.id == queued[0] }?.waiting == .queued)
    }

    /// Stop ends the turn and holds the line: nothing queued starts by itself.
    @Test func stopHoldsTheLineUntilTheUserSends() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("next", to: id, steer: false)
        await store.interrupt(id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go"] && store.sessions[0].status == .idle)
        try await store.send("instead", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent == ["go", "instead", "next"])
    }

    /// What `#N` are rides with a queued message, and with one handed back.
    @Test func aQueuedMessageKeepsItsContext() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        try await store.send("fix #3", to: id, steer: false, context: "\n\n#3: the ring")
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent.last == "fix #3\n\n#3: the ring")
        try await store.send("and #4", to: id, steer: true, context: "\n\n#4: the dots")
        let steer = try #require(fake.steered.last)
        #expect(steer.0 == "and #4\n\n#4: the dots")
        fake.feed.yield(.steer(id: steer.1, delivered: false))
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(fake.sent.last == "and #4\n\n#4: the dots", "handed back, it goes with what it was sent with")
        #expect(fake.expected >= 2, "the transport was told a turn is coming")
    }

    /// Closing a session while a choice or a message is on its way to the
    /// agent writes nothing into the session that took its place.
    @Test func closingMidAwaitWritesIntoNoOtherSession() async throws {
        var made: [FakeTransport] = []
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in let f = FakeTransport(); made.append(f); return f }, streamSleep: streamSleep)
        let a = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/a"))
        let b = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/b"))
        var letGo: CheckedContinuation<Void, Never>?
        made[0].gate = { await withCheckedContinuation { letGo = $0 } }
        let choosing = Task { try await store.setModel("opus", for: a) }
        await settle()
        store.close(a)
        letGo?.resume()
        try await choosing.value
        let sending = Task { try await store.send("go", to: b) }
        try await sending.value
        #expect(store.sessions.count == 1 && store.sessions[0].id == b)
        #expect(store.sessions[0].chosenModel == nil, "the closed session's model went nowhere")
        #expect(store.sessions[0].messages.map(\.text) == ["go"])
    }

    /// Two quick messages to a resting session start one agent, not two.
    @Test func twoQuickSendsWakeOneAgent() async throws {
        var made: [FakeTransport] = []
        // Once both sends are issued, the first start waits here: the second send comes while it is under way.
        var letGo: CheckedContinuation<Void, Never>?
        var gating = false
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in
            let f = FakeTransport()
            f.gate = { guard gating else { return }; gating = false; await withCheckedContinuation { letGo = $0 } }
            made.append(f); return f
        }, streamSleep: streamSleep)
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        let forked = try #require(store.fork(id))
        gating = true
        async let one: Void = store.send("one", to: forked)
        async let two: Void = store.send("two", to: forked)
        for _ in 0..<500 where letGo == nil { await Task.yield() }
        for _ in 0..<50 { await Task.yield() }
        letGo?.resume()
        _ = try await (one, two)
        #expect(made.count == 2, "the source's agent and one for the fork")
        #expect(made[1].starts == 1)
        #expect(made[1].sent.count == 1, "one turn; the other message joins it or waits: \(made[1].sent)")
        let waiting = store.sessions.first { $0.id == forked }?.messages.filter { $0.waiting != nil }.count
        #expect(waiting == 1 || !made[1].steered.isEmpty)
    }

    /// The header's states clear: a limit once a turn goes through (or its
    /// time has passed), the compacting ring at a turn's end or failure.
    @Test func theHeadersStatesClear() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        try await store.send("go", to: id)
        fake.feed.yield(.limited(resetsAt: Date().addingTimeInterval(3600)))
        fake.feed.yield(.compacting)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(!store.sessions[0].limited && store.sessions[0].limitedUntil == nil && !store.sessions[0].compacting)
        try await store.send("again", to: id)
        fake.feed.yield(.limited(resetsAt: Date().addingTimeInterval(-1)))
        fake.feed.yield(.usage(usedTokens: 10, contextWindow: nil))
        await settle()
        #expect(!store.sessions[0].limited, "its time passed: the next event clears it")
        fake.feed.yield(.compacting)
        fake.feed.yield(.failed("boom"))
        await settle()
        #expect(!store.sessions[0].compacting)
    }

    /// The thread on screen is read as it comes: its turn ending is not unread.
    @Test func theOpenSessionIsNotMarkedUnread() async throws {
        let (store, fake) = make()
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        store.viewing = id
        try await store.send("go", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(!store.sessions[0].unread)
        store.viewing = nil
        try await store.send("again", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await settle()
        #expect(store.sessions[0].unread)
    }

    @Test func theTranscriptIsCapped() async throws {
        let (store, fake) = make()
        _ = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        for i in 0..<(AgentSession.maxMessages + 5) { fake.feed.yield(.message("m\(i)")) }
        await settle()
        #expect(store.sessions[0].messages.count == AgentSession.maxMessages)
        #expect(store.sessions[0].messages.first?.text == "m5")
    }
}

/// Counts the changes of `sessions` SwiftUI would see.
@MainActor
final class ChangeCounter {
    private(set) var changes = 0
    func watch(_ store: AgentSessionStore) {
        withObservationTracking { _ = store.sessions } onChange: {
            Task { @MainActor [weak self] in self?.changes += 1; self?.watch(store) }
        }
    }
}
