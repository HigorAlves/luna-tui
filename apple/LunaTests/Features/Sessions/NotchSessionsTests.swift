import Testing
import LunaCore
import Foundation
import LunaMachine
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// The notch's Sessions (NotchSessions2): one list of terminal and Luna-run
/// sessions, each row's words and chip, ‹ › round the list, the feed with its
/// subagents, a finished turn's numbers, and the limits' forecast.
struct NotchSessionsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func task(_ sid: String, _ state: BotState, ago: TimeInterval = 60) -> AgentTask {
        var t = AgentTask(id: "claude_\(sid)", name: sid, color: "#fff", state: state, steps: ["Edit a.swift"], source: .claudeCode)
        t.lastActivity = now.addingTimeInterval(-ago)
        return t
    }

    private func run(_ kind: AgentKind, sid: String?, status: AgentStatus, ago: TimeInterval = 60) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: kind, cwd: URL(fileURLWithPath: "/w/luna"), title: "run", agentSessionId: sid)
        s.status = status
        s.lastActivity = now.addingTimeInterval(-ago)
        return s
    }

    // MARK: - One list

    /// A Claude session Luna runs is also an `AgentTask` (its stream tells the
    /// notch); it is listed once, as Luna's, and answers to the task's id.
    @Test func aLunaRunClaudeSessionIsListedOnce() {
        let r = run(.claudeCode, sid: "abc", status: .working)
        let list = NotchSessions.list(tasks: [task("abc", .working)], runs: [r], now: now)
        #expect(list.count == 1)
        #expect(list.first?.id == "luna_\(r.id.uuidString)" && list.first?.lunaId == r.id)
        #expect(list.first?.taskId == "claude_abc")
        #expect(NotchSessions.current(list, opened: nil, focused: "claude_abc")?.lunaId == r.id, "the focus names it by its task")
    }

    /// Its task appears a moment after the run starts: the session just
    /// opened keeps its id, and the view does not fall back to another.
    @Test func aLunaRunKeepsOneIdWhenItsTaskAppears() throws {
        let r = run(.claudeCode, sid: "abc", status: .working)
        let other = task("zzz", .working)
        let before = NotchSessions.list(tasks: [other], runs: [r], now: now)
        let opened = try #require(before.first { $0.lunaId == r.id }).id
        let after = NotchSessions.list(tasks: [other, task("abc", .working)], runs: [r], now: now)
        #expect(after.first { $0.lunaId == r.id }?.id == opened)
        #expect(NotchSessions.current(after, opened: opened, focused: "claude_zzz")?.lunaId == r.id)
    }

    /// Codex has no task: listed while it works or waits, or for half an hour
    /// after; a saved chat at rest from yesterday is not.
    @Test func lunaOnlySessionsAreListedWhileTheyMatter() {
        let busy = run(.codex, sid: "t1", status: .working, ago: 7200)
        let recent = run(.codex, sid: "t2", status: .idle, ago: 600)
        let old = run(.codex, sid: "t3", status: .idle, ago: 86400)
        let list = NotchSessions.list(tasks: [], runs: [busy, recent, old], now: now)
        #expect(Set(list.map(\.agentSessionId)) == ["t1", "t2"])
    }

    @Test func waitingFirstThenWorkingThenDone() {
        var done = task("done", .finished, ago: 5)
        done.turnStepStart = 0
        let list = NotchSessions.list(tasks: [done, task("idle", .idle, ago: 1), task("work", .working), task("ask", .approval, ago: 999)],
                                      runs: [], now: now)
        #expect(list.map(\.title) == ["ask", "work", "done", "idle"])
        #expect(NotchSessions.counts(list) == "1 working · 1 waiting · 1 done")
        #expect(NotchSessions.counts([]) == "")
    }

    /// Finished rests to idle on the buddy within seconds; the row stays Done
    /// until the next turn, or until Dismiss — which holds for the turn,
    /// whatever the session says meanwhile (Claude Code's idle Notification,
    /// LunaHello, LunaMeasure all move its activity).
    @Test func doneLastsUntilTheNextTurnOrDismiss() throws {
        var t = task("a", .idle)
        t.turnStepStart = 0
        let shown = NotchSessions.list(tasks: [t], runs: [], now: now)
        #expect(shown.first?.done == true)
        let dismissed = NotchSessions.dismissing(try #require(shown.first), in: [:], listed: shown)
        #expect(NotchSessions.list(tasks: [t], runs: [], dismissed: dismissed, now: now).first?.done == false)
        t.lastActivity = now.addingTimeInterval(60)
        #expect(NotchSessions.list(tasks: [t], runs: [], dismissed: dismissed, now: now).first?.done == false,
                "the idle Notification a minute on is no new turn")
        #expect(NotchSessions.keptDismissals(dismissed, tasks: [t]) == dismissed)
        var next = t
        next.turnStartedAt = now
        #expect(NotchSessions.keptDismissals(dismissed, tasks: [next]).isEmpty, "the next turn starting ends it")
        #expect(NotchSessions.keptDismissals(dismissed, tasks: []).isEmpty, "a session gone takes it along")
        #expect(NotchSessions.list(tasks: [task("new", .idle)], runs: [], now: now).first?.done == false, "no turn yet")
    }

    @Test func aDismissedRunStaysAwayForItsTurnOnly() throws {
        var r = run(.claudeCode, sid: "abc", status: .idle)
        r.lastTurn = TurnSummary(costUSD: 0.1)
        r.messages = [AgentMessage(role: .user, text: "go"), AgentMessage(role: .assistant, text: "Done.")]
        let shown = NotchSessions.list(tasks: [], runs: [r], now: now)
        let s = try #require(shown.first)
        #expect(s.done)
        let dismissed = NotchSessions.dismissing(s, in: ["luna_gone": "x"], listed: shown)
        #expect(dismissed.keys.sorted() == [s.id], "what is no longer listed goes")
        r.lastActivity = now.addingTimeInterval(30)
        #expect(NotchSessions.list(tasks: [], runs: [r], dismissed: dismissed, now: now).first?.done == false,
                "a late event of the same turn keeps it away")
        r.messages += [AgentMessage(role: .user, text: "again"), AgentMessage(role: .assistant, text: "Done again.")]
        #expect(NotchSessions.list(tasks: [], runs: [r], dismissed: dismissed, now: now).first?.done == true, "the next turn is news")
    }

    /// Two sessions at work speak several times a second: their rows keep
    /// their places, or clicks land on the wrong one and ‹ › jumps.
    @Test func rowsOfOneRankKeepTheirPlaces() {
        var a = task("a", .working, ago: 50), b = task("b", .working, ago: 40)
        let first = NotchSessions.list(tasks: [a, b], runs: [], now: now).map(\.id)
        b.lastActivity = now
        a.lastActivity = now.addingTimeInterval(-1)
        #expect(NotchSessions.list(tasks: [a, b], runs: [], now: now).map(\.id) == first)
        a.lastActivity = now
        b.lastActivity = now.addingTimeInterval(-1)
        #expect(NotchSessions.list(tasks: [a, b], runs: [], now: now).map(\.id) == first)
    }

    /// A reply streams into a run 30 times a second; its row holds still:
    /// the turn's clock, not its activity, and its first line once it is whole.
    @Test func aBusyRunsRowHoldsStillWhileItsReplyStreams() {
        var r = run(.claudeCode, sid: "abc", status: .working)
        let began = [r.id: now.addingTimeInterval(-90)]
        let prompt = AgentMessage(role: .user, text: "go")
        let replyId = UUID()
        r.messages = [prompt, AgentMessage(role: .assistant, text: "Hel", id: replyId)]
        let one = NotchSessions.list(tasks: [], runs: [r], began: began, now: now)
        r.messages[1].text = "Hello wor"
        r.lastActivity = now.addingTimeInterval(1)
        let two = NotchSessions.list(tasks: [], runs: [r], began: began, now: now)
        #expect(one == two)
        #expect(one.first?.step == "Replying" && one.first?.turnStartedAt == began[r.id])
        var tooled = r
        tooled.messages.insert(tool("t", .read, "Read · a.swift"), at: 1)
        tooled.messages[1].tool?.startedAt = now.addingTimeInterval(-300)
        #expect(NotchSessions.list(tasks: [], runs: [tooled], began: began, now: now).first?.turnStartedAt == now.addingTimeInterval(-300),
                "a tool started before the run was first seen dates the turn")
        r.messages[1].text = "Hello world.\nMore to come"
        #expect(NotchSessions.list(tasks: [], runs: [r], began: began, now: now).first?.step == "Hello world.")
        r.status = .idle
        r.messages[1].text = "Short"
        #expect(NotchSessions.list(tasks: [], runs: [r], began: began, now: now).first?.step == "Short", "at rest, the whole of it")
    }

    @Test func theArrowsGoRoundTheList() {
        let list = NotchSessions.list(tasks: [task("a", .approval), task("b", .working), task("c", .idle)], runs: [], now: now)
        #expect(NotchSessions.step(from: "claude_a", by: -1, in: list)?.id == "claude_c")
        #expect(NotchSessions.step(from: "claude_c", by: 1, in: list)?.id == "claude_a")
        #expect(NotchSessions.step(from: "claude_a", by: 1, in: list)?.id == "claude_b")
        #expect(NotchSessions.current(list, opened: "gone", focused: "claude_b")?.id == "claude_b")
        #expect(NotchSessions.current(list, opened: "claude_c", focused: "claude_b")?.id == "claude_c")
    }

    // MARK: - A row's chip

    @Test func theChipsReadAsTheBoardWritesThem() {
        #expect(NotchSessions.chipText(.cost(spent: 1.42, limit: 5), short: true) == "$1.42/5")
        #expect(NotchSessions.chipText(.cost(spent: 0.6, limit: 5), short: false) == "$0.60 of $5")
        #expect(NotchSessions.chipText(.clock(stage: "Build", elapsed: 12_000, limit: 14_400), short: true) == "Build 3h20/4h")
        #expect(NotchSessions.chipText(.clock(stage: "Build", elapsed: 12_000, limit: 14_400), short: false)
                == "Build " + NotchClockPill.words(elapsed: 12_000, limit: 14_400))
        #expect(NotchSessions.tone(.clock(stage: "Build", elapsed: 12_000, limit: 14_400)) == .warn)
        #expect(NotchSessions.tone(.cost(spent: 5.2, limit: 5)) == .over)
    }

    /// The spend a session's chip and the Sessions card say is the machine's day budget; with none, none.
    @Test func theDaySpendIsAgainstTheMachinesDayBudget() throws {
        let day = try JSONDecoder().decode(MachineBudget.self, from: Data(#"{"scope":"day","id":"today","limitUsd":20,"spentUsd":3.5,"rev":2}"#.utf8))
        let open = try JSONDecoder().decode(MachineBudget.self, from: Data(#"{"scope":"day","id":"today","limitUsd":null,"spentUsd":3.5,"rev":2}"#.utf8))
        #expect(SessionsSpend.dayLimit(day) == 20)
        #expect(SessionsSpend.dayLimit(open) == nil && SessionsSpend.dayLimit(nil) == nil, "no limit, no \"of $X\"")
        var board = Board()
        var t = BoardTask(number: 1, title: "t", columnId: BoardStage.build.rawValue, order: 0)
        t.runs = [BoardRun(id: UUID(), agentSessionId: "sid", kind: .claudeCode, startedAt: now)]
        board.tasks = [t]
        #expect(NotchSessions.boardFacts(board, day: day, now: now)["sid"]?.spend == .cost(spent: 3.5, limit: 20))
        #expect(NotchSessions.boardFacts(board, day: open, now: now)["sid"]?.spend == nil)
        #expect(NotchSessions.boardFacts(board, now: now)["sid"]?.spend == nil)
    }

    /// A stage clock going amber is what is worth watching; before then, the spend.
    @Test func aClockGoingAmberBeatsTheSpend() {
        var s = NotchSession(id: "x", origin: .terminal, kind: .claudeCode, title: "x", project: "x", state: .working, step: "")
        s.spend = .cost(spent: 1, limit: 5)
        s.clock = .clock(stage: "Build", elapsed: 600, limit: 14_400)
        #expect(s.chip == s.spend)
        s.clock = .clock(stage: "Build", elapsed: 12_000, limit: 14_400)
        #expect(s.chip == s.clock)
    }

    @Test func aDoneRowSaysWhatItDid() {
        #expect(NotchSessions.doneLine(pr: 28, added: 45, removed: 12, last: "x") == "Done · PR #28 · +45 −12")
        #expect(NotchSessions.doneLine(pr: nil, added: 0, removed: 0, last: "Fixed it.") == "Done · Fixed it.")
        #expect(SessionsTab.tag("feat/assistant-codex") == "feat/assist…")
        #expect(SessionsTab.tag("LUNA-47") == "LUNA-47")
    }

    @Test func theBoardsFactsComeFromTheOpenRun() {
        var s = NotchSession(id: "x", origin: .terminal, kind: .claudeCode, title: "Hook state", project: "luna-notch", state: .working, step: "")
        s.ticket = "LUNA-47"
        #expect(NotchSessionHeader.subtitle(s, done: false) == "LUNA-47 · luna-notch")
        s.ticket = nil; s.branch = "fix/hook-state"; s.terminal = "Ghostty"
        #expect(NotchSessionHeader.subtitle(s, done: false) == "luna-notch · fix/hook-state · Ghostty")
        #expect(SessionActivityLine.stage(.init(name: "Implementing", index: 1, total: 5)) == "IMPLEMENTING · 1 of 5")
    }

    // MARK: - The composer

    @Test func theComposerSaysWhatItsKeysDo() {
        #expect(SessionComposerBar.placeholder(luna: true, working: true, attaching: false) == "Queue a follow-up · ⌘↩ steers now · drop a file to attach")
        #expect(SessionComposerBar.placeholder(luna: false, working: true, attaching: false) == "Queue a follow-up · drop a file to attach",
                "a terminal session has no steer: the mod submits once Claude is idle")
        var terminal = NotchSession(id: "claude_a", origin: .terminal, kind: .claudeCode, title: "a", project: "a", state: .working, step: "")
        terminal.agentSessionId = "a"
        #expect(SessionComposerBar.hasChips(terminal), "they send /model and /effort through the mod")
        let apple = NotchSession(id: "luna_x", origin: .luna(UUID()), kind: .apple, title: "a", project: "a", state: .working, step: "")
        #expect(!SessionComposerBar.hasChips(apple))
    }

    // MARK: - The feed

    private func tool(_ id: String, _ kind: ToolRecord.Kind, _ label: String, added: Int = 0, removed: Int = 0, output: String? = nil,
                      error: Bool = false, finished: Bool = true, subagent: SubagentSnapshot? = nil, detail: String = "x") -> AgentMessage {
        let diff = Array(repeating: DiffLine(mark: .added, text: ""), count: added) + Array(repeating: DiffLine(mark: .removed, text: ""), count: removed)
        return AgentMessage(role: .tool, text: label, tool: ToolRecord(id: id, kind: kind, label: label, detail: detail, diff: diff, output: output,
                                                                       isError: error, finished: finished, subagent: subagent))
    }

    @Test func subagentsSitUnderTheCallThatStartedThem() {
        let a = SubagentSnapshot(id: "a", name: "list the menus", status: .done, lastText: "Three menus.\nMore.", tools: 4)
        let messages = [AgentMessage(role: .user, text: "go"),
                        tool("t1", .read, "Read · a.swift"),
                        tool("t2", .other, "Agent · list the menus", subagent: a),
                        tool("t3", .edit, "Edit · b.swift", added: 7, removed: 3),
                        AgentMessage(role: .user, text: "later", waiting: .queued)]
        let lines = SessionFeed.lines(messages, limit: 10)
        #expect(lines.map(\.text) == ["go", "Read · a.swift", "Agent · list the menus", "Three menus.", "Edit · b.swift"],
                "the queued message is the queued line's, not the feed's")
        #expect(lines[3].kind == .subagent(.done, meta: "done, 4 tools"))
        #expect(lines[4].kind == .tool(.done, added: 7, removed: 3, meta: ""))
        #expect(SessionFeed.lines(messages, limit: 2).map(\.text) == ["Three menus.", "Edit · b.swift"], "the newest")
    }

    /// Only what is shown is read: the walk starts at the newest, and an
    /// edit's lines are counted for the lines kept.
    @Test func theFeedReadsOnlyWhatItShows() {
        var messages = [AgentMessage(role: .user, text: "go")]
        for i in 0..<50 { messages.append(tool("e\(i)", .edit, "Edit · f\(i).swift", added: i)) }
        var counted = 0
        let lines = SessionFeed.lines(messages, limit: 3) { t in counted += 1; return Diff.counts(t.diff) }
        #expect(lines.map(\.text) == ["Edit · f47.swift", "Edit · f48.swift", "Edit · f49.swift"])
        #expect(lines.last?.kind == .tool(.done, added: 49, removed: 0, meta: ""))
        #expect(counted == 3)
    }

    @Test func theFirstLineIsTheFirstWithSomethingOnIt() {
        #expect(SessionFeed.firstLine("\n   \n  Fixed it.  \nDetails") == "Fixed it.")
        #expect(SessionFeed.firstLine("  \n ") == "")
        #expect(SessionFeed.hasWholeFirstLine("Fixed it.\n") && !SessionFeed.hasWholeFirstLine("\n\nFixed i"))
    }

    /// A terminal session: what came before this turn, then this turn's
    /// tools, then its final word under them; the lines the notch writes
    /// itself (the Stop's summary, background work) are no tools.
    @Test func aTerminalTurnReadsInOrder() {
        func said(_ id: String, _ role: ConversationMessage.Role, _ text: String) -> ConversationMessage {
            ConversationMessage(id: id, role: role, text: text, timestamp: now)
        }
        let conversation = [said("1", .user, "Earlier"), said("2", .assistant, "Earlier answer"),
                            said("3", .user, "Fix the hook"), said("4", .assistant, "**Fixed** the hook.\nAll green.")]
        let steps = ["Read · HookServer.swift", "Edit · HookServer.swift", "Waiting on 2 background tasks", "Fixed** the hook."]
        let lines = SessionFeed.lines(conversation: conversation, steps: steps, running: false, limit: 10)
        #expect(lines.map(\.text) == ["Earlier", "Earlier answer", "Fix the hook", "Read · HookServer.swift", "Edit · HookServer.swift",
                                      "**Fixed** the hook."])
        #expect(SessionFeed.isBackgroundWait("Waiting on 1 background task") && !SessionFeed.isBackgroundWait("Run · wait"))
    }

    @Test func aFailedCommandSaysItsExit() {
        var m = tool("t", .command, "Run · xcodebuild test", error: true)
        m.tool?.exitCode = 65
        #expect(SessionFeed.lines([m], limit: 3).first?.kind == .tool(.failed, added: 0, removed: 0, meta: "exit 65"))
    }

    /// Four numbers, from what the session reports: tests only when a test command ran.
    @Test func aFinishedTurnsNumbers() {
        let messages = [AgentMessage(role: .user, text: "old"), tool("o", .edit, "Edit · old.swift", added: 99),
                        AgentMessage(role: .user, text: "go"),
                        tool("e1", .edit, "Edit · a.swift", added: 30, removed: 8, detail: "a.swift"),
                        tool("e2", .edit, "Edit · b.swift", added: 15, removed: 4, detail: "b.swift"),
                        tool("e3", .edit, "Edit · a.swift", added: 0, removed: 0, detail: "a.swift"),
                        tool("c", .command, "Run · swift test", output: "✔ Test run with 14 tests in 2 suites passed after 0.4 seconds.", detail: "swift test"),
                        AgentMessage(role: .assistant, text: "Done.\nDetails.")]
        let f = SessionFeed.finish(messages, turn: TurnSummary(costUSD: 0.5, durationMs: 18 * 60_000), cost: 0.92)
        #expect(f.files == 2 && f.added == 45 && f.removed == 12, "this turn's, not the one before")
        #expect(f.testsPassed == 14)
        #expect(f.worked == 18 * 60 && f.spent == 0.92 && f.lastLine == "Done.")
        let noTests = SessionFeed.finish(Array(messages.prefix(4)), turn: nil, cost: nil)
        #expect(noTests.testsPassed == nil && noTests.worked == nil)
        #expect(SessionFeed.worked(18 * 60) == "18 m" && SessionFeed.worked(65 * 60) == "1 h 05 m" && SessionFeed.worked(40) == "40 s")
    }

    @Test(arguments: [("Executed 31 tests, with 0 failures (0 unexpected) in 2.1 seconds", 31),
                      ("Tests:       12 passed, 12 total", 12),
                      ("====== 7 passed in 0.12s ======", 7),
                      ("test result: ok. 9 passed; 0 failed", 9)])
    func testRunnersAreRead(_ output: String, _ n: Int) {
        #expect(SessionFeed.passed(in: output) == n)
    }

    /// "10 passed" is not a pass when 3 failed beside it.
    @Test(arguments: ["====== 3 failed, 10 passed in 0.4s ======", "Tests:       1 failed, 12 passed, 13 total",
                      "Executed 31 tests, with 2 failures (0 unexpected) in 2.1 seconds"])
    func aRunWithFailuresPassedNothing(_ output: String) {
        #expect(SessionFeed.passed(in: output) == nil)
    }

    @Test func onlyATestCommandCounts() {
        #expect(SessionFeed.isTest("xcodebuild -scheme Luna test"))
        #expect(!SessionFeed.isTest("xcodebuild -scheme Luna build"))
        #expect(SessionFeed.isTest("pnpm test --run"))
        #expect(!SessionFeed.isTest("git status"))
        #expect(SessionFeed.passed(in: "all good") == nil)
    }

    // MARK: - The forecast

    private func s(_ minutesAgo: Double, _ p: Int) -> LimitForecast.Sample { .init(at: now.addingTimeInterval(-minutesAgo * 60), percent: p) }

    /// 22 points in the last hour from 62 %: out in about 1 h 44 m, before a reset 3 h away.
    @Test func thePaceRunsItOutBeforeTheReset() throws {
        let reset = now.addingTimeInterval(3 * 3600)
        let p = try #require(LimitForecast.project([s(90, 30), s(60, 40), s(20, 55), s(0, 62)], resetsAt: reset, now: now))
        let out = try #require(p.outAt)
        #expect(abs(out.timeIntervalSince(now) - 38.0 / 22.0 * 3600) < 1, "a line from an hour ago, not from the oldest")
        #expect(p.percentAtReset == 100)
        let words = LimitForecast.warning(p, resetsAt: reset) { $0 == reset ? "16:40" : "15:10" }
        #expect(words == "At this pace: out at 15:10, resets 16:40")
        #expect(LimitForecast.detail(percent: 62, projection: p, resetsAt: reset) { _ in "" } == "62%")
    }

    @Test func aSlowPaceLasts() throws {
        let reset = now.addingTimeInterval(3600)
        let p = try #require(LimitForecast.project([s(60, 16), s(0, 18)], resetsAt: reset, now: now))
        #expect(p.outAt == nil && abs(p.percentAtReset - 20) < 0.01)
        #expect(LimitForecast.warning(p, resetsAt: reset) { _ in "" } == nil)
        #expect(LimitForecast.detail(percent: 18, projection: p, resetsAt: reset) { _ in "" } == "18% · lasts")
    }

    @Test func noPaceSaysTheReset() {
        #expect(LimitForecast.project([s(0, 40)], resetsAt: nil, now: now) == nil, "one measure")
        #expect(LimitForecast.project([s(2, 30), s(0, 40)], resetsAt: nil, now: now) == nil, "too close together")
        #expect(LimitForecast.project([s(60, 40), s(0, 40)], resetsAt: nil, now: now) == nil, "nothing used")
        #expect(LimitForecast.detail(percent: 9, projection: nil, resetsAt: now) { _ in "18:05" } == "9% · resets 18:05")
    }

    /// The line is drawn from now: never a time already past.
    @Test func aForecastIsAboutWhatIsToCome() {
        let samples = [s(90, 30), s(60, 40), s(20, 55), s(0, 62)]
        #expect(LimitForecast.project(samples, resetsAt: now.addingTimeInterval(-60), now: now) == nil, "the window already reset")
        #expect(LimitForecast.project(samples, resetsAt: nil, now: now.addingTimeInterval(2 * 3600)) == nil,
                "the newest measure is two hours old: no pace now")
        #expect(LimitForecast.project([s(60, 20), s(0, 99)], resetsAt: nil, now: now.addingTimeInterval(50 * 60)) == nil,
                "it ran out before now")
    }

    /// A window past its reset is not drawn; only the 5 hours are forecast.
    @Test func theRowsDrawWhatStandsNow() {
        let claude = [RateLimitWindow(kind: "five_hour", percentUsed: 62, resetsAt: now.addingTimeInterval(3 * 3600)),
                      RateLimitWindow(kind: "seven_day", percentUsed: 18, resetsAt: now.addingTimeInterval(4 * 86400))]
        let codex = [RateLimitWindow(kind: "five_hour", percentUsed: 9, resetsAt: now.addingTimeInterval(-600))]
        let rising = [s(60, 40), s(0, 62)]
        let rows = PlanLimitRows.rows(claude: claude, codex: codex, samples: ["claude.five_hour": rising, "claude.seven_day": [s(60, 10), s(0, 18)]],
                                      now: now)
        #expect(rows.map(\.title) == ["Claude · 5 hours", "Claude · week"], "Codex's 5 hours reset ten minutes ago")
        #expect(rows[0].projected == 100 && rows[0].warning != nil)
        #expect(rows[1].projected == nil && rows[1].warning == nil, "an hour's pace says nothing of a week")
    }

    /// A lower percentage is a window that reset: the line starts again.
    @Test func aResetStartsTheLineOver() {
        var kept = LimitForecast.keep([], adding: s(60, 80))
        kept = LimitForecast.keep(kept, adding: s(30, 95))
        kept = LimitForecast.keep(kept, adding: s(0, 4))
        #expect(kept == [s(0, 4)])
        #expect(LimitForecast.keep([s(1, 4)], adding: s(0, 4)) == [s(1, 4)], "the same measure a minute later adds nothing")
        #expect(LimitForecast.keep([s(200, 1)], adding: s(0, 4)) == [s(0, 4)], "older than two hours goes")
    }

    @Test func theLimitRowsAreTheBoards() {
        let claude = [RateLimitWindow(kind: "seven_day", percentUsed: 18, resetsAt: nil),
                      RateLimitWindow(kind: "five_hour", percentUsed: 62, resetsAt: nil),
                      RateLimitWindow(kind: "seven_day_opus", percentUsed: 3, resetsAt: nil)]
        let codex = [RateLimitWindow(kind: "five_hour", percentUsed: 9, resetsAt: nil),
                     RateLimitWindow(kind: "seven_day", percentUsed: 2, resetsAt: nil)]
        let rows = PlanLimitRows.rows(claude: claude, codex: codex, samples: [:], now: now)
        #expect(rows.map(\.title) == ["Claude · 5 hours", "Claude · week", "Codex · 5 hours"])
        #expect(PlanLimitRows.rows(claude: [], codex: codex, samples: [:], now: now).map(\.title) == ["Codex · 5 hours", "Codex · week"])
    }

    // MARK: - A terminal session's composer

    @Test func aTerminalSessionIsMessagedOnlyWhileItsModPolls() {
        #expect(!NotchSessions.listens(lastPoll: nil, now: now), "a mod that never polled")
        #expect(NotchSessions.listens(lastPoll: now.addingTimeInterval(-1), now: now))
        #expect(!NotchSessions.listens(lastPoll: now.addingTimeInterval(-NotchSessions.listening - 1), now: now))
    }

    // MARK: - Codex's limits

    @Test func codexsWindowsAreReadOffItsStream() {
        var stream = CodexStream(threadId: "t")
        let step = stream.receive(.notification(method: "account/rateLimits/updated", params: JSONValue.wrap(["rateLimits": [
            "primary": ["usedPercent": 9.4, "windowDurationMins": 300, "resetsAt": 1_800_010_000],
            "secondary": ["usedPercent": 31, "windowDurationMins": 10080, "resetsAt": 1_800_500_000]]])))
        #expect(step.events == [.accountLimits([
            RateLimitWindow(kind: "five_hour", percentUsed: 9, resetsAt: Date(timeIntervalSince1970: 1_800_010_000)),
            RateLimitWindow(kind: "seven_day", percentUsed: 31, resetsAt: Date(timeIntervalSince1970: 1_800_500_000))])])
        #expect(stream.receive(.notification(method: "account/rateLimits/updated", params: JSONValue.wrap(["rateLimits": [:]]))).events.isEmpty)
    }
}
