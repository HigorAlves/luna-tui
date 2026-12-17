import Foundation
import Observation

/// One focus around the timer (docs/design/island/island-redesign.html, "Focus"):
/// the ticket it is on, the agent paired beside it, what it holds for you
/// and the recap at its end. `PomodoroEngine` stays the clock; this follows
/// it by observation (`focusID`, `lastEnded`), never by a timer of its own.
///
/// Quiet focus (`FocusRules.quiet`) holds approvals and questions as every
/// focus holds the buddy's lines: they stay in `HookServer`'s one queue,
/// unanswered and untouched, and the notch neither opens nor sounds for
/// them (`HookServer.showNextApproval` asks `holdsRequests`). Each is shown
/// once: when the focus is stopped, when quiet is switched off (anywhere:
/// the tab's toggle or Settings → Focus), or once it has waited
/// `blockedMinutes` (a one-shot timer, only while one is held). A focus run
/// to its end opens its recap instead, whose "See the N held" opens the
/// Inbox; a focus begun over one under way keeps what it held. Nothing
/// held is ever answered, dropped or shown again here.
@MainActor
@Observable
final class FocusSession {
    static let shared = FocusSession(engine: .shared)

    let engine: PomodoroEngine
    @ObservationIgnored private let state: IslandState
    @ObservationIgnored private let hooks: HookServer
    @ObservationIgnored private let boardStore: BoardStore
    @ObservationIgnored private let sounds: SoundEngine
    /// Looked up when a held request is named, never at creation (see PlanSay.focus).
    @ObservationIgnored private let agents: @MainActor () -> AgentSessionStore

    // MARK: - Before

    /// The ticket picked in FOCUS ON; nil is the most pressing.
    var chosenTicket: UUID?
    /// "Meanwhile, Claude on …": off until switched on, and only for the focus Start focus begins.
    var pairOn = false
    var chosenPair: UUID?

    /// A kept focus block that began (`PlanSay.offerFocus`): the before card
    /// names it, its ticket picked. Start focus is still the user's.
    private(set) var offered: BoardFocusBlock?

    func offer(_ block: BoardFocusBlock) {
        offered = block
        if let id = block.taskId { chosenTicket = id }
        // No agent pairs on its own: Meanwhile stays as the user left it, off.
        pairOn = false
    }

    // MARK: - This focus

    /// The ticket paired with this focus, whose run Start focus started.
    var pairedTicket: UUID?
    /// Its pull request when the focus began: a new one is "PR #29 opened".
    @ObservationIgnored private var pairPullRequestAtStart: Int?
    /// Subtasks done on the focus's ticket when it began: the recap's "2 ticked".
    @ObservationIgnored private var doneAtStart = 0
    /// What this focus held, as it arrived; requests keep their entry once answered, for the recap.
    private(set) var held: [FocusHeld] = []
    /// Requests shown again (let through, or released): never held again
    /// this focus. Observed: what is held now, and the cards counting it,
    /// change as one gets through.
    private var released: Set<String> = []
    /// The recap of the focus that just ended, until the next one begins.
    private(set) var recap: FocusRecap?

    @ObservationIgnored private var releaseTimer: Timer?
    @ObservationIgnored private var meetingTimer: Timer?
    @ObservationIgnored private var meetingsSaid: Set<String> = []
    @ObservationIgnored private var lastFocusID: Int?
    /// Start focus began this one, so its pair is the one set; "+10 m" carries the last one on.
    @ObservationIgnored private var startingHere = false
    @ObservationIgnored private var extending = false
    @ObservationIgnored private var lastEndSeen: PomodoroEngine.FocusEnd?
    /// Quiet as last heard: switched off, what it held is shown.
    @ObservationIgnored private var wasQuiet = false

    /// The queue read, and how what is held goes on screen. Tests hand in their own.
    @ObservationIgnored var queue: @MainActor () -> HookServer.HeldRequests
    @ObservationIgnored var surface: @MainActor () -> Void

    init(engine: PomodoroEngine, state: IslandState = .shared, hooks: HookServer = .shared, board: BoardStore = .shared,
         sounds: SoundEngine = .shared, agents: @escaping @MainActor () -> AgentSessionStore = { .shared }) {
        self.engine = engine
        self.state = state
        self.hooks = hooks
        self.boardStore = board
        self.sounds = sounds
        self.agents = agents
        self.queue = { hooks.held }
        self.surface = { hooks.surfaceHeld() }
        lastFocusID = engine.focusID
        lastEndSeen = engine.lastEnded
        wasQuiet = state.focusRules.quiet
    }

    /// Begins following the engine and the queue. Not in the test host's
    /// shared instance, which tests drive by hand.
    func start() {
        guard !HookServer.isTestHost else { return }
        followEngine()
        followQueue()
    }

    // MARK: - Reading

    var rules: FocusRules { state.focusRules }

    /// A focus is under way: running or paused, never a break.
    var focusing: Bool { engine.phase.isFocus && engine.focusInProgress }

    /// Whether an approval or question should wait now rather than open the notch.
    var holdsRequests: Bool { FocusGate.holdsRequests(rules, focusing: focusing) }

    /// What is still held now: requests still waiting in the queue and not
    /// shown since, and the lines held.
    func heldNow(queue: HookServer.HeldRequests? = nil) -> [FocusHeld] {
        let waiting = Self.waiting(queue ?? self.queue())
        return held.filter { $0.kind == .message || (waiting.contains($0.id) && !released.contains($0.id)) }
    }

    /// The requests this focus held that still wait in the queue, shown
    /// since or not: what the recap's "See the N held" opens. Never a line,
    /// which the Inbox does not answer, nor one answered meanwhile.
    func waitingHeld(queue: HookServer.HeldRequests? = nil) -> [FocusHeld] {
        let waiting = Self.waiting(queue ?? self.queue())
        return held.filter { $0.kind != .message && waiting.contains($0.id) }
    }

    /// What the recap's "See the N held" opens: the requests still waiting
    /// and the Slack and Teams lines held (the Inbox's rows). Never a
    /// request answered since, nor GitHub's lines, which the Inbox does not hold.
    func heldForInbox(queue: HookServer.HeldRequests? = nil) -> [FocusHeld] {
        waitingHeld(queue: queue) + held.filter { $0.kind == .message && Self.inboxSources.contains($0.source) }
    }

    private static let inboxSources: Set<String> = ["Slack", "Teams"]

    /// A recap waits for its ↩: the island comes back to it from the Inbox.
    var recapWaits: Bool { recap != nil && engine.breakWaits }

    private static func waiting(_ queue: HookServer.HeldRequests) -> Set<String> {
        Set(queue.approvals.map(\.id.uuidString) + queue.questions.map { "q:\($0.id)" })
    }

    // MARK: - Start focus

    /// Start focus, from the user's ↩ or click: the timer on the picked
    /// ticket (its minutes go to the ticket's actual time), and, only when
    /// "Meanwhile" is on, the paired ticket's run through `RunController.start`,
    /// as Start always is.
    func startFocus(board: Board, today: String, runs: RunController = .shared) {
        if engine.isRunning, engine.phase.isFocus { return }
        let ticket = FocusPick.ticket(chosen: chosenTicket, board: board, today: today)
        if pairOn, let pair = FocusPick.pair(chosen: chosenPair, candidates: pairs(board: board, today: today, focus: ticket?.id, runs: runs)) {
            pairedTicket = pair.id
            pairPullRequestAtStart = pair.pullRequest?.number
            runs.start(pair.id)
        } else {
            pairedTicket = nil
            pairPullRequestAtStart = nil
        }
        // Once: the next focus pairs only if the user switches it on again.
        pairOn = false
        offered = nil
        startingHere = true
        engine.startFocus(task: ticket?.id)
    }

    func pairs(board: Board, today: String, focus: UUID?, runs: RunController = .shared) -> [BoardTask] {
        FocusPick.pairs(board: board, today: today, focus: focus,
                        canStart: { runs.canStart($0) }, running: { runs.hasLiveRun($0) })
    }

    /// "Break 5 m ↩": the break begins; the recap goes with it.
    func startBreak() {
        guard engine.breakWaits else { return }
        recap = nil
        engine.start()
    }

    /// "+10 m, I'm in the flow": the break moves ten minutes later.
    func extend(minutes: Int = 10) {
        guard engine.breakWaits else { return }
        recap = nil
        extending = true
        engine.extend(minutes: minutes)
    }

    /// The quiet toggle. Switched off mid-focus, what it held is shown now.
    func setQuiet(_ on: Bool) {
        state.focusRules.quiet = on
        rulesChanged()
    }

    /// The rules changed, wherever (the tab's toggle, Settings → Focus's
    /// binding): quiet switched off shows what it held, once.
    func rulesChanged() {
        let quiet = rules.quiet
        defer { wasQuiet = quiet }
        if wasQuiet, !quiet { release() }
        refresh()
    }

    // MARK: - What is held

    /// A buddy's line kept for later during focus (`SlackSay`, `TeamsSay`,
    /// `GitHubActivity`): counted, its words never kept.
    func heldMessage(id: String, source: String, priority: String? = nil, now: Date = Date()) {
        guard focusing, !held.contains(where: { $0.id == id }) else { return }
        held.append(FocusHeld(id: id, kind: .message, source: source, priority: priority, since: now))
        refresh()
    }

    /// The queue changed: a request that arrived while requests are held joins the count.
    func queueChanged(_ queue: HookServer.HeldRequests? = nil, now: Date = Date()) {
        guard holdsRequests else { return }
        let queue = queue ?? self.queue()
        let known = Set(held.map(\.id))
        for a in queue.approvals where !known.contains(a.id.uuidString) {
            held.append(FocusHeld(id: a.id.uuidString, kind: .approval, source: Self.source(of: a.sessionId, agents: agents()), since: now))
        }
        for q in queue.questions where !known.contains("q:\(q.id)") {
            held.append(FocusHeld(id: "q:\(q.id)", kind: .question, source: Self.source(of: q.sessionId, agents: agents()), since: now))
        }
        refresh()
    }

    /// Who asked, by name: a session Luna runs by its agent, else a terminal's Claude Code.
    static func source(of sessionId: String, agents: AgentSessionStore = .shared) -> String {
        let sessions = agents.sessions
        if let s = sessions.first(where: { $0.agentSessionId == sessionId || $0.id.uuidString == sessionId }) {
            return s.kind.displayName
        }
        return AgentKind.claudeCode.displayName
    }

    /// What quiet focus held, still waiting and not shown since, goes on
    /// screen: the notch opens on the first, as it would have when it came.
    /// Only those (`only`, when given): a focus that held nothing shows
    /// nothing, and nothing is shown twice. The queue itself is untouched.
    private func release(only: Set<String>? = nil) {
        releaseTimer?.invalidate()
        releaseTimer = nil
        let due = waitingHeld().map(\.id).filter { !released.contains($0) && (only?.contains($0) ?? true) }
        guard !due.isEmpty else { return }
        released.formUnion(due)
        surface()
    }

    /// The bubble's note and the one-shot timers, from what is held now.
    private func refresh(now: Date = Date()) {
        let note = focusing ? FocusGate.note(held: heldNow().count) : nil
        if state.focusBubbleNote != note { state.focusBubbleNote = note }

        releaseTimer?.invalidate()
        releaseTimer = nil
        let requests = heldNow().filter { $0.kind != .message }
        if holdsRequests, let at = FocusGate.releaseAt(heldSince: requests.map(\.since), rules: rules) {
            releaseTimer = oneShot(at: at) { me in
                // Waited too long: an agent blocked this long gets through, and only it.
                let due = me.heldNow().filter { $0.kind != .message && FocusGate.requestGetsThrough(heldSince: $0.since, now: Date(), rules: me.rules) }
                me.release(only: Set(due.map(\.id)))
                me.refresh()
            }
        }

        meetingTimer?.invalidate()
        meetingTimer = nil
        if holdsRequests, let next = FocusGate.meetingAlert(events: state.calendarEvents, now: now, rules: rules, said: meetingsSaid) {
            meetingTimer = oneShot(at: next.at) { me in
                guard me.holdsRequests else { return }
                me.meetingsSaid.insert(next.id)
                // A meeting this close gets through: Today, where it is the headline with Join.
                me.sounds.play("blip")
                NotificationCenter.default.post(name: .hookExpand, object: IslandView.plan)
                me.refresh()
            }
        }
    }

    private func oneShot(at: Date, _ body: @escaping @MainActor (FocusSession) -> Void) -> Timer? {
        guard !HookServer.isTestHost else { return nil }
        let t = Timer(fire: max(at, Date()).addingTimeInterval(0.5), interval: 0, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { if let self { body(self) } }
        }
        RunLoop.main.add(t, forMode: .common)
        return t
    }

    // MARK: - Following the engine

    /// A focus beginning or ending, heard from the engine's own values: the
    /// end first, so a focus begun over one under way (the stopwatch, a
    /// Focus on another task) follows the one it ended.
    func engineChanged(board: Board? = nil) {
        let ended = engine.lastEnded != lastEndSeen ? engine.lastEnded : nil
        let began = engine.focusID != lastFocusID && engine.focusID != nil
        lastEndSeen = engine.lastEnded
        lastFocusID = engine.focusID
        if let ended { focusEnded(ended, board: board ?? boardStore.board, followed: began) }
        if began { focusBegan(board: board ?? boardStore.board) }
    }

    private func focusBegan(board: Board) {
        // "+10 m" carries on the focus it extends: what it held, its pair and its start stay.
        if extending {
            extending = false
        } else {
            // What the focus before held and never showed stays held when this
            // one is quiet too (its minutes still running); else the notch
            // shows what needs you as always.
            let carried = holdsRequests ? waitingHeld().filter { !released.contains($0.id) } : []
            if !holdsRequests { release() }
            held = carried
            released = []
            doneAtStart = engine.taskId.flatMap { id in board.tasks.first { $0.id == id } }?.checklist.filter(\.done).count ?? 0
            // Begun elsewhere (a card's Focus, a Luna Action): nothing is paired.
            if !startingHere { pairedTicket = nil; pairPullRequestAtStart = nil }
        }
        startingHere = false
        recap = nil
        // A request waiting as a quiet focus begins is held like one that comes during it.
        queueChanged()
        refresh()
    }

    /// A focus run to its end, or Done early, opens its recap (the island
    /// does, `FocusGate.recapOpens`): what it held stays in the queue, counted
    /// on the recap, whose "See the N held" opens the Inbox. Stopped, what it
    /// held is shown now; `followed` by another focus, that one keeps it.
    private func focusEnded(_ end: PomodoroEngine.FocusEnd, board: Board, followed: Bool = false) {
        if end.completed {
            recap = makeRecap(end, board: board)
        } else {
            recap = nil
            pairedTicket = nil
            if !followed { release() }
        }
        refresh()
    }

    /// The recap, worked out once as the focus ends.
    func makeRecap(_ end: PomodoroEngine.FocusEnd, board: Board, runs: RunController = .shared) -> FocusRecap {
        let task = end.taskId.flatMap { id in board.tasks.first { $0.id == id } }
        let ticked = task.map { max(0, $0.checklist.filter(\.done).count - doneAtStart) } ?? 0
        let name = task.map { board.displayId(of: $0) ?? $0.title }
        var pair: FocusPairOutcome?
        if let id = pairedTicket, let t = board.tasks.first(where: { $0.id == id }) {
            let state: FocusPairOutcome.State = switch runs.state(of: t) {
            case .waitingOnYou?, .blocked?: .waiting
            case .failed?, .stopped?: .failed
            case .done?: .finished
            default: runs.hasLiveRun(t) ? .working : .finished
            }
            let pr = t.pullRequest.flatMap { $0.number != pairPullRequestAtStart ? $0.number : nil }
            pair = FocusPairOutcome(ticket: board.displayId(of: t) ?? t.title, agent: Self.shortName(t.agent), state: state,
                                    stage: BoardLogic.stage(of: t) == .build ? "Build" : nil, pullRequest: pr)
        }
        let breakMinutes = Int(((engine.config.duration(of: engine.phase.isFocus ? .shortBreak : engine.phase) ?? 300) / 60).rounded())
        return FocusRecap.make(seconds: end.seconds, ticket: name, ticked: ticked, completedFocus: engine.completedFocus,
                               cycle: engine.pipsInCycle, pair: pair, held: held, breakMinutes: breakMinutes)
    }

    /// "Claude", "Codex": the agent as the Focus tab names it.
    nonisolated static func shortName(_ kind: AgentKind) -> String {
        kind == .claudeCode ? "Claude" : kind.displayName
    }

    private func followEngine() {
        withObservationTracking {
            _ = engine.focusID
            _ = engine.lastEnded
            _ = engine.phase
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.engineChanged()
                self.followEngine()
            }
        }
    }

    /// The queue, the rules and the calendar (a meeting quiet focus lets
    /// through), by observation: nothing runs between their changes.
    private func followQueue() {
        withObservationTracking {
            _ = hooks.held.approvals
            _ = hooks.held.questions
            _ = state.focusRules
            _ = state.calendarEvents
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.queueChanged()
                self.rulesChanged()
                self.followQueue()
            }
        }
    }
}
