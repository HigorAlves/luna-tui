import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The session's smaller tools (docs/notch/SESSION-ROADMAP.md): compact.
struct SessionToolsTests {
    @Test func compactWaitsForTheTurnToEnd() {
        #expect(ContextMeter.canCompact(.idle))
        #expect(ContextMeter.canCompact(.failed("x")))
        #expect(!ContextMeter.canCompact(.working))
        #expect(!ContextMeter.canCompact(.approval))
    }

    @Test func applesCompactKeepsTheSummaryAlone() {
        let kept = AppleAgentTransport.compacted("- Fixed the store\n- Tests left")
        #expect(kept.count == 1 && kept[0].role == .assistant)
        #expect(kept[0].text.hasPrefix("Summary of the conversation so far:"))
        #expect(AppleAgentTransport.compacted("  ").isEmpty, "an empty summary keeps the history as it was")
    }

    @Test func codexAndClaudeTakeCompactAsTheirOwn() {
        #expect(CodexFrames.command("/compact", threadId: "t")?.method == "thread/compact/start")
    }
}

/// Dictation puts what was said after the draft.
struct ComposerVoiceTests {
    @Test func wordsFollowTheDraft() {
        #expect(ComposerVoice.appending("fix the test", to: "") == "fix the test")
        #expect(ComposerVoice.appending("and the lint ", to: "fix the test") == "fix the test and the lint")
        #expect(ComposerVoice.appending("x", to: "line\n") == "line\nx")
        #expect(ComposerVoice.appending("  ", to: "keep") == "keep")
    }
}

/// What a rewind does to each file, read off git's diff from the checkpoint to now.
struct SessionCheckpointsTests {
    @Test func aRewindDeletesWhatWasMadeRestoresWhatWentAndRevertsTheRest() {
        let names = "A\tnew.swift\nD\told.swift\nM\tHookServer.swift\n"
        let numbers = "12\t0\tnew.swift\n0\t30\told.swift\n5\t2\tHookServer.swift\n"
        let c = SessionCheckpoints.changes(nameStatus: names, numstat: numbers)
        #expect(c.map(\.action) == [.delete, .restore, .revert])
        #expect(c[0] == SessionCheckpoints.Change(path: "new.swift", action: .delete, added: 0, removed: 12), "taking out what was added since")
        #expect(c[1].added == 30)
        #expect(SessionCheckpoints.summary(c) == "3 files go back · +32 −17")
        #expect(SessionCheckpoints.summary([]) == "No file changed since then")
    }
}

/// Rewind and edit and resend start the agent's conversation over, the same for every engine.
@MainActor
@Suite(.tags(.process))
struct SessionGoingBackTests {
    @Test func aRewindDropsTheTurnAndHandsTheRestOver() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("one", to: id)
        fake.feed.yield(.message("did one")); fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions[0].status == .idle }
        try await store.send("two", to: id)
        let two = try #require(store.sessions[0].messages.last?.id)
        fake.feed.yield(.message("did two")); fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions[0].status == .idle }
        let words = try await store.rewind(id, to: two, files: false)
        #expect(words == "two")
        #expect(store.sessions[0].messages.map(\.text) == ["one", "did one"])
        #expect(store.sessions[0].agentSessionId == nil, "the agent's own conversation starts over")
        #expect(store.sessions[0].handoff?.contains("User: one") == true)
    }

    @Test func aForkFromATurnKeepsItsEndAndCanChangeEngine() async throws {
        let fake = FakeTransport()
        let store = AgentSessionStore(makeTransport: { _, _, _, _, _ in fake })
        let id = try await store.open(kind: .claudeCode, cwd: URL(fileURLWithPath: "/tmp"))
        fake.feed.yield(.started(sessionId: "abc"))
        try await store.send("one", to: id)
        let one = try #require(store.sessions[0].messages.last?.id)
        fake.feed.yield(.message("did one")); fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions[0].status == .idle }
        try await store.send("two", to: id)
        fake.feed.yield(.turnEnded(TurnSummary()))
        await soon { store.sessions[0].status == .idle }
        let fork = try #require(store.fork(id, through: one, on: .codex))
        let f = try #require(store.sessions.first { $0.id == fork })
        #expect(f.kind == .codex && f.title.hasPrefix("Fork on Codex"))
        #expect(f.messages.map(\.text) == ["one", "did one"])
    }
}

/// A subagent's lane: its state and what it ran.
struct SubagentLaneTests {
    @Test func aLaneSaysItsStateToolsAndTime() {
        #expect(SubagentLane.tone(.running) == .working && SubagentLane.tone(.failed) == .alarm)
        #expect(SubagentLane.stateWord(.done) == "Done")
        #expect(SubagentLane.meta(tools: 6, duration: 72) == "6 tools · 1 m 12 s")
        #expect(SubagentLane.meta(tools: 1, duration: nil) == "1 tool")
        #expect(SubagentLane.meta(tools: 0, duration: 9) == "9 s")
    }
}

/// What the agent left running: Claude's background tasks, and Stop's request.
struct SessionProcessTests {
    @Test func aBackgroundShellIsAProcessAndASubagentIsNot() throws {
        let shell = try #require(SessionProcess.from(claude: ["subtype": "task_started", "task_id": "b1", "is_backgrounded": true,
                                                              "description": "npm run dev -- --port 3000"]))
        #expect(shell.process?.title == "npm run dev -- --port 3000")
        #expect(shell.process?.port == 3000)
        #expect(SessionProcess.from(claude: ["subtype": "task_started", "task_id": "a1", "is_backgrounded": true, "subagent_type": "Explore"]) == nil)
        #expect(SessionProcess.from(claude: ["subtype": "task_started", "task_id": "f1", "is_backgrounded": false]) == nil)
        let ended = try #require(SessionProcess.from(claude: ["subtype": "task_notification", "task_id": "b1", "status": "stopped"]))
        #expect(ended.ended == .stopped)
    }

    @Test func portsAreReadFromItsWords() {
        #expect(SessionProcess.port(in: "serving on http://localhost:5173") == 5173)
        #expect(SessionProcess.port(in: "PORT=8080 node server.js") == 8080)
        #expect(SessionProcess.port(in: "tail -f build.log") == nil)
    }

    @Test func stopIsClaudesStopTask() {
        let write = ClaudeFrames.stopTask("b1", id: "r1")
        let request = write.json["request"] as? [String: Any]
        #expect(write.type == "control_request")
        #expect(write.subtype == "stop_task")
        #expect(request?["task_id"] as? String == "b1")
    }

    @Test func theProcessesTabShowsOnlyWithOne() {
        #expect(!InspectorTab.shown(pullRequest: nil).contains(.processes))
        #expect(InspectorTab.shown(pullRequest: nil, processes: 1).contains(.processes))
    }
}

/// Images each engine's own way.
struct SessionImagesTests {
    @Test func claudeGetsBase64BlocksAfterTheWords() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = dir.appendingPathComponent("shot.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: png)
        let write = ClaudeFrames.prompt("look", sessionId: nil, images: [png, dir.appendingPathComponent("notes.txt")])
        let content = (write.json["message"] as? [String: Any])?["content"] as? [[String: Any]]
        #expect(content?.count == 2, "the words, then the one image the API takes")
        #expect(content?.last?["type"] as? String == "image")
        #expect(((content?.last?["source"] as? [String: Any])?["media_type"] as? String) == "image/png")
        #expect((ClaudeFrames.prompt("plain", sessionId: nil).json["message"] as? [String: Any])?["content"] as? String == "plain")
    }

    @Test func codexGetsLocalImagePaths() {
        let p = CodexFrames.turnStart(threadId: "t", text: "look", skill: nil, model: nil, effort: nil, mode: "default",
                                      cwd: URL(fileURLWithPath: "/w"), images: [URL(fileURLWithPath: "/tmp/shot.png")])
        let input = p["input"] as? [[String: Any]]
        #expect(input?.last?["type"] as? String == "localImage" && input?.last?["path"] as? String == "/tmp/shot.png")
    }

    @Test func appleGetsWhatVisionRead() {
        #expect(SessionImages.describedLine(name: "a.png", parts: ["its text reads: \"Build failed\""])
                == "[Image a.png, read on this Mac (Apple's model sees no images): its text reads: \"Build failed\".]")
        #expect(SessionImages.footer([URL(fileURLWithPath: "/tmp/a.png")]).contains("/tmp/a.png"))
        #expect(SessionImages.isImage(URL(fileURLWithPath: "/x/a.JPG")) && !SessionImages.isImage(URL(fileURLWithPath: "/x/a.md")))
    }
}
