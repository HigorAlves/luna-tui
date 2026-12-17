import Foundation
import AppKit
import LunaRuntime
import BuddyEngine

/// Where a request the socket framed goes (`route`), and what a session's event does to the
/// notch (`processEvent`): the session's row and state, its buddy, the island's views. Held
/// permission requests are `ApprovalQueue`'s; this only releases them as the events say.
final class EventRouter: @unchecked Sendable {
    typealias HeldReply = HookServer.HeldReply
    typealias HookEvent = HookServer.HookEvent
    typealias SessionFields = HookServer.SessionFields

    private let queue: ApprovalQueue
    private let sessions: SessionTasks
    private let commands: ModCommandQueue
    private let nbLog: @Sendable (String) -> Void
    private let c: HookServer.Collaborators

    init(queue: ApprovalQueue, sessions: SessionTasks, commands: ModCommandQueue,
         log: @escaping @Sendable (String) -> Void,
         collaborators: HookServer.Collaborators = HookServer.Collaborators()) {
        self.c = collaborators
        self.queue = queue
        self.sessions = sessions
        self.commands = commands
        self.nbLog = log
    }

    // MARK: - Routing a request (the socket's connection thread)

    /// Acts on one framed request from the mod; every route answers (or holds) `fd`.
    func route(fd: Int32, request: HTTPRequest) {
        let payload = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        switch ModBridge.route(method: request.method, path: request.path) {
        case .event:
            let name = payload["hook_event_name"] as? String ?? ""
            // With the session tools (Labs), a session that starts hears which it has; else as always.
            if OutsideTools.isOffered, name == "SessionStart" || name == "LunaHello" {
                let peer = UnixSocket.pid(fd).map { OutsideTools.Peer(pid: $0, isClaude: UnixSocket.isClaudeCode(fd)) }
                Task { @MainActor in
                    self.processEvent(name: name, payload: payload)
                    self.sendResponse(fd: fd, status: 200, body: ModBridge.json(c.outside().greet(payload, peer: peer)))
                }
                return
            }
            if OutsideTools.isOffered, name == "SessionEnd" {
                let pid = UnixSocket.pid(fd), ended = payload["session_id"] as? String ?? ""
                Task { @MainActor in c.outside().end(ended, pid: pid) }
            }
            Task { @MainActor in self.processEvent(name: name, payload: payload) }
            sendResponse(fd: fd, status: 200, body: "{}")

        case .permission:
            // Held: the reply goes out when the user clicks, or as no decision.
            Task { @MainActor in queue.processPermissionRequest(reply: HeldReply(fd: fd), payload: payload) }

        case .cancelPermission:
            let id = payload["luna_request"] as? String ?? ""
            Task { @MainActor in queue.cancelHeld(lunaRequest: id) }
            sendResponse(fd: fd, status: 200, body: "{}")

        case .commands(let sessionId):
            let taken = commands.take(for: sessionId, timeout: HookServer.pollTimeout)
            let body = (try? JSONEncoder().encode(taken)).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
            sendResponse(fd: fd, status: 200, body: body)
            // Nothing else wakes the sweep when the last session dies silently.
            DispatchQueue.main.asyncAfter(deadline: .now() + HookServer.heartbeatTimeout + 1) {
                HookServer.pruneStaleSessions()
            }

        case .task(let id, let action):
            let token = request.headers["x-luna-token"] ?? ""
            Task { @MainActor in
                let (status, body) = HookServer.answerTask(id: id, action: action, token: token, payload: payload)
                self.sendResponse(fd: fd, status: status, body: body)
            }

        case .tool(let name):
            guard OutsideTools.isOffered else { return sendResponse(fd: fd, status: 404, body: "{}") }
            let session = request.headers["x-luna-session"] ?? "", capability = request.headers["x-luna-capability"] ?? ""
            let json = String(decoding: request.body, as: UTF8.self), pid = UnixSocket.pid(fd)
            Task { @MainActor in
                let (status, body) = await c.outside().call(name, session: session, capability: capability, pid: pid, json: json)
                self.sendResponse(fd: fd, status: status, body: body)
            }

        case .notFound:
            sendResponse(fd: fd, status: 404, body: "{}")
        }
    }

    private func sendResponse(fd: Int32, status: Int, body: String) {
        HookSocket.respond(fd: fd, status: status, body: body)
    }

    /// Internal rather than private so the terminal-agnostic routing can be
    /// driven directly from tests.
    @MainActor
    func processEvent(name: String, payload: [String: Any]) {
        // The mod forwards only the fields read here (`READS` and `toolInput`
        // in tools/plugins/luna/hooks/register.js), so one it does not forward
        // arrives empty. A new read needs its field added there, and
        // plugin.json's version bumped.
        let state = c.state()
        // Every terminal is accepted. This used to be gated on VS Code, which
        // silently dropped every event from Ghostty, iTerm, Terminal.app and
        // kitty — the hook fired and the island simply never moved.
        // Codex's hooks with Session tools off: as if never sent.
        guard CodexHooks.heard(payload, flag: c.flags().isOn(.sessionsPro)) else { return }
        let session = SessionFields(payload)
        let sessionId = session.sessionId, projectName = session.projectName, cwd = session.cwd
        let tool = payload["tool_name"] as? String

        HookServer.pruneStaleSessions()

        // A held request blocks the session's main loop, so only the turn
        // ending (an interrupt), a new prompt or the session closing means it
        // is gone. Tool events from the same session are its subagents'.
        if ["Stop", "StopFailure", "UserPromptSubmit", "SessionEnd", "Interrupt"].contains(name) {
            queue.releaseHeld(for: sessionId)
        }
        // A question seen only through PreToolUse holds nothing; the next event
        // is how the notch learns it was answered in the terminal. Not a
        // Notification: Claude Code sends one a few seconds into the wait.
        // Nor the mod's hello, which only says the session is still there.
        if let shown = state.pendingQuestion, !shown.answerable, shown.sessionId == sessionId,
           name != "Notification", name != "LunaHello",
           !(name == "PreToolUse" && tool == "AskUserQuestion") {
            state.pendingQuestion = nil
        }
        if ["PostToolUse", "Stop", "StopFailure", "SessionEnd"].contains(name),
           !queue.hasApprovals, state.pendingApproval?.sessionId == sessionId {
            state.pendingApproval = nil
            state.isPinned = false
        }

        // Per-session pill. `upsertTask` used to rename one shared row.
        let transcript = session.transcript
        let taskId = sessions.ensureSessionTask(sessionId: sessionId, projectName: projectName,
                                       cwd: cwd, terminalBundleId: session.bundleId,
                                       transcriptPath: transcript, kind: session.kind)
        if let idx = state.tasks.firstIndex(where: { $0.id == taskId }) {
            if let mode = payload["permission_mode"] as? String, state.tasks[idx].permissionMode != mode {
                state.tasks[idx].permissionMode = mode
            }
            if let mod = payload["mod_version"] as? String, state.tasks[idx].modVersion != mod {
                state.tasks[idx].modVersion = mod
            }
        }
        // Pull in whatever was said since the last event.
        if !transcript.isEmpty {
            c.conversations().refresh(sessionId: sessionId, transcriptPath: transcript)
        }
        let focused = state.focusId == taskId
        // The card this session's turn ended with no longer says what is true
        // once it works again: put away, not left for an OK.
        let worksAgain = ["UserPromptSubmit", "PreToolUse", "PostToolUse", "PostToolUseFailure"].contains(name)
        if focused, [.finished, .error].contains(state.view), worksAgain {
            state.setView(state.tasks.isEmpty ? .empty : .overview)
        }
        // Its done view, open on it, goes back to the session at work.
        if worksAgain, state.view == .sessionDone, HookServer.viewedSession(state) == sessionId { state.setView(.session) }

        switch HookEvent(rawValue: name) {

        case .sessionStart:
            nbLog("SessionStart \(projectName) from \(session.terminal) (\(sessionId.prefix(8)))")
            c.sound().play("work")
            if state.isPresent { surface(.overview) }

        case .userPromptSubmit:
            let prompt = payload["prompt"] as? String
            c.scenes().turnStarted(session: sessionId, prompt: prompt)
            sessions.updateSession(taskId) { $0.notice = nil; $0.turnStartedAt = Date() }
            state.updateTask(id: taskId, state: .thinking)
            if let prompt, !prompt.isEmpty { sessions.appendStep(id: taskId, step: String(prompt.prefix(60))) }
            // The turn's own steps start after its prompt.
            sessions.updateSession(taskId) { $0.turnStepStart = $0.steps.count }
            if state.isPresent { surface(.overview) }

        case .preToolUse where tool == "AskUserQuestion":
            // Claude Code is asking something. Show it in the notch so the
            // question is visible without switching to the terminal; the
            // answer is still given there, and the next event clears this.
            state.updateTask(id: taskId, state: .question)
            if let q = HookServer.parseQuestion(from: payload, sessionId: sessionId) {
                // A question someone can actually answer keeps the screen.
                if !queue.hasQuestions { state.pendingQuestion = q }
                sessions.appendStep(id: taskId, step: q.question)
            }
            c.sound().play("question")
            if state.isPresent { surface(.overview) }

        case .preToolUse:
            state.updateTask(id: taskId, state: .working)
            let step = HookServer.stepLabel(tool: tool ?? "Tool", input: payload["tool_input"] as? [String: Any] ?? [:])
            sessions.appendStep(id: taskId, step: step)
            nbLog("PreToolUse \(step)")

        case .postToolUse:
            state.updateTask(id: taskId, state: .working)

        case .postToolUseFailure:
            state.updateTask(id: taskId, state: .working)
            sessions.appendStep(id: taskId, step: "⚠ failed")

        case .notification:
            // Claude Code says so when it waits on a rate limit, or on the user.
            let message = payload["message"] as? String ?? ""
            if HookServer.saysRateLimited(message) {
                state.updateTask(id: taskId, state: .ratelimit)
                c.sound().play("rate")
            } else if message.hasSuffix("?") {
                state.updateTask(id: taskId, state: .question)
                sessions.appendStep(id: taskId, step: message)
            }

        case .stop where (payload["background_tasks"] as? Int ?? 0) > 0:
            // Background work (agents, shells) still runs and wakes the
            // session again: a pause, not an end. Nothing to press OK on.
            let running = payload["background_tasks"] as? Int ?? 0
            state.updateTask(id: taskId, state: .working)
            sessions.appendStep(id: taskId, step: "Waiting on \(running) background task\(running == 1 ? "" : "s")")

        case .stop:
            state.updateTask(id: taskId, state: .finished)
            sessions.endTurn(taskId)
            state.lastFinished = .init(name: projectName, at: Date())
            state.digest.note(.finished(projectName))
            // Cleared again at once if the island opens to show it.
            state.noteFinished()
            // The turn may have switched branches or opened the PR.
            if !HookServer.isTestHost { c.gitContext().lookup(sessionId: sessionId, cwd: cwd) }
            let reply = payload["last_assistant_message"] as? String ?? payload["message"] as? String ?? ""
            if let summary = HookServer.summaryLine(reply) {
                sessions.appendStep(id: taskId, step: summary)
            }
            c.sound().play("finish")
            // The transcript just gained this turn's usage record.
            c.usage().scanNow()
            let terminal = state.tasks.first { $0.id == taskId }?.terminalBundleId
            // A long turn: the buddy comes out to say it. Otherwise the
            // focused session opens Finished; any other leaves the closed
            // island's Done for when the island is next opened.
            let scene = c.scenes().turnFinished(session: sessionId, terminal: terminal)
            if HookServer.viewedSession(state) == sessionId, state.view == .session {
                // The session open in the notch: its own done view, in place.
                state.setView(.sessionDone)
            } else if !scene, focused {
                surface(.finished)
            }
            // Finished shows on the buddy for a few seconds, then it rests —
            // unless a new turn began in between.
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(5.2))
                guard let current = state.tasks.first(where: { $0.id == taskId })?.state,
                      HookServer.restsAfterFinished(current) else { return }
                state.updateTask(id: taskId, state: .idle)
            }

        case .stopFailure:
            state.updateTask(id: taskId, state: .error)
            sessions.endTurn(taskId)
            c.sound().play("error")
            if focused { surface(.error) }

        case .sessionEnd:
            state.updateTask(id: taskId, state: .idle)
            sessions.endSessionTask(sessionId: sessionId)

        case .interrupt:
            state.updateTask(id: taskId, state: .idle)
            sessions.endTurn(taskId)

        case .preCompact:
            // A long session is folding its context down. It can take a while
            // and the transcript is rewritten underneath, so say so rather than
            // leaving the buddy looking idle.
            state.updateTask(id: taskId, state: .thinking)
            let trigger = (payload["trigger"] as? String ?? "").lowercased()
            sessions.appendStep(id: taskId, step: trigger == "manual" ? "Compacting context (manual)" : "Compacting context")
            nbLog("PreCompact \(projectName)")

        // MARK: Pushed by the luna mod only

        case .lunaHello:
            // The mod found Luna again after Luna went away. The session is back
            // in `tasks` by now, and it is not a new one: no sound, no opening.
            break

        case .lunaMeasure:
            if let context = ModBridge.context(from: payload) {
                sessions.updateSession(taskId) { $0.context = context }
            }
            if let cost = (payload["cost"] as? [String: Any])?["usd"] as? Double {
                sessions.updateSession(taskId) { $0.costUSD = cost }
            }
            if let limits = ModBridge.rateLimits(from: payload) {
                state.measuredLimits(limits)
                if limits.contains(where: { $0.percentUsed >= 100 }) {
                    state.updateTask(id: taskId, state: .ratelimit)
                }
            }

        case .lunaTurn:
            let usage = payload["usage"] as? [String: Any] ?? [:]
            sessions.updateSession(taskId) { task in
                if let model = usage["model"] as? String { task.model = model }
                if let ms = ModBridge.int(payload["durationMs"]) { task.lastTurnSeconds = ms / 1000 }
            }

        case .lunaNotify:
            // Claude chose to tell the user something — the closest thing to a
            // tap on the shoulder, so it gets the finished alert's treatment.
            let message = (payload["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !message.isEmpty else { break }
            sessions.updateSession(taskId) { $0.notice = message }
            sessions.appendStep(id: taskId, step: message)
            c.sound().play("finish")
            state.noteFinished()
            if focused { surface(.finished) }

        case .lunaAction:
            switch ModBridge.action(from: payload) {
            case .focusStart: c.pomodoro().startFocus()
            case .focusStop:  c.pomodoro().stop()
            case .show:
                state.focusId = taskId
                state.openSessionId = taskId
                state.setView(.session)
                NotificationCenter.default.post(name: .hookExpand, object: IslandView.session)
            case nil: break
            }

        case .subagentStart:
            sessions.appendStep(id: taskId, step: "+ subagent")

        case .subagentStop:
            sessions.appendStep(id: taskId, step: "• subagent done")

        case nil:
            break
        }
    }

    // MARK: - Surfacing

    /// Brings `view` to the user as far as it deserves. An alert — approval,
    /// finished, error, dizzy — opens the island on itself, or takes it over
    /// if it is open. Anything else only lets a hidden island peek out, and
    /// leaves an open one where the user has it.
    @MainActor
    private func surface(_ view: IslandView) {
        let alert = [.inbox, .finished, .error, .confused].contains(view)
        switch (c.state().mode, alert) {
        case (.expanded, true): c.state().setView(view)
        case (_, true): NotificationCenter.default.post(name: .hookExpand, object: view)
        case (.hidden, false): NotificationCenter.default.post(name: .hookReveal, object: nil)
        default: break
        }
    }
}
