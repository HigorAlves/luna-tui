import Testing
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Renders the Sessions tab and the session view in every state to PNGs, for
/// a person to compare with the study (docs/design/island/island-redesign.html,
/// "Sessions" and "One session"; the canvas's NotchSessions and
/// NotchSessions2): the list with a waiting, two working and a done row and
/// the limits' forecast; a Luna-run session running with its subagents and a
/// queued message; a terminal one running; one waiting with the Inbox's card
/// docked; one finished. Everything is handed in; nothing is read or sent.
/// Opt-in: `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/SessionsIslandSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct SessionsIslandSnapshot {
    private func write(_ view: some View, _ name: String) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        NSAppearance.current = NSAppearance(named: .darkAqua)
        let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).lunaEnvironment())
        renderer.scale = 2
        let image = try #require(renderer.nsImage)
        let png = try #require(image.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }?.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("\(name).png"))
    }

    private func island(_ state: IslandState, height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            IslandShape(width: IslandConst.expandedWidth, height: height, cornerRadius: IslandConst.expandedCorner, topRadius: 0).fill(Color.black)
            IslandContentView(state: state).frame(width: IslandConst.expandedWidth, height: height)
                .environment(\.sessionFeedStill, true)
            BotPlacement(state: state, islandW: IslandConst.expandedWidth, islandH: height)
        }
        .frame(width: IslandConst.expandedWidth, height: height, alignment: .topLeading)
        .padding(20)
        .background(LinearGradient(colors: [Color(hex: "#4B4F73"), Color(hex: "#A88FB0")], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private func ago(_ s: TimeInterval) -> Date { Date().addingTimeInterval(-s) }

    private func tool(_ id: String, _ kind: ToolRecord.Kind, _ label: String, _ detail: String, added: Int = 0, removed: Int = 0,
                      output: String? = nil, error: Bool = false, finished: Bool = true, exit: Int? = nil,
                      subagent: SubagentSnapshot? = nil, started: TimeInterval = 120) -> AgentMessage {
        let diff = Array(repeating: DiffLine(mark: .added, text: "+"), count: added) + Array(repeating: DiffLine(mark: .removed, text: "-"), count: removed)
        let r = ToolRecord(id: id, kind: kind, label: label, detail: detail, diff: diff, output: output, isError: error, finished: finished,
                           subagent: subagent, startedAt: ago(started), endedAt: finished ? ago(started - 5) : nil, exitCode: exit)
        return AgentMessage(role: .tool, text: label, tool: r)
    }

    private func run(_ title: String, kind: AgentKind, sid: String, status: AgentStatus, folder: String = "luna-notch") -> AgentSession {
        var s = AgentSession(id: UUID(), kind: kind, cwd: URL(fileURLWithPath: "/Users/me/Developer/\(folder)"), title: title, agentSessionId: sid)
        s.status = status
        s.lastActivity = ago(30)
        return s
    }

    @Test func render() throws {
        let state = IslandState.shared, deck = InboxDeck.shared, store = AgentSessionStore.shared, git = SessionGitContext.shared
        let saved = (state.tasks, state.focusId, state.rateLimits, state.usageDays, state.mode, state.view, state.openSessionId,
                     deck.source, NotchSessions.boardSource, BoardStore.shared.board.settings, state.codexRateLimits)
        var added: [UUID] = []
        defer {
            (state.tasks, state.focusId, state.rateLimits, state.usageDays) = (saved.0, saved.1, saved.2, saved.3)
            state.openSessionId = saved.6
            deck.source = saved.7; deck.preview(InboxVisit())
            NotchSessions.boardSource = saved.8
            BoardStore.shared.setSettings(saved.9)
            state.codexRateLimits = saved.10
            for id in added { store.close(id) }
            for sid in ["hook", "usage", "codex-1"] { git.forget(sid) }
            HookServer.shared.commands.forget("hook")
            NotchSessionsLive.shared.refresh()
            state.setMode(saved.4); state.setView(saved.5)
        }

        // Codex, waiting on an approval: its entry is the Inbox's.
        var codex = run("Codex assistant", kind: .codex, sid: "codex-1", status: .approval)
        codex.messages = [AgentMessage(role: .user, text: "Fix the realpath check in the Usage tracker."),
                          tool("c1", .edit, "Edit · UsageTracker.swift", "Luna/Services/UsageTracker.swift", added: 3, removed: 1),
                          AgentMessage(role: .assistant, text: "Fixed the realpath check. Running the suite to confirm.")]
        codex.model = "gpt-5.5-codex"
        var sources = InboxQueue.Sources(now: Date())
        sources.approvals = [ApprovalInfo(sessionId: "codex-1", tool: "Bash", command: "xcodebuild -project Luna.xcodeproj -scheme Luna test",
                                          since: ago(40), reason: "Run the suite to check the Usage fix.")]
        sources.askers["codex-1"] = InboxQueue.Asker(who: "Codex assistant", project: "luna-notch")
        let fixed = sources
        deck.source = { now in var s = fixed; s.now = now; return s }

        // A terminal session at work on its harness's third phase.
        var hook = AgentTask(id: "claude_hook", name: "Hook state", color: IslandConst.colorForProject("Hook state"), state: .working,
                             stepIndex: 2, steps: ["Read HookServer.swift", "Edit register.js", "Edit HookServer.swift"], source: .claudeCode)
        hook.lastActivity = ago(10)
        hook.turnStartedAt = ago(72)
        hook.turnStepStart = 0
        hook.context = ContextUsage(tokens: 76_000, window: 200_000, percent: 38)
        hook.costUSD = 1.42
        hook.model = "claude-opus-5-5"
        hook.permissionMode = "default"
        hook.terminalBundleId = "com.mitchellh.ghostty"
        git.setContext(.init(repository: "HigorAlves/luna", branch: "fix/hook-state"), forSession: "hook")
        // Its mod polls: the composer shows (a session whose mod doesn't, doesn't).
        _ = HookServer.shared.commands.take(for: "hook", timeout: 0)

        // A Luna-run Claude session with two subagents and a message queued.
        var redesign = run("Session redesign", kind: .claudeCode, sid: "redesign", status: .working)
        let first = SubagentSnapshot(id: "a1", name: "map the chips in the composer", status: .running, activity: "Reading ComposerSelectors.swift", tools: 6)
        let second = SubagentSnapshot(id: "a2", name: "list the menus", status: .done, lastText: "Three menus.", tools: 4)
        let queued = AgentMessage(role: .user, text: "keep the mode menu's Full access apart", waiting: .queued)
        redesign.messages = [AgentMessage(role: .user, text: "Bring the composer's chips onto one ComposerChip."),
                             tool("r1", .read, "Read · AgentComposer.swift", "Luna/Views/Agents/AgentComposer.swift", started: 24),
                             tool("r2", .other, "Agent · map the chips in the composer", "map the chips in the composer", finished: false, subagent: first, started: 20),
                             tool("r3", .other, "Agent · list the menus", "list the menus", subagent: second, started: 18),
                             AgentMessage(role: .assistant, text: "Two subagents are mapping the composer; I'll write the shared chip next."),
                             queued]
        redesign.queue = [queued.id]
        redesign.model = "claude-opus-5-5"
        redesign.effort = "high"
        redesign.costUSD = 0.60
        redesign.contextUsed = 52_000
        redesign.contextWindow = 200_000

        // A Luna-run session done: three files, the suite, a pull request.
        var usage = run("Usage charts", kind: .claudeCode, sid: "usage", status: .idle)
        usage.messages = [AgentMessage(role: .user, text: "Show Codex's tokens beside Claude Code's."),
                          tool("u1", .edit, "Edit · UsageCharts.swift", "Luna/Views/Settings/Usage/UsageCharts.swift", added: 30, removed: 8),
                          tool("u2", .edit, "Edit · UsageInsights.swift", "Luna/Services/UsageInsights.swift", added: 12, removed: 4),
                          tool("u3", .edit, "Edit · UsageTests.swift", "LunaTests/UsageTests.swift", added: 3),
                          tool("u4", .command, "Run · xcodebuild test", "xcodebuild -scheme Luna test -only-testing:LunaTests/UsageTests",
                               output: "✔ Test run with 14 tests in 2 suites passed after 0.412 seconds."),
                          AgentMessage(role: .assistant, text: "Codex's tokens now show beside Claude Code's; the chat's API tokens are a separate line.")]
        usage.lastTurn = TurnSummary(costUSD: 0.92, durationMs: 18 * 60 * 1000)
        usage.costUSD = 0.92
        usage.lastActivity = ago(240)
        usage.linkedPullRequest = URL(string: "https://github.com/HigorAlves/luna/pull/28")
        git.setContext(.init(repository: "HigorAlves/luna", branch: "main"), forSession: "usage")

        for s in [codex, redesign, usage] { store.preview(s); added.append(s.id) }
        state.tasks = [hook]
        NotchSessions.boardSource = { _ in
            ["hook": .init(phase: .init(name: "Implementing", index: 3, total: 5), spend: .cost(spent: 1.42, limit: 5)),
             "redesign": .init(ticket: "LUNA-47", phase: .init(name: "Implementing", index: 1, total: 5),
                               spend: .cost(spent: 0.60, limit: 5), clock: .clock(stage: "Build", elapsed: 12_000, limit: 14_400))]
        }

        // The limits: Claude's 5 hours rising 22 points in the last hour.
        let reset = Date().addingTimeInterval(3 * 3600)
        state.measuredLimits([RateLimitWindow(kind: "five_hour", percentUsed: 40, resetsAt: reset),
                              RateLimitWindow(kind: "seven_day", percentUsed: 18, resetsAt: Date().addingTimeInterval(4 * 86400))], at: ago(3600))
        state.measuredLimits([RateLimitWindow(kind: "five_hour", percentUsed: 62, resetsAt: reset),
                              RateLimitWindow(kind: "seven_day", percentUsed: 18, resetsAt: Date().addingTimeInterval(4 * 86400))])
        state.measuredCodexLimits([RateLimitWindow(kind: "five_hour", percentUsed: 9, resetsAt: Date().addingTimeInterval(4.5 * 3600))])
        state.usageDays = [3.2, 5.1, 0, 4.4, 6.8, 2.2, 0, 7.9, 5.5, 3.3, 8.1, 4.0, 5.9, 8.4].enumerated().map { i, cost in
            let d = Calendar.current.date(byAdding: .day, value: i - 13, to: Date())!
            var day = UsageDay(date: UsageTracker.dayString(from: d), byModel: [:])
            day.costByProject = cost > 0 ? ["luna": cost] : [:]
            return day
        }
        NotchSessionsLive.shared.refresh()
        state.setMode(.expanded)
        state.setView(.claude)
        try write(island(state, height: IslandConst.viewLayouts[.claude]!.height), "sessions-1-list")

        let list = NotchSessionsLive.shared.list
        func open(_ title: String, _ name: String) throws {
            let s = try #require(list.first { $0.title == title })
            state.openSession(s)
            try write(island(state, height: IslandConst.viewLayouts[state.view]!.height), name)
        }
        try open("Session redesign", "sessions-2-running")
        try open("Hook state", "sessions-3-terminal")
        try open("Codex assistant", "sessions-4-waiting")
        try open("Usage charts", "sessions-5-done")

        // The model chip's list, as it opens over the feed.
        let r = try #require(list.first { $0.title == "Session redesign" })
        let pick = SessionPickList(state: state, session: r, run: store.sessions.first { $0.id == r.lunaId }, pick: .model) {}
            .padding(12).background(Color.black)
        try write(pick, "sessions-6-model-list")
        let t = try #require(list.first { $0.title == "Hook state" })
        try write(SessionPickList(state: state, session: t, run: nil, pick: .effort) {}.padding(12).background(Color.black), "sessions-7-terminal-effort")
    }
}
