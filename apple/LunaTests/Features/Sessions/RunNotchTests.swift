import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// A Claude session Luna runs has no hook in it: its stream tells the notch,
/// in the hooks' own words, so the notch has one way to hear a session.
struct RunNotchTests {
    private func session(_ messages: [AgentMessage] = []) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/Users/me/Developer/luna-notch"),
                             agentSessionId: "s1")
        s.messages = messages
        return s
    }

    private func names(_ notes: [RunNotch.Note]) -> [String] { notes.map(\.name) }

    @Test func aTurnStartingIsAPromptAndTheFirstIsTheSessionStarting() {
        var n = RunNotch()
        let s = session([AgentMessage(role: .user, text: "Fix the tests")])
        let first = n.notes(for: .started(sessionId: "s1"), in: s)
        #expect(names(first) == ["SessionStart", "UserPromptSubmit"])
        #expect(first.last?.fields["prompt"] as? String == "Fix the tests")
        #expect(first.last?.fields["session_id"] as? String == "s1")
        #expect(first.last?.fields["cwd"] as? String == "/Users/me/Developer/luna-notch")
        #expect(names(n.notes(for: .started(sessionId: "s1"), in: s)) == ["UserPromptSubmit"], "the next turn's run")
    }

    @Test func theTranscriptIsWhereClaudeCodeKeepsIt() {
        var n = RunNotch()
        let fields = n.notes(for: .started(sessionId: "s1"), in: session()).first?.fields
        #expect(fields?["transcript_path"] as? String
                == NSHomeDirectory() + "/.claude/projects/-Users-me-Developer-luna-notch/s1.jsonl")
    }

    @Test func aToolIsOneStepOnceItsInputIsKnown() {
        var n = RunNotch()
        let s = session()
        #expect(n.notes(for: .toolStarted(ToolRecord(id: "t1", kind: .command, label: "Bash", detail: "")), in: s).isEmpty,
                "no input yet: no step")
        let filled = n.notes(for: .toolUpdated(ToolRecord(id: "t1", kind: .command, label: "Run · npm test", detail: "npm test")), in: s)
        #expect(names(filled) == ["PreToolUse"])
        #expect(filled.first?.fields["tool_name"] as? String == "Bash")
        #expect((filled.first?.fields["tool_input"] as? [String: Any])?["command"] as? String == "npm test")
        #expect(n.notes(for: .toolUpdated(ToolRecord(id: "t1", kind: .command, label: "Run · npm test", detail: "npm test")), in: s).isEmpty)
    }

    @Test func otherToolsKeepTheirOwnName() {
        var n = RunNotch()
        let grep = n.notes(for: .toolStarted(ToolRecord(id: "t2", kind: .other, label: "Grep · TODO", detail: "TODO")), in: session())
        #expect(grep.first?.fields["tool_name"] as? String == "Grep")
        let edit = n.notes(for: .toolStarted(ToolRecord(id: "t3", kind: .edit, label: "Edit · App.swift", detail: "/w/App.swift")), in: session())
        #expect(edit.first?.fields["tool_name"] as? String == "Edit")
        #expect((edit.first?.fields["tool_input"] as? [String: Any])?["file_path"] as? String == "/w/App.swift")
    }

    @Test func theTurnEndingCarriesTheReply() {
        var n = RunNotch()
        let s = session([AgentMessage(role: .user, text: "hi"), AgentMessage(role: .assistant, text: "Done: green.")])
        let end = n.notes(for: .turnEnded(TurnSummary()), in: s)
        #expect(names(end) == ["Stop"])
        #expect(end.first?.fields["last_assistant_message"] as? String == "Done: green.")
        #expect(names(n.notes(for: .failed("boom"), in: s)) == ["StopFailure"])
        #expect(names(n.notes(for: .compacting, in: s)) == ["PreCompact"])
    }

    @Test func closingIsTheSessionEnding() {
        var n = RunNotch()
        #expect(names(n.closed(session())) == ["SessionEnd"])
        var nameless = session()
        nameless.agentSessionId = nil
        #expect(n.closed(nameless).isEmpty, "a session that never started has nothing in the notch")
    }

    @Test func whatTheNotchDoesNotShowSaysNothing() {
        var n = RunNotch()
        for event: AgentEvent in [.textDelta("x"), .messageStarted(id: "m"), .usage(usedTokens: 1, contextWindow: nil),
                                  .catalog(models: [], commands: []), .toolFinished(id: "t", output: "", isError: false)] {
            #expect(n.notes(for: event, in: session()).isEmpty)
        }
    }
}
