import Foundation
import AppKit
import BuddyEngine

/// A session's row in the notch: made, kept current and dropped as its events come, and
/// everything else kept for a session beside its row. Main actor only, like `IslandState.tasks`.
final class SessionTasks: @unchecked Sendable {
    private let commands: ModCommandQueue

    private let island: @MainActor () -> IslandState
    private let git: @MainActor () -> SessionGitContext
    private let reader: ConversationReader

    init(commands: ModCommandQueue, island: @escaping @MainActor () -> IslandState = { .shared },
         git: @escaping @MainActor () -> SessionGitContext = { .shared }, reader: ConversationReader = .shared) {
        self.commands = commands
        self.island = island
        self.git = git
        self.reader = reader
    }

    /// Session ids seen since launch, newest last.
    private var liveSessions: [String] = []

    /// Creates the session's pill if it is new, and keeps its name and cwd
    /// current. Returns the task id to write to.
    @MainActor
    @discardableResult
    func ensureSessionTask(sessionId: String, projectName: String, cwd: String,
                                   terminalBundleId: String = "",
                                   transcriptPath: String = "", kind: AgentKind = .claudeCode) -> String {
        let state = island()
        let id = HookServer.taskId(forSession: sessionId)

        if let idx = state.tasks.firstIndex(where: { $0.id == id }) {
            // A write into an element of `tasks` redraws every reader of
            // `tasks`, changed or not, and a busy session sends several events
            // a second: write only what differs.
            let task = state.tasks[idx]
            if task.name != projectName { state.tasks[idx].name = projectName }
            // The session already in front stays there without a new date; any
            // other needs one, or it would sort behind a session it outlasted.
            let now = Date()
            let leads = !state.tasks.contains { $0.id != id && $0.lastActivity >= task.lastActivity }
            if !leads || now.timeIntervalSince(task.lastActivity) >= HookServer.activityGranularity {
                state.tasks[idx].lastActivity = now
            }
            if !cwd.isEmpty, task.sessionCwd != cwd { state.tasks[idx].sessionCwd = cwd }
            if !terminalBundleId.isEmpty, task.terminalBundleId != terminalBundleId {
                state.tasks[idx].terminalBundleId = terminalBundleId
            }
            if !transcriptPath.isEmpty, task.transcriptPath != transcriptPath {
                state.tasks[idx].transcriptPath = transcriptPath
            }
        } else {
            state.tasks.append(AgentTask(
                id: id,
                name: projectName,
                color: IslandConst.colorForProject(projectName),
                state: .idle,
                steps: [],
                source: .claudeCode,
                sessionCwd: cwd.isEmpty ? nil : cwd,
                terminalBundleId: terminalBundleId.isEmpty ? nil : terminalBundleId,
                lastActivity: Date(),
                transcriptPath: transcriptPath.isEmpty ? nil : transcriptPath,
                agentKind: kind
            ))
            if !liveSessions.contains(sessionId) { liveSessions.append(sessionId) }
            if !HookServer.isTestHost { git().lookup(sessionId: sessionId, cwd: cwd) }
        }

        // Focus follows a new session only when nothing better is in view. A
        // session the user picked, or any session still mid-turn, keeps it —
        // otherwise three busy terminals fight over the island.
        let focusIsLive = state.tasks.contains {
            $0.id == state.focusId && AgentTask.isClaudeSession($0.id)
        }
        if !focusIsLive || (!state.focusIsPinned && state.focusTask?.state.isProcessing != true) {
            if state.focusId == nil || !focusIsLive {
                state.focusId = id
            }
        }
        state.syncMode()
        state.syncView()
        return id
    }

    /// Drops a finished session's row.
    @MainActor
    func endSessionTask(sessionId: String) {
        let state = island()
        let id = HookServer.taskId(forSession: sessionId)
        state.tasks.removeAll { $0.id == id }
        forgetSession(sessionId)

        if state.focusId == id {
            state.focusId = state.claudeSessions.first?.id
        }
        state.syncMode()
        state.syncView()
    }

    /// Everything kept for a session besides its row. One place, for a session
    /// that said goodbye and one swept up: the sweep used to leave the
    /// conversation and the git context behind for good.
    @MainActor
    func forgetSession(_ sessionId: String) {
        liveSessions.removeAll { $0 == sessionId }
        commands.forget(sessionId)
        git().forget(sessionId)
        reader.forget(sessionId: sessionId)
        island().conversations.removeValue(forKey: sessionId)
    }

    /// A turn ended: remember how long it ran. The mod's own figure, when it
    /// sends one after, replaces this.
    @MainActor
    func endTurn(_ taskId: String) {
        updateSession(taskId) { task in
            if let start = task.turnStartedAt { task.lastTurnSeconds = Int(Date().timeIntervalSince(start).rounded()) }
            task.turnStartedAt = nil
        }
    }

    @MainActor
    func updateSession(_ taskId: String, _ change: (inout AgentTask) -> Void) {
        let state = island()
        guard let idx = state.tasks.firstIndex(where: { $0.id == taskId }) else { return }
        // On a copy: a measure that repeats the last one leaves `tasks` alone.
        var task = state.tasks[idx]
        change(&task)
        if task != state.tasks[idx] { state.tasks[idx] = task }
    }

    // MARK: - Badge helpers

    /// Adds a line to the session's steps, keeping the last `maxSteps`: the
    /// session view reads them like a terminal's scrollback.
    @MainActor
    func appendStep(id: String, step: String) {
        updateSession(id) { task in
            task.steps.append(step)
            let overflow = task.steps.count - HookServer.maxSteps
            if overflow > 0 {
                task.steps.removeFirst(overflow)
                task.turnStepStart = task.turnStepStart.map { max(0, $0 - overflow) }
            }
            task.stepIndex = task.steps.count - 1
        }
    }
}
