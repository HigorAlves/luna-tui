import Testing
import Observation
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// `withObservationTracking`'s `onChange` is a `@Sendable` closure, so it cannot
/// mutate a captured `var`. This is the smallest thing that can carry a flag out.
private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    func set() { lock.lock(); value = true; lock.unlock() }
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
}

/// The point of moving `IslandState` off `ObservableObject`.
///
/// With 46 `@Published` properties on one `ObservableObject`, *any* write
/// invalidated *every* observing view — so an integration poll rebuilt the
/// `TimelineView` wrapping the buddy. `@Observable` tracks per-field, so a reader of
/// `mode` is untouched by a write to `vercelDeployments`.
///
/// These tests assert that scoping directly, via `withObservationTracking`.
@MainActor
@Suite(.serialized, .tags(.ui))
struct ObservationScopeTests {

    @Test func anIntegrationPollDoesNotInvalidateIslandStateReaders() async {
        let state = IslandState.shared
        let islandStateInvalidated = Flag()

        withObservationTracking {
            _ = state.mode          // what BotCanvasView reads
        } onChange: {
            islandStateInvalidated.set()
        }

        state.vercelDeployments = []   // what a Vercel poll writes
        state.githubError = nil

        // onChange fires synchronously before the setter returns when tracked.
        #expect(islandStateInvalidated.isSet == false,
                "an integration payload write must not invalidate a reader of mode")
    }

    @Test func aWriteToATrackedPropertyDoesInvalidate() async {
        let state = IslandState.shared
        let before = state.mode
        let invalidated = Flag()

        withObservationTracking {
            _ = state.mode
        } onChange: {
            invalidated.set()
        }

        state.setMode(before == .hidden ? .compact : .hidden)
        #expect(invalidated.isSet == true, "tracking must still fire for the property actually read")

        state.setMode(before)
    }

    @Test func readingOneIntegrationDoesNotTrackAnother() async {
        let state = IslandState.shared
        let invalidated = Flag()

        withObservationTracking {
            _ = state.vercelDeployments
        } onChange: {
            invalidated.set()
        }

        state.githubError = nil
        #expect(invalidated.isSet == false, "per-field tracking, not whole-object")
    }

    /// The fields that had to be hand-excluded from `@Published` because they are
    /// written 60x/s can now be observable without flooding anything, since only
    /// actual readers are invalidated.
    @Test func highChurnFieldsAreNotReadByIslandStateObservers() async {
        let state = IslandState.shared
        let invalidated = Flag()

        withObservationTracking {
            _ = state.mode
        } onChange: {
            invalidated.set()
        }

        state.mousePosition = .init(x: 1, y: 1)   // written every frame
        state.lastMouseMove = .now
        #expect(invalidated.isSet == false)
    }

    // MARK: - Hook events

    private func postToolUse(_ session: String) {
        HookServer.shared.processEvent(name: "PostToolUse", payload: [
            "hook_event_name": "PostToolUse", "session_id": session, "cwd": "/tmp/demo",
        ])
    }

    /// An in-place write to an element of `tasks` notifies whether or not the
    /// value changed, and a dozen views read `tasks`. A busy session sends
    /// several events a second: one that changes nothing must write nothing.
    @Test func aRepeatedHookEventDoesNotInvalidateTasksReaders() {
        let state = IslandState.shared
        state.tasks.removeAll { $0.id.hasPrefix("claude_") }
        defer { state.tasks.removeAll { $0.id.hasPrefix("claude_") } }
        postToolUse("quiet")

        let invalidated = Flag()
        withObservationTracking {
            _ = state.tasks
        } onChange: {
            invalidated.set()
        }

        postToolUse("quiet")
        #expect(invalidated.isSet == false,
                "the same event again within a second must not invalidate readers of tasks")
    }

    /// The other half: an event that does change the session is still seen.
    @Test func aHookEventThatChangesTheSessionDoesInvalidate() {
        let state = IslandState.shared
        state.tasks.removeAll { $0.id.hasPrefix("claude_") }
        defer { state.tasks.removeAll { $0.id.hasPrefix("claude_") } }
        postToolUse("quiet")

        let invalidated = Flag()
        withObservationTracking {
            _ = state.tasks
        } onChange: {
            invalidated.set()
        }

        HookServer.shared.processEvent(name: "PreCompact", payload: [
            "hook_event_name": "PreCompact", "session_id": "quiet", "cwd": "/tmp/demo",
        ])
        #expect(invalidated.isSet == true)
    }

    // MARK: - effectiveState

    private func session(_ id: String, _ botState: BotState) -> AgentTask {
        AgentTask(id: id, name: id, color: "#FFFFFF", state: botState, steps: [], source: .claudeCode)
    }

    /// The buddy's canvas reads `effectiveState` in its body. Computed from
    /// `tasks`, it rebuilt the buddy on every hook event, closed island included.
    @Test func aSessionsHeartbeatDoesNotInvalidateEffectiveStateReaders() {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.stateOverride)
        defer { (state.tasks, state.focusId, state.stateOverride) = saved }
        state.stateOverride = nil
        state.tasks = [session("claude_observed", .working)]
        state.focusId = "claude_observed"

        let invalidated = Flag()
        withObservationTracking {
            _ = state.effectiveState
        } onChange: {
            invalidated.set()
        }

        state.tasks[0].lastActivity = .now
        state.tasks[0].steps.append("Read · demo.swift")
        #expect(invalidated.isSet == false,
                "a write to tasks that leaves the buddy's state alone must not invalidate its readers")
    }

    @Test func aNewStateDoesInvalidateEffectiveStateReaders() {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.stateOverride)
        defer { (state.tasks, state.focusId, state.stateOverride) = saved }
        state.stateOverride = nil
        state.tasks = [session("claude_observed", .working)]
        state.focusId = "claude_observed"

        let invalidated = Flag()
        withObservationTracking {
            _ = state.effectiveState
        } onChange: {
            invalidated.set()
        }

        state.tasks[0].state = .finished
        #expect(invalidated.isSet == true)
        #expect(state.effectiveState == .finished)
    }

    /// Stored now, so it has to be kept equal to what it used to compute:
    /// the override, else the focused session's state, else the first
    /// session's, else idle — after a write to any of its inputs.
    @Test(arguments: BotState.allCases)
    func effectiveStateFollowsItsInputs(_ botState: BotState) {
        let state = IslandState.shared
        let saved = (state.tasks, state.focusId, state.stateOverride)
        defer { (state.tasks, state.focusId, state.stateOverride) = saved }
        func derived() -> BotState { state.stateOverride ?? state.focusTask?.state ?? .idle }

        state.stateOverride = nil
        state.focusId = nil
        state.tasks = []
        #expect(state.effectiveState == .idle)

        state.tasks = [session("claude_a", botState), session("claude_b", .sleeping)]
        #expect(state.effectiveState == botState, "no focus: the first session's state")
        #expect(state.effectiveState == derived())

        state.focusId = "claude_b"
        #expect(state.effectiveState == .sleeping, "the focused session's state")
        #expect(state.effectiveState == derived())

        state.tasks[1].state = botState
        #expect(state.effectiveState == botState, "an in-place write to the focused session")
        state.updateTask(id: "claude_b", state: .dizzy)
        #expect(state.effectiveState == .dizzy)
        #expect(state.effectiveState == derived())

        state.stateOverride = botState
        #expect(state.effectiveState == botState, "the override wins")
        #expect(state.effectiveState == derived())
        state.stateOverride = nil
        #expect(state.effectiveState == .dizzy)

        state.focusId = "claude_gone"
        #expect(state.effectiveState == botState, "a focus that matches nothing falls to the first session")
        #expect(state.effectiveState == derived())

        state.removeTask(id: "claude_a")
        #expect(state.effectiveState == .dizzy)
        state.tasks.removeAll()
        #expect(state.effectiveState == .idle)
        #expect(state.effectiveState == derived())
    }
}
