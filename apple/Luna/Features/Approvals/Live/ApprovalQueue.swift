import Foundation
import AppKit
import BuddyEngine

/// The permission requests and questions Claude Code (or a Luna-run session) is waiting
/// on: held oldest first, answered by a click through `decide` / `answerQuestion`, released
/// by the session's own events, the mod's cancel or the timeout, and shown on the island
/// (`surfaceHeld`, `inboxArrival`). One queue, one decision path: `HookServer` is its facade.
final class ApprovalQueue: @unchecked Sendable {
    typealias Reply = HookServer.Reply
    typealias HeldReply = HookServer.HeldReply
    typealias HeldRequests = HookServer.HeldRequests
    typealias Decision = HookServer.Decision
    typealias InboxArrival = HookServer.InboxArrival
    typealias SessionFields = HookServer.SessionFields

    private let sessions: SessionTasks
    private let respond: @Sendable (_ fd: Int32, _ status: Int, _ body: String) -> Void
    private let nbLog: @Sendable (String) -> Void
    private let c: HookServer.Collaborators

    init(sessions: SessionTasks,
         respond: @escaping @Sendable (Int32, Int, String) -> Void,
         log: @escaping @Sendable (String) -> Void,
         collaborators: HookServer.Collaborators = HookServer.Collaborators()) {
        self.c = collaborators
        self.autopilot = { @MainActor in collaborators.sessions().pilot(forAgentSession: $0) }
        self.sessions = sessions
        self.respond = respond
        self.nbLog = log
    }

    /// A Luna-run session's autopilot (Labs: Session tools), by the agent's
    /// session id: within its scope it answers through `decide` and
    /// `answerQuestion` here, the one path; nil asks as always.
    var autopilot: @MainActor (String) -> Autopilot.Pilot?

    /// Whether a request is held (the events that release one read it).
    var hasApprovals: Bool { !approvals.isEmpty }
    var hasQuestions: Bool { !questions.isEmpty }

    /// Permission requests Claude Code is waiting on, oldest first. The head is
    /// on screen; the rest wait their turn rather than being bounced back to
    /// their terminals. Main actor only.
    private var approvals: [HeldApproval] = [] { didSet { held.approvals = approvals.map(\.info) } }
    /// AskUserQuestion calls waiting for answers, oldest first. Main actor only.
    private var questions: [HeldQuestion] = [] {
        didSet {
            held.questions = questions.map(\.question)
            // For later lasts as long as the question waits.
            let ids = Set(questions.map(\.question.id))
            if !held.later.isSubset(of: ids) { held.later.formIntersection(ids) }
        }
    }

    /// The whole queue as the window reads it: each session Luna runs shows
    /// its own waiting card, not only the one at the head on the notch.
    let held = HeldRequests()

    private struct HeldApproval {
        let info: ApprovalInfo
        let reply: Reply
        let payload: [String: Any]
        /// The mod's id for the request, which it names when the terminal answered first.
        var lunaRequest: String? { payload["luna_request"] as? String }
    }

    private struct HeldQuestion {
        /// Identifies this hold for its expiry timer: fd numbers are reused
        /// as soon as an answered request's socket closes.
        let token = UUID()
        var question: PendingQuestion
        let reply: Reply
        /// Echoed back with the answers filled in.
        let toolInput: [String: Any]
        /// The mod's id for the request, which it names when the terminal answered first.
        var lunaRequest: String? = nil
    }

    // MARK: - Answering a question from the notch

    /// Records the answer to the question on screen. Once every question in
    /// the call is answered, they all go back to the waiting session together.
    /// `id` is the question the user answered (`PendingQuestion.id`); an answer
    /// for a question that has since left the screen is dropped.
    @MainActor
    func answerQuestion(_ answer: String, for id: String? = nil) {
        let state = c.state()
        // The one on screen, or (from the window) any held one by its id.
        let found: Int? = if let id { questions.firstIndex { $0.question.id == id } } else { questions.isEmpty ? nil : 0 }
        guard let index = found, !answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var head = questions[index]

        head.question.record(answer)
        guard head.question.isComplete else {
            questions[index] = head
            if index == 0 { state.pendingQuestion = head.question }
            return
        }

        questions.remove(at: index)
        let answers = head.question.answers
        let decision = ModBridge.questionReply(toolInput: head.toolInput, answers: answers)
        switch head.reply {
        case .socket(let held): reply(held, body: ModBridge.json(decision))
        case .stream(let stream): stream.send(ModBridge.json(decision["decision"] as? [String: Any] ?? [:]))
        }
        // A stream's question may be a secret one (Codex's `isSecret`): its answer is never logged.
        if case .socket = head.reply { nbLog("Answered question from notch: \(answer.prefix(60))") } else { nbLog("Answered question from notch") }
        state.updateTask(id: HookServer.taskId(forSession: head.question.sessionId), state: .working)
        // One further back in the line: the question on screen stays.
        if index == 0 { showNextQuestion() }
    }

    /// Autopilot answers a held question with its recommended option, each
    /// part through `answerQuestion`; false (left for you) when a part has none.
    @MainActor
    private func autopilotAnswers(_ id: String, pilot: Autopilot.Pilot) -> Bool {
        while let q = questions.first(where: { $0.question.id == id })?.question {
            guard let answer = Autopilot.answer(q, settings: pilot.settings) else { return false }
            pilot.told(.allow, "Question", q.question + " → " + answer)
            answerQuestion(answer, for: id)
        }
        return true
    }

    /// For later (the window's question card): the question keeps its place
    /// in the queue and keeps its agent waiting; nothing is answered, dropped
    /// or reordered. Only the notch stays shut when it comes up.
    @MainActor
    func markForLater(_ id: String) {
        guard questions.contains(where: { $0.question.id == id }) else { return }
        held.later.insert(id)
    }

    /// Lets the question on screen fall through to the terminal.
    @MainActor
    func dismissQuestion() {
        guard !questions.isEmpty else {
            c.state().pendingQuestion = nil
            return
        }
        let head = questions.removeFirst()
        // No decision: luna-hook prints nothing, the mod calls next(), and
        // Claude Code asks in the terminal as it normally would.
        unanswered(head.reply)
        showNextQuestion()
    }

    @MainActor
    private func showNextQuestion() {
        let state = c.state()
        guard let next = questions.first else {
            // The Inbox puts its card away itself: the next one, Inbox zero,
            // or (released without a click) back to what was there.
            state.pendingQuestion = nil
            state.isPinned = Self.pins(stillHeld: !approvals.isEmpty, focus: c.focus())
            c.inbox().released()
            return
        }
        state.pendingQuestion = next.question
        let viewing = Self.viewedSession(state) == next.question.sessionId
        let taskId = HookServer.taskId(forSession: next.question.sessionId)
        state.updateTask(id: taskId, state: .question)
        if state.tasks.contains(where: { $0.id == taskId }) { state.focusId = taskId }
        // Quiet focus: it waits in the queue, counted, and the notch stays
        // shut until the break (`FocusSession.release`). Nothing is answered.
        guard !c.focus().holdsRequests else { return }
        // Put off for later: it waits in Needs you, the notch stays as it is.
        guard QuestionPick.opensNotch(next.question.id, later: held.later) else { return }
        // The Inbox's card: who asks, the question, the options. The
        // session's conversation is one click away.
        c.sound().play("question")
        surfaceInbox(viewingAsker: viewing)
    }

    /// Releases everything a session has held — its turn ended, so nothing is
    /// waiting on the answers any more.
    @MainActor
    func releaseHeld(for sessionId: String) {
        let staleApproval = approvals.contains { $0.info.sessionId == sessionId }
        let staleQuestion = questions.contains { $0.question.sessionId == sessionId }
        guard staleApproval || staleQuestion else { return }

        let headQuestionWasStale = questions.first?.question.sessionId == sessionId
        for held in questions where held.question.sessionId == sessionId {
            unanswered(held.reply)
        }
        questions.removeAll { $0.question.sessionId == sessionId }
        if headQuestionWasStale { showNextQuestion() }

        let headApprovalWasStale = approvals.first?.info.sessionId == sessionId
        for held in approvals where held.info.sessionId == sessionId {
            answer(held, with: "ask")
        }
        approvals.removeAll { $0.info.sessionId == sessionId }
        c.state().pendingApprovalCount = approvals.count
        if headApprovalWasStale { showNextApproval() }
    }

    /// Test hook: answers everything held with no decision.
    @MainActor
    func releaseAllHeldReplies() {
        for held in questions { unanswered(held.reply) }
        for held in approvals { answer(held, with: "ask") }
        questions.removeAll()
        approvals.removeAll()
        c.state().pendingApprovalCount = 0
    }

    // MARK: - Questions

    /// Pulls the questions out of an `AskUserQuestion` tool call. The notch
    /// asks them one at a time and sends the answers back together.
    static func parseQuestion(from payload: [String: Any], sessionId: String) -> PendingQuestion? {
        guard let input = payload["tool_input"] as? [String: Any],
              let questions = input["questions"] as? [[String: Any]]
        else { return nil }

        let items: [PendingQuestion.Item] = questions.compactMap { q in
            guard let text = q["question"] as? String, !text.isEmpty else { return nil }
            let options = (q["options"] as? [[String: Any]] ?? []).filter { $0["label"] is String }
            return PendingQuestion.Item(
                header: q["header"] as? String ?? "Question",
                question: text,
                options: options.compactMap { $0["label"] as? String },
                multiSelect: q["multiSelect"] as? Bool ?? false,
                descriptions: options.map { $0["description"] as? String ?? "" },
                previews: options.map { $0["preview"] as? String ?? "" },
                recommended: (q["recommended"] as? NSNumber)?.intValue,
                defaults: options.map { o in ["default", "isDefault", "recommended"].contains { (o[$0] as? Bool) == true } }
            )
        }
        guard !items.isEmpty else { return nil }
        return PendingQuestion(sessionId: sessionId, items: items)
    }

    // MARK: - Permission requests, held for a click

    /// Whether a permission request says anything Luna could show: which
    /// session asks, or for which tool. A body that does not parse arrives as
    /// an empty payload and says neither.
    static func isReadablePermission(_ payload: [String: Any]) -> Bool {
        let named = { (key: String) in (payload[key] as? String)?.isEmpty == false }
        return named("session_id") || named("tool_name")
    }

    /// Internal rather than private so tests can hold a request on a socket pair.
    @MainActor
    func processPermissionRequest(reply held: HeldReply, payload: [String: Any]) {
        processPermissionRequest(reply: .socket(held), payload: payload)
    }

    /// Holds a request from either side. Returns what identifies the hold
    /// (`cancelStream`), nil when there was nothing to hold.
    @MainActor
    @discardableResult
    func processPermissionRequest(reply held: Reply, payload: [String: Any]) -> UUID? {
        // Nothing to show and nothing to decide on: no decision, at once, and
        // the terminal asks. Held, it sat on screen as a "Tool" approval for a
        // session called "unknown" until it expired. Every request that can be
        // read is still held for its click.
        guard CodexHooks.heard(payload, flag: c.flags().isOn(.sessionsPro)) else {
            unanswered(held)
            return nil
        }
        guard Self.isReadablePermission(payload) else {
            nbLog("PermissionRequest with nothing readable in it; answered with no decision")
            unanswered(held)
            return nil
        }
        let state = c.state()
        // No terminal gate here either: an approval from any terminal but VS
        // Code used to fall back to the terminal's prompt without a word.
        let session = SessionFields(payload)
        let sessionId = session.sessionId
        let tool = payload["tool_name"] as? String ?? "Tool"
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        // An Edit has no command; say what it touches instead of just "Edit".
        let command = input["command"] as? String ?? HookServer.stepLabel(tool: tool, input: input)
        nbLog("PermissionRequest \(tool): \(command)")

        // The permission path is separate from processEvent, so it has to
        // plumb the transcript itself — without this the session panel opens
        // on a request with no conversation behind it.
        // A Codex session or Apple's runner shows its card, but the notch's sessions are Claude Code's.
        let pill = !["codex", "apple", "opencode"].contains(payload["agent"] as? String ?? "")
        let taskId = pill ? sessions.ensureSessionTask(sessionId: sessionId, projectName: session.projectName,
                                              cwd: session.cwd, terminalBundleId: session.bundleId,
                                              transcriptPath: session.transcript, kind: session.kind)
                          : HookServer.taskId(forSession: sessionId)
        if !session.transcript.isEmpty {
            c.conversations().refresh(sessionId: sessionId, transcriptPath: session.transcript)
        }

        // A question, not a permission. Claude Code is holding the tool call
        // open, so an answer typed in the notch goes straight back to the
        // session — this is the only hook that waits.
        let pilot = autopilot(sessionId)
        if tool == "AskUserQuestion", var question = Self.parseQuestion(from: payload, sessionId: sessionId) {
            question.answerable = true
            let hold = HeldQuestion(question: question, reply: held, toolInput: input,
                                    lunaRequest: payload["luna_request"] as? String)
            questions.append(hold)
            // Autopilot with questions ticked: the agent's own pick, part by part, as your ↩ would send it.
            if let pilot, autopilotAnswers(hold.question.id, pilot: pilot) { return hold.token }
            if questions.count == 1 {
                showNextQuestion()
            } else {
                state.updateTask(id: taskId, state: .question)
            }
            // Only the mod gives up on a hold; Claude waits on its own stdin.
            if case .socket = held { expire(hold.token, after: HookServer.heldReplyTimeout) }
            return hold.token
        }

        var info = ApprovalInfo(sessionId: sessionId, tool: tool, command: command, reason: Self.reason(payload))
        info.plan = Self.planText(tool: tool, input: input)
        info.preview = ApprovalPreview.make(tool: tool, input: input, cwd: session.cwd)
        approvals.append(HeldApproval(info: info, reply: held, payload: payload))
        state.pendingApprovalCount = approvals.count
        // Autopilot (Labs: Session tools): within its scope, the answer through `decide`, before any card shows.
        if let pilot {
            let verdict = Autopilot.verdict(tool: tool, input: input, cwd: pilot.cwd, settings: pilot.settings)
            pilot.told(verdict, tool, command)
            switch verdict {
            case .allow: decide(.allow, for: info.id); return info.id
            case .deny(let why): decide(.deny, for: info.id, message: why); return info.id
            case .ask: break
            }
        }
        state.updateTask(id: taskId, state: .approval)
        if approvals.count == 1 { showNextApproval() }
        if case .socket = held { expire(info.id, after: HookServer.heldReplyTimeout) }
        return info.id
    }

    /// Claude withdrew a request it sent on its stream (`control_cancel_request`,
    /// or its run ended): it leaves the queue with nothing said.
    @MainActor
    func cancelStream(_ token: UUID) {
        if let index = approvals.firstIndex(where: { $0.info.id == token }) {
            approvals.remove(at: index)
            c.state().pendingApprovalCount = approvals.count
            if index == 0 { showNextApproval() }
        }
        if let index = questions.firstIndex(where: { $0.token == token }) {
            questions.remove(at: index)
            if index == 0 { showNextQuestion() }
        }
    }

    /// The terminal answered a request the notch holds: Claude Code shows it
    /// there too, and its answer does not end the mod's hook, so the mod says
    /// so. It leaves the queue with no decision, and its session works again.
    @MainActor
    func cancelHeld(lunaRequest id: String) {
        guard !id.isEmpty else { return }
        if let index = approvals.firstIndex(where: { $0.lunaRequest == id }) {
            let held = approvals.remove(at: index)
            answer(held, with: "ask")
            c.state().pendingApprovalCount = approvals.count
            c.state().updateTask(id: HookServer.taskId(forSession: held.info.sessionId), state: .working)
            if index == 0 { showNextApproval() }
            nbLog("PermissionRequest answered in the terminal: card put away")
        }
        if let index = questions.firstIndex(where: { $0.lunaRequest == id }) {
            let held = questions.remove(at: index)
            unanswered(held.reply)
            c.state().updateTask(id: HookServer.taskId(forSession: held.question.sessionId), state: .working)
            if index == 0 { showNextQuestion() }
            nbLog("Question answered in the terminal: card put away")
        }
    }

    /// Leaves a request nobody answered to the terminal before Claude Code
    /// gives up on the hook.
    @MainActor
    private func expire(_ token: UUID, after timeout: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { [weak self] in
            guard let self else { return }
            if let index = self.approvals.firstIndex(where: { $0.info.id == token }) {
                let held = self.approvals.remove(at: index)
                self.answer(held, with: "ask")
                c.state().pendingApprovalCount = self.approvals.count
                if index == 0 { self.showNextApproval() }
            }
            if let index = self.questions.firstIndex(where: { $0.token == token }) {
                let held = self.questions.remove(at: index)
                self.unanswered(held.reply)
                if index == 0 { self.showNextQuestion() }
            }
        }
    }

    @MainActor
    private func showNextApproval() {
        let state = c.state()
        guard let next = approvals.first else {
            // Released without a click (answered in the terminal, the turn
            // ended): the Inbox puts its card away (`InboxDeck.sync`).
            state.pendingApproval = nil
            state.isPinned = Self.pins(stillHeld: !questions.isEmpty, focus: c.focus())
            c.inbox().released()
            return
        }
        state.pendingApproval = next.info
        let viewing = Self.viewedSession(state) == next.info.sessionId
        // The island opens on it (`surfaceInbox`): the session waits.
        let taskId = HookServer.taskId(forSession: next.info.sessionId)
        if state.tasks.contains(where: { $0.id == taskId }) { state.focusId = taskId }
        // Quiet focus: held in the queue as it is, counted, the notch shut and silent until the break.
        guard !c.focus().holdsRequests else { return }
        c.sound().play("approval")
        surfaceInbox(viewingAsker: viewing)
    }

    /// What quiet focus held goes on screen: the notch opens on the Inbox's
    /// card for the oldest that blocks an agent, as it would have when it
    /// came. Answers nothing; with nothing waiting it does nothing.
    @MainActor
    func surfaceHeld() {
        let state = c.state()
        let asker: String
        if let first = approvals.first {
            if state.pendingApproval == nil { state.pendingApproval = first.info }
            asker = first.info.sessionId
            c.sound().play("approval")
        } else if let first = questions.first, QuestionPick.opensNotch(first.question.id, later: held.later) {
            if state.pendingQuestion == nil { state.pendingQuestion = first.question }
            asker = first.question.sessionId
            c.sound().play("question")
        } else { return }
        surfaceInbox(viewingAsker: Self.viewedSession(state) == asker)
    }

    /// How a held request's card comes to the user (`inboxArrival`): the
    /// notch opens on it, takes the open island over, or — over a view being
    /// typed into, or the asking session open — it waits in "N need you",
    /// the Inbox tab's dot and the rung (and docks in that session). Only an
    /// Inbox on screen pins the island.
    @MainActor
    private func surfaceInbox(viewingAsker: Bool) {
        let state = c.state()
        switch Self.inboxArrival(mode: state.mode, view: state.view, viewingAsker: viewingAsker) {
        case .open:
            state.isPinned = true
            c.inbox().arriving()
            NotificationCenter.default.post(name: .hookExpand, object: IslandView.inbox)
        case .takeOver:
            state.isPinned = true
            c.inbox().arriving()
            state.setView(.inbox)
        case .waits:
            break
        }
    }

    /// A closed island opens; an open one is taken over, except while its
    /// view is typed into (the chat, Writing, Capture — a ↩ there would land
    /// on Allow), Ask is at work, or the asking session is the one open.
    nonisolated static func inboxArrival(mode: IslandMode, view: IslandView, viewingAsker: Bool) -> InboxArrival {
        guard mode == .expanded else { return .open }
        if KeyHandback.typedInto.contains(view) || view == .ask { return .waits }
        if view == .session, viewingAsker { return .waits }
        return .takeOver
    }

    /// The agent's session the open island shows (`.session`, `.sessionDone`), if one.
    @MainActor
    static func viewedSession(_ state: IslandState) -> String? {
        guard state.mode == .expanded, state.view == .session || state.view == .sessionDone else { return nil }
        return NotchSessions.current(NotchSessions.live(state), opened: state.openSessionId, focused: state.focusId)?.agentSessionId
    }

    /// Whether the island stays pinned for a request still held: never in
    /// quiet focus, which keeps requests off the notch until the break.
    @MainActor
    static func pins(stillHeld: Bool, focus: FocusSession = .shared) -> Bool {
        stillHeld && !focus.holdsRequests
    }

    /// The agent's own word for why it asks: Bash's `description`, or the
    /// `reason` Codex gave. Nil when it said none.
    nonisolated static func reason(_ payload: [String: Any]) -> String? {
        let input = payload["tool_input"] as? [String: Any] ?? [:]
        let why = (input["description"] as? String ?? payload["reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return why?.isEmpty == false ? why : nil
    }

    /// The plan Claude's `ExitPlanMode` waits on you with; nil for any other tool.
    nonisolated static func planText(tool: String, input: [String: Any]) -> String? {
        guard tool == "ExitPlanMode", let plan = input["plan"] as? String,
              !plan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return plan
    }

    /// The approval card's buttons. Answers the request on screen and moves
    /// on to the next one waiting, if any. `id` is the request the user
    /// clicked on (`ApprovalInfo.id`): if it has left the screen — expired, or
    /// its turn ended under the pointer — the click answers nothing rather
    /// than whatever took its place. `message`: a deny's words for the agent
    /// (a review of a plan: Claude keeps planning with it), else Luna's own.
    @MainActor
    func decide(_ decision: Decision, for id: UUID? = nil, message: String? = nil) {
        let state = c.state()
        guard let head = approvals.first else {
            // A card left over from a request that is gone: just put it away.
            state.pendingApproval = nil
            state.isPinned = false
            return
        }
        if let id, head.info.id != id {
            // From the window: a request further back in the line, answered
            // where it waits. The card on screen stays; one that left answers nothing.
            guard let index = approvals.firstIndex(where: { $0.info.id == id }) else { return }
            let held = approvals.remove(at: index)
            answer(held, with: decision.rawValue, message: message)
            state.pendingApprovalCount = approvals.count
            state.updateTask(id: HookServer.taskId(forSession: held.info.sessionId), state: .working)
            return
        }

        let held = approvals.removeFirst()
        answer(held, with: decision.rawValue, message: message)
        state.pendingApprovalCount = approvals.count

        // The session that asked, not the placeholder: its pill stayed in
        // `.approval` until its next event otherwise.
        let taskId = HookServer.taskId(forSession: held.info.sessionId)
        state.updateTask(id: taskId, state: .working)

        if approvals.isEmpty {
            // The Inbox goes on to the next thing, or to Inbox zero.
            state.pendingApproval = nil
            state.isPinned = Self.pins(stillHeld: !questions.isEmpty, focus: c.focus())
        } else {
            showNextApproval()
        }
    }

    @MainActor
    private func answer(_ held: HeldApproval, with decision: String, message: String? = nil) {
        switch held.reply {
        case .socket(let socket):
            reply(socket, body: ModBridge.json(ModBridge.permissionReply(decision: decision, payload: held.payload, message: message)))
        case .stream(let stream):
            stream.send(ModBridge.json(Self.streamDecision(decision, payload: held.payload, message: message)))
        }
        // A plan allowed: its session builds now, out of plan mode.
        if held.info.plan != nil, decision == "allow" || decision == "always" {
            self.held.approvedPlans.append(held.info.sessionId)
        }
    }

    /// A click as Claude's `can_use_tool` answer: the hook's decision, with
    /// the input an allow must carry. A stream request is never left
    /// unanswered: no decision is a denial.
    static func streamDecision(_ decision: String, payload: [String: Any], message: String? = nil) -> [String: Any] {
        var body = ModBridge.permissionReply(decision: decision, payload: payload, message: message)["decision"] as? [String: Any]
            ?? ["behavior": "deny", "message": "Not answered in Luna"]
        if body["behavior"] as? String == "allow" { body["updatedInput"] = payload["tool_input"] as? [String: Any] ?? [:] }
        return body
    }

    /// No decision: the mod lets the terminal ask; a stream request is denied.
    @MainActor
    private func unanswered(_ held: Reply) {
        switch held {
        case .socket(let socket): reply(socket, body: "{}")
        case .stream(let stream): stream.send(ModBridge.json(Self.streamDecision("ask", payload: [:])))
        }
    }

    /// Answers a held PermissionRequest; the mod returns `body` to Claude Code.
    private func reply(_ held: HeldReply, body: String) {
        let respond = self.respond
        Task.detached { respond(held.fd, 200, body) }
    }
}
