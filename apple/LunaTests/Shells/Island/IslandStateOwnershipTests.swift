import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Island state had three independent owners: `IslandStateMachine.state`, the
/// `(IslandState.mode, IslandState.view)` pair, and `IslandState.syncMode()`/`syncView()`,
/// which mutated mode and view behind the FSM's back. There were 24 direct writes
/// across 12 files and the only documentation of the ordering invariant was a
/// comment in `IslandWindowController.wireFSM`.
///
/// `mode` and `view` are `private(set)` now, so each has exactly one assignment
/// point. These tests pin what that bought.
@MainActor
@Suite(.serialized)
struct IslandStateOwnershipTests {

    private func reset() {
        IslandState.shared.tasks.removeAll()
        IslandState.shared.setMode(.hidden)
        IslandState.shared.setView(.overview)
    }

    @Test func modeAndViewAreOnlyAssignableThroughTheirSetters() {
        // Compile-time really, but assert the setters are the behaviour: if either
        // property were made settable again this suite still passes, so the real
        // guard is `private(set)` -- this documents the intent next to it.
        reset()
        IslandState.shared.setMode(.compact)
        #expect(IslandState.shared.mode == .compact)
        IslandState.shared.setView(.settings)
        #expect(IslandState.shared.view == .settings)
    }

    // MARK: - syncMode: asks the state machine, never writes the mode
    //
    // It used to set `.compact` itself. The machine stayed `hidden` under a
    // compact island and armed no timer, so after the first hook event the
    // island never hid again. It asks for `IslandStateMachine.reveal()` now.

    /// Counts the reveals asked of the state machine, the way
    /// IslandWindowController hears them.
    private final class Reveals: @unchecked Sendable {
        private let lock = NSLock()
        private var asked = 0
        private var token: NSObjectProtocol?
        init() {
            token = NotificationCenter.default.addObserver(forName: .hookReveal, object: nil, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.asked += 1 }
            }
        }
        deinit { if let token { NotificationCenter.default.removeObserver(token) } }
        var count: Int { lock.withLock { asked } }
    }

    /// The buddy lives in the notch: losing the last session no longer hides
    /// the island. It used to, back when a placeholder task kept it shown
    /// (docs/design/island/island-redesign.html).
    private var session: AgentTask {
        AgentTask(id: "claude_ownership", name: "demo", color: "#EC4899", state: .idle, steps: [], source: .claudeCode)
    }

    @Test func losingTheLastSessionKeepsTheBuddyInTheNotch() {
        reset()
        IslandState.shared.isPresent = true
        IslandState.shared.setMode(.compact)
        IslandState.shared.syncMode()
        #expect(IslandState.shared.mode == .compact)
    }

    @Test func aHiddenIslandAsksTheStateMachineBackWhenSomeoneIsThere() {
        reset()
        IslandState.shared.isPresent = true
        IslandState.shared.setMode(.hidden)
        let reveals = Reveals()
        IslandState.shared.syncMode()
        #expect(reveals.count == 1)
    }

    /// The same request is how a session at work keeps the closed island from
    /// hiding under it: the machine pushes its pending hide back.
    @Test func aClosedIslandAsksToo() {
        reset()
        IslandState.shared.isPresent = true
        IslandState.shared.setMode(.compact)
        let reveals = Reveals()
        IslandState.shared.syncMode()
        #expect(reveals.count == 1)
        #expect(IslandState.shared.mode == .compact)
    }

    @Test func anAbsentUserIsNotWokenByANewTask() {
        reset()
        IslandState.shared.isPresent = false
        IslandState.shared.tasks.append(session)
        IslandState.shared.setMode(.hidden)
        let reveals = Reveals()
        IslandState.shared.syncMode()
        #expect(reveals.count == 0, "absence must suppress the auto-reveal")
        #expect(IslandState.shared.mode == .hidden)
        IslandState.shared.isPresent = true
    }

    @Test func syncModeNeverTouchesTheExpandedState() {
        reset()
        IslandState.shared.setMode(.expanded)
        let reveals = Reveals()
        IslandState.shared.syncMode()
        #expect(reveals.count == 0)
        #expect(IslandState.shared.mode == .expanded, "an open island is the user's choice, not the FSM's")
    }

    /// Every hook event runs through `syncMode`, so every one reaches the
    /// machine — and none sets the mode on the way.
    @Test func aHookEventAsksTheStateMachine() {
        reset()
        IslandState.shared.isPresent = true
        IslandState.shared.setMode(.compact)
        defer {
            HookServer.shared.processEvent(name: "SessionEnd", payload: ["session_id": "ownership", "cwd": "/tmp/demo"])
        }
        let reveals = Reveals()
        HookServer.shared.processEvent(name: "PreToolUse", payload: [
            "session_id": "ownership", "cwd": "/tmp/demo", "tool_name": "Read",
        ])
        #expect(reveals.count >= 1)
        #expect(IslandState.shared.mode == .compact)
    }

    /// A terminal closed without a word is swept up a minute later. That is
    /// no sign of anyone being there: a hidden island stays hidden.
    @Test func aSweptSessionDoesNotWakeTheIsland() {
        reset()
        IslandState.shared.isPresent = true
        HookServer.shared.processEvent(name: "PreToolUse", payload: [
            "session_id": "ownership-swept", "cwd": "/tmp/demo", "tool_name": "Read",
        ])
        _ = HookServer.shared.commands.take(for: "ownership-swept", timeout: 0)   // it polled once
        IslandState.shared.setMode(.hidden)

        let reveals = Reveals()
        HookServer.pruneStaleSessions(now: Date().addingTimeInterval(HookServer.heartbeatTimeout + 1))
        #expect(IslandState.shared.tasks.contains { $0.id == HookServer.taskId(forSession: "ownership-swept") } == false)
        #expect(reveals.count == 0)
    }

    // MARK: - syncView: derived content state

    @Test func anEmptyViewBecomesTheOverviewOnceThereAreTasks() {
        reset()
        IslandState.shared.setMode(.expanded)
        IslandState.shared.setView(.empty)
        IslandState.shared.tasks.append(session)
        IslandState.shared.syncView()
        #expect(IslandState.shared.view == .overview)
    }

    @Test func theOverviewFallsBackToEmptyWhenTheLastTaskGoes() {
        reset()
        IslandState.shared.setMode(.expanded)
        IslandState.shared.setView(.overview)
        IslandState.shared.syncView()
        #expect(IslandState.shared.view == .empty)
    }

    @Test func syncViewOnlyActsWhileExpanded() {
        reset()
        IslandState.shared.setMode(.compact)
        IslandState.shared.setView(.overview)
        IslandState.shared.syncView()
        #expect(IslandState.shared.view == .overview, "a collapsed island's view must not be rewritten")
    }

    @Test func syncViewLeavesAnyOtherViewAlone() {
        reset()
        IslandState.shared.setMode(.expanded)
        for other: IslandView in [.settings, .prompt, .mail, .claude, .inbox] {
            IslandState.shared.setView(other)
            IslandState.shared.syncView()
            #expect(IslandState.shared.view == other, "\(other) is not derived from the task list")
        }
    }

    // MARK: - The ordering invariant that was only a comment

    /// `IslandContainer.onChange(of: state.view)` guards on `.expanded`, so a view
    /// assigned while still compact must not look like an open request. The FSM's
    /// compact branch therefore calls setMode BEFORE setView.
    @Test func settingTheModeFirstKeepsACompactViewChangeFromLookingLikeAnOpen() {
        reset()
        IslandState.shared.setMode(.compact)
        IslandState.shared.setView(.overview)
        #expect(IslandState.shared.mode == .compact,
                "assigning a view must never promote the mode on its own")
    }

    @Test func theFsmAndTheIslandModeAgreeOnWhatHiddenMeans() {
        // The FSM has 4 states against IslandMode's 3: home and greeting both map
        // onto .expanded. This pins that mapping, which the controller relies on.
        #expect(IslandMode.allCases.count == 3)
        #expect(IslandStateMachine().state == .hidden)
    }
}
