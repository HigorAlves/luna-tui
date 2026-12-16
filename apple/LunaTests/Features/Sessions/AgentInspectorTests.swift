import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The inspector's rows: the shell log and the session's facts.
struct AgentInspectorTests {
    @Test func theShellLogListsCommandsWithTheirExit() {
        let ok = ToolRecord(id: "1", kind: .command, label: "Run · ls", detail: "ls", output: "a\nb", finished: true)
        let bad = ToolRecord(id: "2", kind: .command, label: "Run · false", detail: "false", output: "", isError: true, finished: true)
        let read = ToolRecord(id: "3", kind: .read, label: "Read · x", detail: "/x")
        let rows = ShellLog.rows(from: [ok, read, bad])
        #expect(rows.map(\.command) == ["ls", "false"])
        #expect(rows.map(\.ok) == [true, false])
        #expect(rows[0].lines == 2 && rows[1].lines == 0)
    }

    @Test func sessionFactsReadInOrder() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"), title: "t")
        s.agentSessionId = "abc"; s.chosenModel = "sonnet"; s.model = "claude-sonnet-5-5"; s.mode = "acceptEdits"; s.costUSD = 1.5
        s.models = AgentKind.claudeCode.builtInModels
        let task = AgentTask(id: "claude_abc", name: "luna", color: "#000", state: .working, steps: [], source: .claudeCode,
                             context: ContextUsage(tokens: 40_000, window: 200_000, percent: 20), permissionMode: "acceptEdits")
        let rows = SessionFacts.rows(for: s, task: task)
        #expect(rows.map(\.label) == ["Agent", "Model", "Mode", "Context", "Cost", "Session id", "Folder"])
        #expect(rows[1].value == "Sonnet · claude-sonnet-5-5")
        #expect(rows[2].value == "Accept edits")
        #expect(rows[3].value == "20 %")
        #expect(rows[4].value == "$1.50")
        #expect(rows[5].value == "abc" && rows[6].value == "/w/luna")
        let bare = SessionFacts.rows(for: AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/w")), task: nil)
        #expect(bare[1].value == "Default" && bare[3].value == "—" && bare[4].value == "—" && bare[5].value == "—")
    }

    @Test func theTerminalCommandResumesTheSameSession() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/my repo"), title: "t")
        s.agentSessionId = "abc"
        #expect(SessionFacts.terminalCommand(for: s) == "cd '/w/my repo' && claude --resume abc")
        var c = AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/w"), title: "t")
        c.agentSessionId = "t1"
        #expect(SessionFacts.terminalCommand(for: c) == "cd '/w' && codex resume t1")
        #expect(SessionFacts.terminalCommand(for: AgentSession(id: UUID(), kind: .codex, cwd: URL(fileURLWithPath: "/w"))) == nil)
    }

    @Test func theSessionTabsIdentityAndRunLines() {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"), title: "t")
        s.models = AgentKind.claudeCode.builtInModels; s.chosenModel = "opus"; s.effort = "high"
        #expect(SessionFacts.identity(for: s) == "Opus · High effort · Standard")
        s.effort = "default"; s.chosenModel = nil
        #expect(SessionFacts.identity(for: s) == "Default model · Standard")
        #expect(SessionFacts.shortResume(for: s) == nil)
        s.agentSessionId = "8f2c41d0-5a7e"
        #expect(SessionFacts.shortResume(for: s) == "claude --resume 8f2c…")
        #expect(SessionFacts.saver(TokenSaver.State()) == "Off")
        let two = TokenSaver.State(packs: [.caveman, .leanCode])
        #expect(SessionFacts.saver(two) == "2 packs · about \(TokenSaver.estimate(two.packs, level: two.level))% fewer tokens")
        var tool = ToolRecord(id: "1", kind: .command, label: "Run · ls", detail: "ls")
        let at = Date(timeIntervalSince1970: 36_000)
        tool.startedAt = at
        let messages = [AgentMessage(role: .user, text: "a"), AgentMessage(role: .tool, text: "", tool: tool), AgentMessage(role: .user, text: "b")]
        #expect(SessionFacts.turns(messages) == 2)
        #expect(SessionFacts.started(messages) == "\(at.formatted(date: .omitted, time: .shortened)) · 2 turns")
        #expect(SessionFacts.started([]) == nil)
        #expect(SessionFacts.folder(URL(fileURLWithPath: "/Users/me/dev/luna"), home: "/Users/me") == "~/dev/luna")
        #expect(SessionFacts.folder(URL(fileURLWithPath: "/w/luna"), home: "/Users/me") == "/w/luna")
    }
}
