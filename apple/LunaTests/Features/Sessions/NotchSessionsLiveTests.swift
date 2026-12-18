import Testing
import Observation
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `withObservationTracking`'s `onChange` is `@Sendable`: a flag it can set.
private final class Fired: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// The notch's sessions as the app holds them: which session the view shows
/// (the one picked, never one opened before), where a dropped file goes, and
/// what a reply streaming at 30 Hz redraws — the one view showing it, never
/// the list, the board's facts or another session's view.
@MainActor
@Suite(.serialized, .tags(.ui))
struct NotchSessionsLiveTests {
    private func task(_ sid: String, _ state: BotState = .working) -> AgentTask {
        var t = AgentTask(id: "claude_\(sid)", name: sid, color: "#fff", state: state, steps: ["Edit a.swift"], source: .claudeCode)
        t.lastActivity = Date()
        return t
    }

    /// Runs `body` with the session state it changes put back after.
    private func keeping(_ body: (IslandState) throws -> Void) rethrows {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.openSessionId, state.dismissedDone, state.view, state.sessionAttachment, state.droppedFile)
        defer {
            state.tasks = saved.0; state.focusId = saved.1; state.openSessionId = saved.2; state.dismissedDone = saved.3
            state.setView(saved.4); state.sessionAttachment = saved.5; state.droppedFile = saved.6
        }
        try body(state)
    }

    // MARK: - The right session

    /// Choosing a session (Home's row, the drop's choice) outranks one opened before.
    @Test func choosingASessionPutsAwayTheOneOpenedBefore() {
        keeping { state in
            state.tasks = [task("a"), task("b")]
            state.openSessionId = "claude_a"
            state.setFocus("claude_b")
            #expect(state.openSessionId == nil)
            let list = NotchSessions.list(tasks: state.tasks, runs: [])
            #expect(NotchSessions.current(list, opened: state.openSessionId, focused: state.focusId)?.id == "claude_b")
        }
    }

    /// The drop's "Send to b" sends to b, even with a was opened earlier and
    /// the focus moved to b by itself (as a hook event moves it).
    @Test func aDroppedFileGoesToTheSessionItsChoiceNamed() {
        keeping { state in
            state.tasks = [task("a"), task("b")]
            state.openSessionId = "claude_a"
            state.focusId = "claude_b"
            let file = URL(fileURLWithPath: "/tmp/notes.md")
            state.droppedFile = DroppedFile(url: file, name: "notes.md")
            #expect(state.dropTargetSession?.id == "claude_b")
            FileDropHandler.sendToSession(state: state)
            #expect(state.sessionAttachment == file)
            let list = NotchSessions.list(tasks: state.tasks, runs: [])
            #expect(NotchSessions.current(list, opened: state.openSessionId, focused: state.focusId)?.id == "claude_b")
            #expect(state.view == .session)
        }
    }

    /// A Luna-run Claude session opened from the list: its task takes the
    /// focus, and the view keeps it by the run's own id.
    @Test func openingALunaRunFocusesItsTask() {
        keeping { state in
            state.tasks = [task("a"), task("abc")]
            var s = NotchSession(id: "luna_x", origin: .luna(UUID()), kind: .claudeCode, title: "run", project: "p", state: .working, step: "")
            s.agentSessionId = "abc"
            state.openSession(s)
            #expect(state.focusId == "claude_abc" && state.openSessionId == "luna_x")
        }
    }

    /// A terminal session dismissed: back when its next turn starts.
    @Test func aDismissalEndsWithTheNextTurn() {
        keeping { state in
            var t = task("d", .idle)
            t.turnStepStart = 0
            state.tasks = [t]
            state.dismissedDone = ["claude_d": ""]
            state.tasks[0].lastActivity = Date().addingTimeInterval(60)
            #expect(state.dismissedDone == ["claude_d": ""], "the idle Notification is no new turn")
            state.tasks[0].turnStartedAt = Date()
            #expect(state.dismissedDone.isEmpty)
        }
    }

    // MARK: - What a beat redraws

    private func run(_ title: String, status: AgentStatus) -> AgentSession {
        var s = AgentSession(id: UUID(), kind: .claudeCode, cwd: URL(fileURLWithPath: "/w/luna"), title: title, agentSessionId: title)
        s.status = status
        s.messages = [AgentMessage(role: .user, text: "go"),
                      AgentMessage(role: .tool, text: "Read", tool: ToolRecord(id: "\(title)-t", kind: .read, label: "Read · a.swift", detail: "a.swift"))]
        return s
    }

    @Test func aStreamedReplyRedrawsOnlyTheViewShowingItsSession() {
        let store = AgentSessionStore(archive: nil)
        let savedBoard = NotchSessions.boardSource
        defer { NotchSessions.boardSource = savedBoard }
        nonisolated(unsafe) var boardReads = 0
        NotchSessions.boardSource = { _ in boardReads += 1; return [:] }
        let a = run("a", status: .working), b = run("b", status: .working)
        store.preview(a); store.preview(b)
        let live = NotchSessionsLive(store: store)
        #expect(live.list.filter(\.isLuna).count == 2)
        let reads = boardReads

        let list = Fired(), viewA = Fired(), viewB = Fired()
        withObservationTracking { _ = live.list } onChange: { list.set() }
        withObservationTracking { _ = live.run(a.id).session } onChange: { viewA.set() }
        withObservationTracking { _ = live.run(b.id).session } onChange: { viewB.set() }

        // A beat of a's reply: a piece of text lands, its activity moves.
        var beat = a
        beat.messages.append(AgentMessage(role: .assistant, text: "Reading the hook now"))
        beat.lastActivity = Date().addingTimeInterval(1)
        store.preview(beat)
        live.update()

        #expect(viewA.isSet, "the view showing a draws the new words")
        #expect(!viewB.isSet, "b's view draws nothing")
        #expect(!list.isSet, "the list, its rows and its header draw nothing")
        #expect(boardReads == reads, "the board is not scanned again")
        #expect(live.run(a.id).session == beat)

        // The turn ending is news for the list.
        var done = beat
        done.status = .idle
        done.lastTurn = TurnSummary(costUSD: 0.2)
        store.preview(done)
        live.update()
        #expect(list.isSet)
        #expect(live.list.first { $0.lunaId == a.id }?.finish?.spent == 0.2, "a done row carries its numbers")
    }

    // MARK: - Codex's limits

    /// Every Codex turn says its windows again: a reader redraws only for news.
    @Test func codexsLimitsSaidAgainRedrawNothing() {
        let state = IslandState.shared
        let saved = state.codexRateLimits
        defer { state.codexRateLimits = saved }
        let at = Date()
        let windows = [RateLimitWindow(kind: "test_window", percentUsed: 9, resetsAt: at.addingTimeInterval(3600))]
        state.measuredCodexLimits(windows, at: at)
        let fired = Fired()
        withObservationTracking { _ = state.codexRateLimits; _ = state.limitSamples } onChange: { fired.set() }
        state.measuredCodexLimits(windows, at: at.addingTimeInterval(1))
        #expect(!fired.isSet)
    }
}
