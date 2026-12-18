import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Claude Code events must be accepted from **any** terminal.
///
/// These exist because of a real failure that was invisible from the UI: a
/// `guard isVSCode` in `processEvent` dropped every event from Ghostty, iTerm,
/// Terminal.app and kitty. The hook fired, the relay returned success, and the
/// island never moved — the only evidence was "Ignored PreToolUse from ghostty"
/// in a log file nobody reads.
/// `.serialized` is load-bearing: every test here mutates the `IslandState.shared`
/// singleton and relies on `reset()` having run, so Swift Testing's default
/// parallel execution would let them interleave and clobber each other.
@MainActor
@Suite(.serialized, .tags(.ui))
struct HookRoutingTests {

    private func payload(_ term: String, event: String = "PreToolUse",
                         tool: String = "Read", session: String = "test-session",
                         cwd: String = "/Users/someone/Developer/demo") -> [String: Any] {
        [
            "hook_event_name": event,
            "session_id": session,
            "cwd": cwd,
            "term_program": term,
            "tool_name": tool,
            "tool_input": ["file_path": "/tmp/demo.swift"],
        ]
    }

    private func task(_ sessionId: String = "test-session") -> AgentTask? {
        let id = HookServer.taskId(forSession: sessionId)
        return IslandState.shared.tasks.first { $0.id == id }
    }

    private var claudeTask: AgentTask? { task() }

    /// Clears any session pills left by a previous test.
    private func reset() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
    }

    @Test func eventsFromGhosttyAreAccepted() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty"))
        #expect(claudeTask?.state == .working, "Ghostty events must drive the pill")
    }

    @Test func everyCommonTerminalIsAccepted() {
        for term in ["ghostty", "iTerm.app", "Apple_Terminal", "kitty", "WezTerm", "Alacritty"] {
            reset()
            HookServer.shared.processEvent(name: "PreToolUse", payload: payload(term))
            #expect(claudeTask?.state == .working, "\(term) events were dropped")
        }
    }

    @Test func vsCodeStillWorks() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("vscode"))
        #expect(claudeTask?.state == .working, "the original path must not regress")
    }

    /// Luna.app carries a mod of its own; a session may still run an older
    /// one, and only the mod can say which it is.
    @Test func aSessionRemembersWhichModItRuns() {
        reset()
        var p = payload("ghostty")
        p["mod_version"] = "0.3.0"
        HookServer.shared.processEvent(name: "PreToolUse", payload: p)
        #expect(claudeTask?.modVersion == "0.3.0")
    }

    /// A mod from before 0.3.0 does not say: unknown, not an empty string.
    @Test func aModThatDoesNotSayItsVersionIsUnknown() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty"))
        #expect(claudeTask != nil)
        #expect(claudeTask?.modVersion == nil)
    }

    /// The mod says LunaHello when it finds Luna again after Luna restarted.
    /// The session is back in the notch, and it is not a new one: the sound
    /// and the opening SessionStart brings are for those.
    @Test func helloPutsASessionBackWithoutCallingItNew() {
        reset()
        HookServer.shared.processEvent(name: "LunaHello", payload: payload("ghostty", event: "LunaHello"))
        #expect(claudeTask != nil, "the session is back in the notch")
        #expect(claudeTask?.state == .idle, "and nothing else happened to it")
    }

    /// A terminal that reports nothing at all still has to work — `term_program`
    /// is absent in plenty of environments.
    @Test func anUnidentifiedTerminalIsAccepted() {
        reset()
        var p = payload("")
        p.removeValue(forKey: "term_program")
        HookServer.shared.processEvent(name: "PreToolUse", payload: p)
        #expect(claudeTask?.state == .working)
    }

    @Test func toolUseAppendsAReadableStep() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty"))
        let steps = claudeTask?.steps ?? []
        #expect(!steps.isEmpty, "the ticker must show what Claude Code is doing")
        #expect(steps.last?.contains("demo.swift") == true,
                "step should name the file, got \(steps.last ?? "nil")")
    }

    @Test func aFailedToolIsMarkedInTheTicker() {
        reset()
        HookServer.shared.processEvent(name: "PostToolUseFailure", payload: payload("ghostty", event: "PostToolUseFailure"))
        #expect(claudeTask?.steps.last?.contains("failed") == true)
    }

    // MARK: - Concurrent sessions

    /// Two sessions used to share one `integration_claude` row, so the second
    /// overwrote the first's name, state and ticker and the first vanished.
    @Test func concurrentSessionsGetTheirOwnPills() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse",
            payload: payload("ghostty", session: "sess-a", cwd: "/Users/x/Developer/alpha"))
        HookServer.shared.processEvent(name: "PreToolUse",
            payload: payload("iTerm.app", session: "sess-b", cwd: "/Users/x/Developer/beta"))

        #expect(task("sess-a")?.name == "alpha")
        #expect(task("sess-b")?.name == "beta")
        #expect(task("sess-a")?.id != task("sess-b")?.id)
    }

    @Test func oneSessionsStateDoesNotLeakIntoAnother() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "sess-a"))
        HookServer.shared.processEvent(name: "UserPromptSubmit",
            payload: payload("ghostty", event: "UserPromptSubmit", session: "sess-b"))

        #expect(task("sess-a")?.state == .working)
        #expect(task("sess-b")?.state == .thinking)
    }

    @Test func eachSessionRemembersItsOwnTerminal() {
        reset()
        var a = payload("ghostty", session: "sess-a"); a["bundle_id"] = "com.mitchellh.ghostty"
        var b = payload("iTerm.app", session: "sess-b"); b["bundle_id"] = "com.googlecode.iterm2"
        HookServer.shared.processEvent(name: "PreToolUse", payload: a)
        HookServer.shared.processEvent(name: "PreToolUse", payload: b)

        #expect(task("sess-a")?.terminalBundleId == "com.mitchellh.ghostty")
        #expect(task("sess-b")?.terminalBundleId == "com.googlecode.iterm2")
    }

    @Test func endingASessionRemovesOnlyThatPill() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "sess-a"))
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "sess-b"))
        HookServer.shared.processEvent(name: "SessionEnd",
            payload: payload("ghostty", event: "SessionEnd", session: "sess-a"))

        #expect(task("sess-a") == nil)
        #expect(task("sess-b") != nil, "ending one session must not clear the others")
    }

    /// With nothing running, nothing stands in: Home says so itself.
    @Test func theLastSessionEndingLeavesTheListEmpty() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "solo"))
        HookServer.shared.processEvent(name: "SessionEnd",
            payload: payload("ghostty", event: "SessionEnd", session: "solo"))
        #expect(IslandState.shared.tasks.isEmpty)
        #expect(IslandState.shared.focusId == nil)
    }

    // MARK: - Compaction

    @Test func compactionIsVisibleInTheTicker() {
        reset()
        HookServer.shared.processEvent(name: "PreCompact",
            payload: payload("ghostty", event: "PreCompact"))
        #expect(claudeTask?.state == .thinking)
        #expect(claudeTask?.steps.last?.contains("Compacting") == true)
    }

    @Test func manualCompactionIsLabelledAsSuch() {
        reset()
        var p = payload("ghostty", event: "PreCompact")
        p["trigger"] = "manual"
        HookServer.shared.processEvent(name: "PreCompact", payload: p)
        #expect(claudeTask?.steps.last?.contains("manual") == true)
    }

    // MARK: - Questions and staying in sync with the terminal

    @Test func askUserQuestionSurfacesInTheNotch() {
        reset()
        IslandState.shared.pendingQuestion = nil
        var p = payload("ghostty", tool: "AskUserQuestion")
        p["tool_name"] = "AskUserQuestion"
        p["tool_input"] = ["questions": [[
            "question": "Which database should we use?",
            "header": "Database",
            "options": [["label": "Postgres"], ["label": "SQLite"]],
        ]]]
        HookServer.shared.processEvent(name: "PreToolUse", payload: p)

        #expect(IslandState.shared.pendingQuestion?.question == "Which database should we use?")
        #expect(IslandState.shared.pendingQuestion?.options == ["Postgres", "SQLite"])
        #expect(task()?.state == .question)
    }

    /// There is no back-channel from Claude Code, so the only way the notch
    /// learns a question was answered in the terminal is the next hook event.
    @Test func thePendingQuestionClearsOnTheNextEvent() {
        reset()
        IslandState.shared.pendingQuestion = PendingQuestion(
            sessionId: "test-session", header: "H", question: "Q", options: [])
        HookServer.shared.processEvent(name: "PostToolUse", payload: payload("ghostty"))
        #expect(IslandState.shared.pendingQuestion == nil)
    }

    @Test func anotherSessionsEventLeavesTheQuestionAlone() {
        reset()
        IslandState.shared.pendingQuestion = PendingQuestion(
            sessionId: "sess-a", header: "H", question: "Q", options: [])
        HookServer.shared.processEvent(name: "PostToolUse", payload: payload("ghostty", session: "sess-b"))
        #expect(IslandState.shared.pendingQuestion != nil, "only the asking session may clear it")
    }

    @Test func aStaleApprovalIsClearedWhenTheSessionMovesOn() {
        reset()
        IslandState.shared.pendingApproval = ApprovalInfo(
            sessionId: "test-session", tool: "Bash", command: "rm -rf /tmp/x")
        IslandState.shared.isPinned = true
        HookServer.shared.processEvent(name: "Stop", payload: payload("ghostty", event: "Stop"))
        #expect(IslandState.shared.pendingApproval == nil)
        #expect(IslandState.shared.isPinned == false)
    }

    // MARK: - A turn that pauses, a turn that goes on

    /// Stop while background work runs (agents, shells) is a pause: the work
    /// wakes the session again. No Finished card asking for OK, no "finished".
    @Test func aStopWithBackgroundWorkIsAPauseNotAnEnd() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty"))
        var paused = payload("ghostty", event: "Stop")
        paused["background_tasks"] = 2
        HookServer.shared.processEvent(name: "Stop", payload: paused)
        #expect(claudeTask?.state == .working)
        #expect(claudeTask?.steps.last == "Waiting on 2 background tasks")

        HookServer.shared.processEvent(name: "Stop", payload: payload("ghostty", event: "Stop"))
        #expect(claudeTask?.state == .finished, "the last stop, with nothing left running, is the end")
    }

    /// Finished rests to idle a few seconds later, unless a new turn began in between.
    @Test func finishedRestsOnlyIfNothingStartedSince() {
        #expect(HookServer.restsAfterFinished(.finished))
        #expect(!HookServer.restsAfterFinished(.working))
        #expect(!HookServer.restsAfterFinished(.thinking))
        #expect(!HookServer.restsAfterFinished(.approval))
    }

    /// The card a turn ended with is put away when that session works again:
    /// it no longer says what is true.
    @Test func aFinishedCardGoesWhenItsSessionWorksAgain() {
        reset()
        let state = IslandState.shared
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty"))
        state.focusId = claudeTask?.id
        state.setView(.finished)
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "other"))
        #expect(state.view == .finished, "another session's work leaves it")
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty"))
        #expect(state.view != .finished)
        state.setView(.overview)
    }

    @Test func malformedQuestionPayloadsAreIgnored() {
        #expect(HookServer.parseQuestion(from: [:], sessionId: "s") == nil)
        #expect(HookServer.parseQuestion(from: ["tool_input": ["questions": []]], sessionId: "s") == nil)
        #expect(HookServer.parseQuestion(
            from: ["tool_input": ["questions": [["header": "no question text"]]]], sessionId: "s") == nil)
    }

    @Test func aQuestionWithNoOptionsStillShows() {
        let q = HookServer.parseQuestion(
            from: ["tool_input": ["questions": [["question": "Free form?"]]]], sessionId: "s")
        #expect(q?.question == "Free form?")
        #expect(q?.options.isEmpty == true)
        #expect(q?.header == "Question", "falls back to a generic header")
    }

    // MARK: - Many terminals at once

    @Test func sessionsSortBusyFirstThenMostRecent() {
        reset()
        for (i, sess) in ["old", "recent", "busy"].enumerated() {
            HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: sess))
            if let idx = IslandState.shared.tasks.firstIndex(where: { $0.id == HookServer.taskId(forSession: sess) }) {
                IslandState.shared.tasks[idx].lastActivity = Date().addingTimeInterval(Double(i) * 10 - 100)
                IslandState.shared.tasks[idx].state = sess == "busy" ? .working : .finished
            }
        }
        let order = IslandState.shared.claudeSessions.map(\.id)
        #expect(order.first == HookServer.taskId(forSession: "busy"), "a working session leads")
        #expect(order.dropFirst().first == HookServer.taskId(forSession: "recent"),
                "then the most recently active idle one")
    }

    /// `lastActivity` is not rewritten by every event — each write to `tasks`
    /// redraws its readers — but never at the price of the order.
    @Test func theSessionThatSpokeLastLeadsWithinTheSameSecond() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "first"))
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "second"))
        #expect(IslandState.shared.claudeSessions.first?.id == HookServer.taskId(forSession: "second"))

        HookServer.shared.processEvent(name: "PostToolUse",
            payload: payload("ghostty", event: "PostToolUse", session: "first"))
        #expect(IslandState.shared.claudeSessions.first?.id == HookServer.taskId(forSession: "first"),
                "an event from the session behind must still put it in front")
    }

    /// The stale sweep and the "3m" label read `lastActivity`: it may lag the
    /// session's last event by under a second, never more.
    @Test func anEventMovesLastActivityOnceItIsASecondOld() throws {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "solo"))
        let idx = try #require(IslandState.shared.tasks.firstIndex { $0.id == HookServer.taskId(forSession: "solo") })
        IslandState.shared.tasks[idx].lastActivity = Date().addingTimeInterval(-HookServer.activityGranularity - 0.5)

        HookServer.shared.processEvent(name: "PostToolUse",
            payload: payload("ghostty", event: "PostToolUse", session: "solo"))
        let age = Date().timeIntervalSince(try #require(task("solo")).lastActivity)
        #expect(age < HookServer.activityGranularity)
    }

    /// A terminal closed with Ctrl-C never sends SessionEnd.
    @Test func sessionsIdleTooLongAreSweptUp() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "zombie"))
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "alive"))
        if let idx = IslandState.shared.tasks.firstIndex(where: { $0.id == HookServer.taskId(forSession: "zombie") }) {
            IslandState.shared.tasks[idx].lastActivity = Date().addingTimeInterval(-3600)
        }

        HookServer.pruneStaleSessions()
        #expect(task("zombie") == nil, "a session silent for an hour is gone")
        #expect(task("alive") != nil, "a live session survives the sweep")
    }

    @Test func sweepingTheLastSessionLeavesTheListEmpty() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "solo"))
        if let idx = IslandState.shared.tasks.firstIndex(where: { $0.id == HookServer.taskId(forSession: "solo") }) {
            IslandState.shared.tasks[idx].lastActivity = .distantPast
        }
        HookServer.pruneStaleSessions()
        #expect(IslandState.shared.tasks.isEmpty)
    }

    @Test func aLiveSessionIsNeverSwept() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "fresh"))
        HookServer.pruneStaleSessions()
        #expect(task("fresh") != nil)
    }

    /// Three busy terminals must not yank the island around.
    @Test func aManuallyChosenSessionKeepsFocus() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "mine"))
        IslandState.shared.setFocus(HookServer.taskId(forSession: "mine"))

        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "noisy"))
        #expect(IslandState.shared.focusId == HookServer.taskId(forSession: "mine"),
                "a new session must not steal a deliberate selection")
    }

    @Test func focusMovesOnWhenTheFocusedSessionEnds() {
        reset()
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "a"))
        IslandState.shared.setFocus(HookServer.taskId(forSession: "a"))
        HookServer.shared.processEvent(name: "PreToolUse", payload: payload("ghostty", session: "b"))
        HookServer.shared.processEvent(name: "SessionEnd",
            payload: payload("ghostty", event: "SessionEnd", session: "a"))

        #expect(IslandState.shared.focusId != HookServer.taskId(forSession: "a"))
        #expect(IslandState.shared.focusId == HookServer.taskId(forSession: "b"))
    }

    @Test func manyConcurrentTerminalsAllSurvive() {
        reset()
        let ids = (1...8).map { "term-\($0)" }
        for id in ids {
            HookServer.shared.processEvent(name: "PreToolUse",
                payload: payload("ghostty", session: id, cwd: "/Users/x/Developer/\(id)"))
        }
        #expect(IslandState.shared.claudeSessions.count == 8)
        #expect(Set(IslandState.shared.claudeSessions.map(\.name)).count == 8,
                "each terminal keeps its own project name")
    }

    // MARK: - Answering from the notch

    /// The reply hands the tool call back with the answers merged into its own
    /// input. Getting this shape wrong does not error — the session just hangs
    /// until the hook times out.
    @Test func answerKeepsTheOriginalInputAndAddsTheAnswer() throws {
        let input: [String: Any] = [
            "questions": [["question": "Which database?", "header": "DB"]],
            "someOtherField": "must survive",
        ]
        let reply = ModBridge.questionReply(toolInput: input, answers: ["Which database?": "Postgres"])
        let decision = try #require(reply["decision"] as? [String: Any])
        let updated = try #require(decision["updatedInput"] as? [String: Any])
        let answers = try #require(updated["answers"] as? [String: Any])

        #expect(decision["behavior"] as? String == "allow")
        #expect(answers["Which database?"] as? String == "Postgres")
        #expect(updated["someOtherField"] as? String == "must survive",
                "the rest of the tool input must be echoed back untouched")
        #expect(updated["questions"] != nil)
    }

    @Test func answersMergeWithAnyAlreadyPresent() throws {
        let reply = ModBridge.questionReply(toolInput: ["answers": ["First": "kept"]], answers: ["Second": "added"])
        let updated = (reply["decision"] as! [String: Any])["updatedInput"] as! [String: Any]
        let map = updated["answers"] as! [String: Any]
        #expect(map["First"] as? String == "kept")
        #expect(map["Second"] as? String == "added")
    }

    /// Only a question that arrived over a blocked hook can be answered here;
    /// a PreToolUse sighting is display-only because nothing is waiting.
    @Test func onlyBlockedQuestionsAreMarkedAnswerable() {
        reset()
        IslandState.shared.pendingQuestion = nil
        var p = payload("ghostty", tool: "AskUserQuestion")
        p["tool_name"] = "AskUserQuestion"
        p["tool_input"] = ["questions": [["question": "Pick one", "header": "H",
                                          "options": [["label": "A"], ["label": "B"]]]]]
        HookServer.shared.processEvent(name: "PreToolUse", payload: p)
        #expect(IslandState.shared.pendingQuestion?.answerable == false,
                "PreToolUse does not wait, so this one cannot be answered from the notch")
    }

    /// The mod says hello again after a poll fails, and Luna may have been
    /// there all along. That says nothing of a question on screen: only the
    /// session's own next event means it was answered in the terminal.
    @Test func helloLeavesAQuestionOnScreen() {
        reset()
        IslandState.shared.pendingQuestion = nil
        var p = payload("ghostty", tool: "AskUserQuestion")
        p["tool_input"] = ["questions": [["question": "Pick one", "header": "H",
                                          "options": [["label": "A"], ["label": "B"]]]]]
        HookServer.shared.processEvent(name: "PreToolUse", payload: p)
        HookServer.shared.processEvent(name: "LunaHello", payload: payload("ghostty", event: "LunaHello"))
        #expect(IslandState.shared.pendingQuestion?.question == "Pick one")
        IslandState.shared.pendingQuestion = nil
    }

    @Test func promptSubmissionPutsTheBuddyInThinking() {
        reset()
        var p = payload("ghostty", event: "UserPromptSubmit")
        p["prompt"] = "refactor the calendar card"
        HookServer.shared.processEvent(name: "UserPromptSubmit", payload: p)
        #expect(claudeTask?.state == .thinking)
        #expect(claudeTask?.steps.last?.contains("refactor") == true)
    }
}

/// The session detail view reads `steps` like terminal scrollback.
@MainActor
@Suite(.tags(.ui))
struct SessionScrollbackTests {

    private func event(_ i: Int) -> [String: Any] {
        [
            "hook_event_name": "PreToolUse",
            "session_id": "scrollback",
            "cwd": "/Users/x/Developer/demo",
            "term_program": "ghostty",
            "tool_name": "Read",
            "tool_input": ["file_path": "/tmp/file\(i).swift"],
        ]
    }

    private var task: AgentTask? {
        IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: "scrollback") }
    }

    @Test func scrollbackIsCappedButKeepsTheNewest() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        for i in 1...(HookServer.maxSteps + 25) {
            HookServer.shared.processEvent(name: "PreToolUse", payload: event(i))
        }
        let steps = task?.steps ?? []
        #expect(steps.count == HookServer.maxSteps, "capped at \(HookServer.maxSteps)")
        #expect(steps.last?.contains("file\(HookServer.maxSteps + 25).swift") == true,
                "the newest line survives")
        #expect(steps.first?.contains("file1.swift") != true, "the oldest are dropped")
    }

    @Test func stepIndexPointsAtTheNewestLine() {
        IslandState.shared.tasks.removeAll { $0.id.hasPrefix("claude_") }
        for i in 1...5 { HookServer.shared.processEvent(name: "PreToolUse", payload: event(i)) }
        #expect(task?.stepIndex == (task?.steps.count ?? 0) - 1)
    }
}
