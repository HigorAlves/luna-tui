import Foundation
import Observation

/// Tickets' agent runs: Start, the queue a project's limit makes, a run's
/// state from its session's events and its harness's reports, the comment at
/// the end of each turn, your reply. A run is an ordinary session in
/// `AgentSessionStore`; its approvals and questions go through `HookServer`
/// like any other, and nothing here can answer one.
@MainActor
@Observable
final class RunController {
    static let shared = RunController()

    /// Tickets waiting for a free slot in their project, in the order pressed.
    private(set) var queued: [UUID] = []
    /// Why Start could not run, for the ticket that was pressed, and a
    /// choice the user may press instead ("Run on Claude Code"): never taken for them.
    private(set) var lastError: (task: UUID, message: String, offer: HarnessChoice?)? = nil
    /// The gate's question at Start ("This ticket may be too much for Apple
    /// Intelligence"), held for the user's click: the board shows it as a
    /// sheet (`appleQuestion`), and the click is a new Start (`answerGateQuestion`).
    private(set) var gateQuestion: (task: UUID, question: HarnessStartGate.Question)? = nil

    /// The question asked at Start once the choice is known, before anything
    /// runs or waits its turn: Apple Intelligence's on a ticket that looks
    /// big (`HarnessStartGate.apple`, Settings → Sessions → Start on this Mac → Bigger tickets).
    @ObservationIgnored var gate: HarnessStartGate = .apple
    /// Where a run's own worktree is made (`RunFolder`): git through
    /// `ComposerGit`, off in the test host; a test hands in its own.
    @ObservationIgnored var worktrees: RunWorktrees

    /// The Luna machine's side of a session that works its ticket, while it
    /// keeps the board (`MachineBoard`); nil on your own.
    @ObservationIgnored var machine: RunMachine? = nil
    /// A ticket's hand-off is on its way (`ProposalDesk`): its session writes nothing more into it.
    @ObservationIgnored var isHandingOver: @MainActor (UUID) -> Bool
    /// Tickets whose Start is on this Mac, on the machine's board.
    @ObservationIgnored private var here: Set<UUID> = []

    @ObservationIgnored private let store: () -> BoardStore
    @ObservationIgnored private let sessions: AgentSessionStore
    @ObservationIgnored private let catalog: HarnessCatalog
    @ObservationIgnored private let device: String
    /// The ticket and run each run's token speaks for. In memory: a run
    /// resumed after Luna restarts gets a new one.
    @ObservationIgnored private var tokens: [String: (task: UUID, run: UUID)] = [:]
    /// Runs whose harness commented during the current turn: Luna's own
    /// turn-end comment would only repeat it.
    @ObservationIgnored private var commented: Set<UUID> = []
    /// Tickets whose Start is opening their session: a second press meanwhile starts nothing.
    @ObservationIgnored private var starting: Set<UUID> = []
    /// A choice pressed for a queued ticket ("Run on Claude Code"): used when its slot frees.
    @ObservationIgnored private var queuedChoice: [UUID: HarnessChoice] = [:]
    /// Tickets whose Start the gate has let through, or whose question the
    /// user answered: a queued one isn't asked again when its slot frees.
    @ObservationIgnored private var gatePassed: Set<UUID> = []
    /// The five choices as this Mac has them now: settings, sign-ins, keys,
    /// spend, limits. Read at each Start, never watched.
    @ObservationIgnored private let harness: @MainActor () -> HarnessChoices

    @ObservationIgnored private let app: IslandState

    @ObservationIgnored private let hooks: HookServer

    init(store: @escaping () -> BoardStore = { .shared }, sessions: AgentSessionStore = .shared,
         catalog: HarnessCatalog = .shared, device: String = DeviceIdentity.current.id, app: IslandState = .shared,
         setup: HarnessSetup = .shared, proposals: ProposalDesk = .shared, flags: FeatureFlags = .shared,
         jira: JiraStore = .shared, hooks: HookServer = .shared,
         harness: (@MainActor () -> HarnessChoices)? = nil) {
        self.hooks = hooks
        self.worktrees = .live(flags: flags, jira: jira)
        self.isHandingOver = { proposals.isHandingOver(MachineBoardMap.wire($0)) }
        self.store = store
        self.sessions = sessions
        self.catalog = catalog
        self.device = device
        self.app = app
        self.harness = harness ?? { setup.choices(facts: setup.liveFacts()) }
        sessions.onStatusChange = { [weak self] session, before in self?.sessionChanged(session, from: before) }
        sessions.onClosed = { [weak self] session in self?.sessionClosed(session) }
    }

    // MARK: - Reading

    /// The board's cards in the order the window shows them (the page's previous and next).
    func boardOrder(filter: BoardLogic.Filter) -> [UUID] {
        let b = store().board
        return BoardView.groups(board: b, filter: filter, waiting: waiting(in: b), running: running(in: b)).flatMap { $0.tasks.map(\.id) }
    }

    /// Allow or deny a held request from its card, the notch's own path.
    func decide(_ decision: HookServer.Decision, for id: UUID) { hooks.decide(decision, for: id) }

    func session(_ id: UUID) -> AgentSession? { sessions.sessions.first { $0.id == id } }

    /// The card's newest run that is still a session.
    func liveSession(for task: BoardTask) -> AgentSession? {
        task.runs.reversed().lazy.compactMap { self.session($0.id) }.first
    }

    /// Reads sessions only, never the board: the store calls this mid-change.
    func hasLiveRun(_ task: BoardTask) -> Bool {
        guard let s = liveSession(for: task) else { return false }
        switch s.status {
        case .ended, .idle, .failed: return false
        default: return true
        }
    }

    /// The newest run's state, with what its session says on top. A pull
    /// request that needs work is a chip on the card, not the frame: the frame
    /// is only for you (an approval, a question, a harness waiting on you).
    func state(of task: BoardTask) -> RunState? {
        task.runs.last.flatMap { BoardLogic.runState(reported: $0.state, session: session($0.id)?.status) }
    }

    /// Tickets wearing the frame.
    func waiting(in board: Board) -> Set<UUID> {
        Set(board.tasks.filter { !$0.isDone && ($0.machine?.waitingOnYou == true || BoardLogic.isWaitingOnYou(state(of: $0))) }.map(\.id))
    }

    func running(in board: Board) -> Set<UUID> {
        Set(board.tasks.filter { $0.machine?.running == true || BoardLogic.bandTurns(liveSession(for: $0)?.status) }.map(\.id))
    }

    /// Whether Start shows: the machine allows it (the ticket's `start` action), the same as a drop on Triage.
    func canStart(_ task: BoardTask) -> Bool {
        #if APPSTORE
        return false
        #else
        guard let machine = store().board.machine else { return false }
        return machine.readOnly == nil && task.machine?.action("start")?.allowed == true
        #endif
    }

    /// Why a session of this Mac can't work a ticket of the machine's board; nil
    /// when it can, and the ticket then is that session's until it lets it go.
    func blockedHere(_ task: BoardTask) -> String? {
        #if APPSTORE
        return "Starting an agent needs Luna's direct build."
        #else
        guard let state = store().board.machine else { return "Connect a Harness to work its tickets." }
        if let why = state.readOnly { return why }
        guard let action = task.machine?.action("take_session") else { return "The Harness didn't say whether a session may work it." }
        guard action.allowed else { return action.reason ?? "The Harness doesn't allow it." }
        return store().folder(of: task.projectId) == nil ? StartError.noFolder.errorDescription : nil
        #endif
    }

    /// Start on this Mac, from your click: the ticket's session runs here, on
    /// its engine and its stage's prompt, and the machine is told whose it is.
    func startHere(_ taskId: UUID, on chosen: HarnessChoice? = nil, confirmed: Bool = false) {
        guard let task = store().task(taskId) else { return }
        if let why = blockedHere(task) { lastError = (taskId, why, nil); return }
        here.insert(taskId)
        start(taskId, on: chosen, confirmed: confirmed)
    }

    func recipe(for task: BoardTask) -> HarnessRecipe {
        let b = store().board
        return catalog.recipe(b.project(task.projectId)?.harnessId, user: b.harnesses)
    }

    /// The choice a ticket runs on: its own pick, else its project's, else its recipe's.
    func engine(for task: BoardTask) -> HarnessChoice {
        harness().choice(task: task, project: store().board.project(task.projectId), recipe: recipe(for: task))
    }

    /// The five choices now, for the menus beside Start.
    func choices() -> HarnessChoices { harness() }

    /// Whether Start would make the run a worktree of its own now: the
    /// project's setting, and whether another of its runs is working.
    func wantsWorktree(_ task: BoardTask) -> Bool {
        guard worktrees.enabled() else { return false }
        let b = store().board
        let busy = b.tasks.contains { $0.projectId == task.projectId && $0.id != task.id && (hasLiveRun($0) || starting.contains($0.id)) }
        return RunFolder.usesWorktree(b.project(task.projectId)?.runWorktree ?? .default, busy: busy)
    }

    /// What Start would do with the ticket now: run on its choice, switch
    /// to the fallback (and why), or wait (and why).
    func decision(for task: BoardTask, on chosen: HarnessChoice? = nil) -> HarnessStartDecision {
        HarnessStart.decide(chosen ?? engine(for: task), choices: harness())
    }

    /// The ticket a session runs, in the board.
    func task(forSession id: UUID) -> BoardTask? {
        store().board.tasks.first { $0.runs.contains { $0.id == id } }
    }

    // MARK: - Start

    enum StartError: LocalizedError, Equatable {
        case noSuchTask, noFolder, needsPlugin(String), waits(String)
        var errorDescription: String? {
            switch self {
            case .noSuchTask: "That ticket is gone."
            case .noFolder: "Its project has no folder on this Mac. Pick one in the project's settings."
            case .needsPlugin(let p): "This harness needs the \(p) plugin for Claude Code. Install it, then press Start again."
            case .waits(let why): why
            }
        }
    }

    /// Start, from the user's click only. Past the project's limit the ticket
    /// waits its turn and starts when a run in the project ends. `chosen` is
    /// a choice the user pressed for this Start ("Run on Claude Code");
    /// `confirmed` is their answer to the gate's question.
    func start(_ taskId: UUID, on chosen: HarnessChoice? = nil, confirmed: Bool = false) {
        // The machine's pipeline, unless your click was Start on this Mac.
        if !here.contains(taskId) { store().start(taskId); return }
        if let chosen { queuedChoice[taskId] = chosen }
        if confirmed { gatePassed.insert(taskId) }
        // A ticket queued, then moved to Intake or Done meanwhile, does not start.
        guard let task = store().task(taskId), here.contains(taskId) ? blockedHere(task) == nil : canStart(task) else { forget(queuedTicket: taskId); here.remove(taskId); return }
        // Its run is live, or its Start is still opening it: one run at a time.
        guard !starting.contains(taskId), !hasLiveRun(task) else { forget(queuedTicket: taskId); return }
        // A spent budget stops a Start before anything runs; Start says why.
        if let why = BoardBudget.refusal(task, board: store().board) {
            forget(queuedTicket: taskId)
            lastError = (taskId, why, nil)
            store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Did not start: \(why)", kind: .status))
            return
        }
        // Which engine, before anything runs: the one wanted, the fallback, or a wait that says why.
        let choice: HarnessChoice, switched: String?
        switch decision(for: task, on: queuedChoice[taskId]) {
        case .wait(let why, let offer):
            forget(queuedTicket: taskId)
            lastError = (taskId, why, offer)
            store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Did not start: \(why)", kind: .status))
            return
        case .run(let c, let line):
            choice = c; switched = line
        }
        // The gate's question, at the press and only once: held for the click, nothing starts or queues meanwhile.
        if !gatePassed.contains(taskId),
           case .ask(let q) = gate.check(.init(task: task, recipe: recipe(for: task), choice: choice, settings: harness().settings)) {
            forget(queuedTicket: taskId)
            gateQuestion = (taskId, q)
            return
        }
        let b = store().board
        let limit = b.project(task.projectId)?.maxRuns ?? 2
        let busy = b.tasks.filter { $0.projectId == task.projectId && $0.id != taskId && (hasLiveRun($0) || starting.contains($0.id)) }.count
        if limit > 0, busy >= limit {
            gatePassed.insert(taskId)
            if !queued.contains(taskId) {
                queued.append(taskId)
                store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Waiting for a free slot: \(busy) of \(limit) runs in this project are busy.", kind: .status))
            }
            return
        }
        forget(queuedTicket: taskId)
        starting.insert(taskId)
        Task { @MainActor in
            defer { starting.remove(taskId); here.remove(taskId) }
            do { try await launch(taskId, on: choice, switched: switched) } catch {
                lastError = (taskId, error.localizedDescription, nil)
                store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Could not start: \(error.localizedDescription)", kind: .status))
            }
        }
    }

    private func forget(queuedTicket id: UUID) {
        queued.removeAll { $0 == id }
        queuedChoice[id] = nil
        gatePassed.remove(id)
    }

    func clearError() { lastError = nil }

    // MARK: - The gate's question

    /// The question as the board's sheet shows it (`AppleStartSheet`): a view
    /// of `gateQuestion`, the ticket named as the board names it.
    var appleQuestion: AppleStartQuestion? {
        guard let held = gateQuestion, let offer = held.question.offer else { return nil }
        let ticket = store().task(held.task).map { t in [store().board.displayId(of: t), t.title].compactMap { $0 }.joined(separator: " · ") } ?? ""
        return AppleStartQuestion(taskId: held.task, ticket: ticket, reasons: held.question.reasons, offer: offer, title: held.question.title)
    }

    /// The user's click on the question: "Start on Apple anyway" starts on
    /// what it asked about (the ticket notes it looked big); "Run on Claude
    /// Code" starts this Start on the offer, a switch the user made, recorded
    /// on the run and the ticket's Start comment. The ticket's own engine is
    /// left as it was.
    func answerGateQuestion(anyway: Bool) {
        guard let held = gateQuestion else { return }
        gateQuestion = nil
        guard let pick = anyway ? held.question.anyway : held.question.offer else { return }
        start(held.task, on: pick, confirmed: true)
    }

    /// The gate's question was put away without an answer: nothing starts.
    func clearGateQuestion() {
        if let held = gateQuestion { here.remove(held.task) }
        gateQuestion = nil
    }

    /// What a run is started with on its choice: a model, mode and effort
    /// are kept only for the CLI they were picked for (a Claude recipe
    /// switched to Codex runs on Codex's defaults), and a · API choice runs
    /// the model its key was set up with unless the ticket or project picked one.
    nonisolated static func flags(task: BoardTask, project: BoardProject?, recipe: HarnessRecipe, choice: HarnessChoice,
                                  settings: HarnessSettings) -> (model: String?, mode: String?, effort: String?) {
        guard let kind = choice.agentKind else { return (nil, nil, nil) }
        let same = kind == recipe.agent.kind
        let picked = same ? (task.model ?? project?.model) : nil
        let keyModel = choice.usesKey ? choice.provider.flatMap(settings.model(for:)) : nil
        let model = picked ?? keyModel ?? (same ? recipe.model : nil)
        return (model, same ? (task.mode ?? project?.mode ?? recipe.mode) : nil, same ? (task.effort ?? project?.effort) : nil)
    }

    /// Opens the session in the project's folder with the ticket's variables,
    /// on its engine choice (`chosen`, else Start's decision), sends the
    /// recipe's first prompt, records the run and, when it switched, why.
    @discardableResult
    func launch(_ taskId: UUID, on chosen: HarnessChoice? = nil, switched: String? = nil) async throws -> UUID {
        guard let task = store().task(taskId) else { throw StartError.noSuchTask }
        guard let repo = store().folder(of: task.projectId) else { throw StartError.noFolder }
        let b = store().board
        let recipe = catalog.recipe(b.project(task.projectId)?.harnessId, user: b.harnesses)
        // Its own worktree beside the repository, when the project's setting asks (Labs: Session tools).
        var folder = repo
        var worktree: RunFolder.Worktree? = nil
        if wantsWorktree(task) {
            let w = RunFolder.worktree(repo: repo, key: b.displayId(of: task), task: task, jiraPattern: worktrees.jiraPattern(task),
                                       branches: await worktrees.branches(repo), exists: worktrees.exists)
            try await worktrees.add(w)
            folder = w.folder
            worktree = w
        }
        let choice: HarnessChoice, line: String?
        if let chosen { (choice, line) = (chosen, switched) } else {
            switch decision(for: task) {
            case .run(let c, let l): (choice, line) = (c, l)
            case .wait(let why, _): throw StartError.waits(why)
            }
        }
        // A Claude Code plugin is checked only where it can run: on Claude Code.
        if choice.engine == .claude, let needed = recipe.needsPlugin, !catalog.installedPlugins.isEmpty, !catalog.installedPlugins.contains(needed) {
            throw StartError.needsPlugin(needed)
        }
        let project = b.project(task.projectId)
        let token = UUID().uuidString
        var env = ["LUNA_TASK": task.id.uuidString, "LUNA_TASK_TOKEN": token]
        if let id = b.displayId(of: task) { env["LUNA_TICKET"] = id }
        // The machine's draft is worked as Build's: a session takes the whole of it.
        var prompted = task
        if b.machine != nil { prompted.columnId = BoardStage.build.rawValue }
        let prompt = HarnessPrompt.start(recipe, task: prompted, board: b, folder: folder)
        let id: UUID
        let kind: AgentKind
        var looksBig: String? = nil
        if let cli = choice.agentKind {
            kind = cli
            let f = Self.flags(task: task, project: project, recipe: recipe, choice: choice, settings: harness().settings)
            id = try await sessions.open(kind: cli, cwd: folder, model: f.model, mode: f.mode, environment: env, harness: choice)
            if let effort = f.effort { try? await sessions.setEffort(effort, for: id) }
        } else {
            // Apple Intelligence: its own runner on this Mac, an ordinary session of kind `.apple`.
            // One model, its own three modes read from the CLI's words, no effort; no key and no
            // billing (no `harness`), so nothing of it is ever spent or rests.
            kind = .apple
            let wanted = task.mode ?? project?.mode ?? recipe.mode
            id = try await sessions.open(kind: .apple, cwd: folder, mode: AppleEditPolicy.of(mode: wanted ?? "default").mode, environment: env)
            // A big ticket reaching here was started anyway: by the setting, or by the question's click.
            switch AppleStartGate.decide(task: task, recipe: recipe, settings: harness().settings) {
            case .startNoting(let reasons), .ask(let reasons, _): looksBig = AppleStartGate.note(reasons)
            case .start: break
            }
        }
        // The machine's ticket is this session's before it is sent anything: another may hold it.
        if b.machine != nil, let machine {
            do { try await machine.claim(taskId, id, kind) } catch {
                sessions.close(id)
                throw error
            }
        }
        tokens[token] = (taskId, id)
        store().edit(taskId) { t in
            var run = BoardRun(id: id, agentSessionId: nil, kind: kind, startedAt: Date(), harnessId: recipe.id, state: .working, deviceId: device)
            run.engine = choice
            run.worktree = worktree?.folder.path
            t.runs.append(run)
            t.agent = kind
            var how = recipe.name
            if choice != HarnessChoice(agent: recipe.agent.kind) { how += " on \(choice.name)" }
            t.comments.append(BoardComment(author: .luna, name: "Luna", body: "You pressed Start · \(how)", kind: .status, runId: id))
            if let line { t.comments.append(BoardComment(author: .luna, name: "Luna", body: line, kind: .status, runId: id)) }
            if let worktree, let place = RunFolder.line(.worktree(worktree)) {
                t.comments.append(BoardComment(author: .luna, name: "Luna", body: "Working in \(place), on \(worktree.branch)", kind: .status, runId: id))
            }
            if let looksBig { t.comments.append(BoardComment(author: .luna, name: "Luna", body: looksBig, kind: .status, runId: id)) }
        }
        try await sessions.send(prompt, to: id)
        return id
    }

    // MARK: - Your reply

    /// A comment on the ticket; with `send`, the run's next prompt as well,
    /// through the recipe's reply template. A run whose session is gone is
    /// resumed by its agent's id first.
    func reply(to taskId: UUID, _ text: String, send: Bool) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, let task = store().task(taskId) else { return }
        let run = task.runs.last
        store().comment(on: taskId, BoardComment(author: .you, body: body, kind: send ? .answer : .note, runId: send ? run?.id : nil))
        guard send, let run else { return }
        // A project's month spent: kept as a note, not sent.
        if let why = BoardBudget.refusal(task, board: store().board) {
            store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Not sent: \(why)", kind: .status))
            return
        }
        // Its key rests at its monthly limit: the next turn doesn't start on it.
        if let engine = run.engine, let resting = HarnessStart.restingLine(engine, harness()) {
            store().comment(on: taskId, BoardComment(author: .luna, name: "Luna",
                                                     body: "Not sent: \(resting). Start it again to run on another engine.", kind: .status))
            return
        }
        let recipe = catalog.recipe(run.harnessId, user: store().board.harnesses)
        let prompt = HarnessPrompt.reply(recipe, comment: body)
        Task { @MainActor in
            do {
                if session(run.id) != nil {
                    try await sessions.send(prompt, to: run.id)
                } else if let agentId = run.agentSessionId,
                          let folder = run.worktree.map({ URL(fileURLWithPath: $0) }) ?? store().folder(of: task.projectId) {
                    let token = UUID().uuidString
                    let engine = run.engine.flatMap { $0.agentKind == run.kind ? $0 : nil }
                    let id = try await sessions.open(kind: run.kind, cwd: folder, resume: agentId,
                                                     environment: ["LUNA_TASK": task.id.uuidString, "LUNA_TASK_TOKEN": token], harness: engine)
                    tokens[token] = (taskId, id)
                    store().edit(taskId) { t in
                        var next = BoardRun(id: id, agentSessionId: agentId, kind: run.kind, startedAt: Date(),
                                            harnessId: run.harnessId, state: .working, deviceId: device)
                        // Apple's run has no CLI to bill (`engine` is nil there) but stays Apple's.
                        next.engine = run.kind == .apple ? .apple : engine
                        next.worktree = run.worktree
                        t.runs.append(next)
                    }
                    try await sessions.send(prompt, to: id)
                }
                setState(taskId, .working, reason: nil)
            } catch {
                store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Could not send it: \(error.localizedDescription)", kind: .status))
            }
        }
    }

    /// Stops the ticket's run: the session is interrupted and closed, and
    /// its slot goes to the next ticket waiting in the project.
    func stop(_ taskId: UUID) {
        guard let task = store().task(taskId), let run = task.runs.last else { return }
        queued.removeAll { $0 == taskId }
        close(run.id, freeing: task.projectId)
        setState(taskId, .stopped, reason: nil)
        store().comment(on: taskId, BoardComment(author: .you, body: "Stopped the run", kind: .status, runId: run.id))
    }

    /// This Mac's session on a ticket, for a hand-over: whose it is, and how it is stopped before the machine is asked.
    func here(on taskId: UUID) -> TicketVerbs.Here? {
        guard let task = store().task(taskId), let live = liveSession(for: task), hasLiveRun(task) else { return nil }
        return .init(session: live.id) { [weak self] in
            guard let self else { return }
            queued.removeAll { $0 == taskId }
            await sessions.interrupt(live.id)
            sessions.close(live.id)
            // Not told to the machine: the hand-over is what it hears.
            store().edit(taskId) { t in
                guard let i = t.runs.firstIndex(where: { $0.id == live.id }) else { return }
                t.runs[i].state = .stopped
                t.runs[i].waitingReason = nil
                t.runs[i].endedAt = t.runs[i].endedAt ?? Date()
            }
            freeSlot(in: task.projectId)
        }
    }

    /// Deletes tickets, your click: a live run is stopped and a place in the
    /// queue dropped first, so nothing runs for a ticket that is gone.
    func delete(_ ids: [UUID]) {
        for id in ids {
            queued.removeAll { $0 == id }
            if let t = store().task(id), hasLiveRun(t), let s = liveSession(for: t) { close(s.id, freeing: t.projectId) }
        }
        store().delete(ids)
    }

    private func close(_ session: UUID, freeing project: UUID?) {
        Task { @MainActor in
            await sessions.interrupt(session)
            sessions.close(session)
            freeSlot(in: project)
        }
    }

    /// The run is over because the ticket is: its PR merged, or it was completed.
    func finish(_ taskId: UUID, reason: String) {
        guard let task = store().task(taskId), let run = task.runs.last, BoardLogic.isOpen(run.state) else { return }
        setState(taskId, .done, reason: nil)
        store().comment(on: taskId, BoardComment(author: .luna, name: "Luna", body: "Run done: \(reason)", kind: .status, runId: run.id))
    }

    /// The waiting gate starts when a run first waits on you, and stops when it doesn't.
    nonisolated static func markWaiting(_ run: inout BoardRun, waiting: Bool) {
        if waiting { run.waitingSince = run.waitingSince ?? Date() } else { run.waitingSince = nil }
    }

    // MARK: - Budgets

    /// A turn ended: what it cost goes on its run. The machine holds its own tickets to their budgets.
    func recordSpend(_ usd: Double, on taskId: UUID, run: UUID, now: Date = Date()) {
        store().edit(taskId) { t in
            guard let i = t.runs.lastIndex(where: { $0.id == run }) else { return }
            t.runs[i].spend.append(BoardSpend(at: now, usd: usd))
        }
    }

    private func setState(_ taskId: UUID, _ state: RunState, reason: String?) {
        store().edit(taskId) { t in
            guard let i = t.runs.indices.last else { return }
            Self.markWaiting(&t.runs[i], waiting: BoardLogic.isWaitingOnYou(state))
            t.runs[i].state = state
            t.runs[i].waitingReason = BoardLogic.isWaitingOnYou(state) ? reason : nil
            if !BoardLogic.isOpen(state) { t.runs[i].endedAt = t.runs[i].endedAt ?? Date() }
        }
        tell(taskId)
    }

    /// What its session has to say, told to the machine that keeps the ticket.
    private func tell(_ taskId: UUID, summary: String? = nil) {
        guard let machine, let task = store().task(taskId), let run = task.runs.last, task.machine?.session?.id == MachineBoardMap.wire(run.id) else { return }
        machine.told(taskId, run, summary)
    }

    // MARK: - What the session says

    /// A run's session changed status. A held approval or question frames the
    /// ticket; the end of a turn posts where things stand (unless the harness
    /// already said); an ended session ends the run and frees its slot.
    /// A run's session closed from the window: it holds no slot any more, so the next ticket waiting in its project starts.
    private func sessionClosed(_ session: AgentSession) {
        guard let task = task(forSession: session.id) else { return }
        freeSlot(in: task.projectId)
    }

    private func sessionChanged(_ session: AgentSession, from before: AgentStatus) {
        guard let task = task(forSession: session.id), task.runs.last?.id == session.id else { return }
        let run = task.runs.last!
        if run.agentSessionId == nil, let agentId = session.agentSessionId {
            store().edit(task.id) { t in if let i = t.runs.indices.last { t.runs[i].agentSessionId = agentId } }
        }
        switch session.status {
        case .approval:
            let what = app.pendingApproval.flatMap { $0.sessionId == session.agentSessionId ? $0.command : nil }
                ?? session.pendingApproval?.detail
            setState(task.id, .waitingOnYou, reason: what.map { "Wants to run \($0)" } ?? "Needs your approval")
        case .question:
            let q = app.pendingQuestion.flatMap { $0.sessionId == session.agentSessionId ? $0.items.first?.question : nil }
            setState(task.id, .waitingOnYou, reason: q ?? "Has a question")
            store().comment(on: task.id, BoardComment(author: .agent, name: recipe(for: task).name, body: q ?? "Has a question.", kind: .question, runId: run.id))
        case .idle:
            guard before == .working || before == .approval || before == .question else { break }
            // A · API run's turn costs what its CLI reported, or its tokens at Luna's rates (Codex).
            let cost = run.engine?.usesKey == true
                ? session.lastTurn.flatMap { HarnessSpendMeter.cost($0, kind: session.kind, model: session.model ?? session.chosenModel) }
                : session.lastTurn?.costUSD
            if let cost, cost > 0 { recordSpend(cost, on: task.id, run: run.id) }
            if !commented.contains(run.id), let reply = session.messages.last(where: { $0.role == .assistant })?.text,
               !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                store().comment(on: task.id, BoardComment(author: .agent, name: recipe(for: task).name,
                                                          body: Self.cut(reply), kind: .summary, runId: run.id))
                tell(task.id, summary: Self.cut(reply))
            }
            commented.remove(run.id)
            if BoardLogic.isWaitingOnYou(run.state) { setState(task.id, .working, reason: nil) }
            // Between turns a run holds no slot: the next ticket waiting in the project starts.
            freeSlot(in: task.projectId)
        case .working, .starting:
            if BoardLogic.isWaitingOnYou(run.state) { setState(task.id, .working, reason: nil) }
        case .failed(let why):
            setState(task.id, .failed, reason: nil)
            store().comment(on: task.id, BoardComment(author: .luna, name: "Luna", body: "The run failed: \(why)", kind: .status, runId: run.id))
            freeSlot(in: task.projectId)
        case .ended:
            if BoardLogic.isOpen(run.state) { setState(task.id, run.state == .done ? .done : .stopped, reason: nil) }
            freeSlot(in: task.projectId)
        }
    }

    /// The next queued ticket in the project starts: the most pressing, then
    /// the first queued. `start` checks the limit again, so a busy project keeps it waiting.
    private func freeSlot(in project: UUID?) {
        let waiting = queued.enumerated().compactMap { i, id in store().task(id).flatMap { $0.projectId == project ? (i, $0) : nil } }
        guard let next = waiting.max(by: { ($0.1.effectivePriority.bars, -$0.0) < ($1.1.effectivePriority.bars, -$1.0) })?.1.id else { return }
        start(next)
    }

    /// A turn's reply, cut for a comment.
    nonisolated static func cut(_ text: String, limit: Int = 4000) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.count > limit ? String(t.prefix(limit - 1)) + "…" : t
    }

    // MARK: - What the harness says

    /// A report from a run's agent or harness: the luna mod's tools, or the
    /// socket's `/v1/tasks` routes. Only for the ticket the token was given to.
    enum Report: Equatable, Sendable {
        case comment(String)
        case status(RunState, reason: String?, phase: String?)
        case check(Int, done: Bool)
    }

    enum ReportError: Error, Equatable {
        case unknownToken, noSuchTask, badValue(String)
    }

    /// The ticket the token speaks for, as a harness reads it.
    func read(token: String, task id: String) throws -> [String: Any] {
        let (task, _) = try resolve(token: token, task: id)
        return read(task)
    }

    /// A ticket as a harness reads it.
    func read(_ task: BoardTask) -> [String: Any] {
        let b = store().board
        return [
            "id": b.displayId(of: task) ?? task.id.uuidString,
            "title": task.title,
            "notes": task.brief,
            "description": task.brief,
            "acceptance": task.acceptance.map { ["text": $0.text, "done": $0.done] },
            "subtasks": task.checklist.map { ["text": $0.text, "done": $0.done] },
            "comments": task.comments.suffix(20).map { ["author": $0.author.rawValue, "body": $0.body, "at": ISO8601DateFormatter().string(from: $0.at)] },
            "project": b.project(task.projectId)?.name ?? "",
        ]
    }

    func report(token: String, task id: String, _ report: Report) throws {
        let (task, run) = try resolve(token: token, task: id)
        // The machine's ticket: only while it is this run's, and not while it is being handed over.
        if task.machine != nil, machine != nil {
            guard held(by: run)?.id == task.id else { throw ReportError.badValue("This session doesn't hold that ticket any more.") }
            guard !isHandingOver(task.id) else { throw ReportError.badValue("The ticket is being handed over: nothing more is written into it.") }
            // A tick is the session's, and said to be, as its tool's is.
            if case .check(let index, let done) = report {
                if let why = store().readOnly { throw ReportError.badValue(why) }
                guard task.checklist.indices.contains(index) else { throw ReportError.badValue("no subtask \(index)") }
                machine?.check(task.id, run, task.checklist[index].id, done)
                return
            }
        }
        try self.report(task, run: run, report)
    }

    /// The same, of the run whose ticket it is.
    func report(_ task: BoardTask, run: UUID, _ report: Report) throws {
        let name = recipe(for: task).name
        switch report {
        case .comment(let body):
            let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { throw ReportError.badValue("comment is empty") }
            commented.insert(run)
            store().comment(on: task.id, BoardComment(author: .agent, name: name, body: Self.cut(text, limit: 8000), kind: .summary, runId: run))
        case .status(let state, let reason, let phase):
            let phases = recipe(for: task).phases
            store().edit(task.id) { t in
                guard let i = t.runs.lastIndex(where: { $0.id == run }) else { return }
                Self.markWaiting(&t.runs[i], waiting: BoardLogic.isWaitingOnYou(state))
                t.runs[i].state = state
                t.runs[i].waitingReason = BoardLogic.isWaitingOnYou(state) ? reason : nil
                if let phase {
                    t.runs[i].phase = phase
                    t.runs[i].phaseIndex = phases.firstIndex(of: phase).map { $0 + 1 }
                    t.runs[i].totalPhases = phases.isEmpty ? nil : phases.count
                }
                if !BoardLogic.isOpen(state) { t.runs[i].endedAt = Date() }
            }
            var line = state.label
            if let phase { line += " · \(phase)" }
            if let reason, !reason.isEmpty { line += ": \(reason)" }
            store().comment(on: task.id, BoardComment(author: .agent, name: name, body: line, kind: .status, runId: run))
            tell(task.id, summary: line)
        case .check(let index, let done):
            guard task.checklist.indices.contains(index) else { throw ReportError.badValue("no subtask \(index)") }
            store().edit(task.id) { $0.checklist[index].done = done }
        }
    }

    private func resolve(token: String, task id: String) throws -> (BoardTask, UUID) {
        guard let bound = tokens[token] else { throw ReportError.unknownToken }
        guard let task = store().task(bound.task) else { throw ReportError.noSuchTask }
        // The ticket named must be the token's own: by its id, or as "LUNA-14".
        guard task.id.uuidString == id || store().board.displayId(of: task) == id else { throw ReportError.noSuchTask }
        return (task, bound.run)
    }

    // MARK: - A session that was here first (the machine's board)

    enum BindError: LocalizedError, Equatable {
        case notTheMachines, noSession, gone, other(String), refused(String)
        var errorDescription: String? {
            switch self {
            case .notTheMachines: "The Harness doesn't keep the board here, so there is no ticket to bind."
            case .noSession: "Only a Claude Code or Codex session Luna runs can work a ticket."
            case .gone: "The Harness doesn't have this ticket."
            case .other(let name): "This session already works \(name): hand it off first."
            case .refused(let why): why
            }
        }
    }

    /// The ticket the machine says a session holds.
    func held(by session: UUID) -> BoardTask? {
        let id = MachineBoardMap.wire(session)
        return store().board.tasks.first { $0.machine?.session?.id == id }
    }

    /// Why a session can't take a ticket; nil when it can.
    func blockedBinding(_ taskId: UUID, session id: UUID) -> BindError? {
        guard store().board.machine != nil, machine != nil else { return .notTheMachines }
        guard let s = session(id), s.sideOf == nil, [.claudeCode, .codex].contains(s.kind) else { return .noSession }
        if let mine = held(by: id) { return mine.id == taskId ? nil : .other(StartWork.name(mine, board: store().board)) }
        return blockedTaking(taskId)
    }

    /// Why no session can take it now, whichever it is.
    func blockedTaking(_ taskId: UUID) -> BindError? {
        guard let state = store().board.machine, machine != nil else { return .notTheMachines }
        guard let facts = store().task(taskId)?.machine else { return .gone }
        if let why = state.readOnly { return .refused(why) }
        if let holder = facts.session { return .refused("Another session holds it (\(holder.agent)). One session works a ticket at a time.") }
        guard let action = facts.action("take_session") else { return .refused("The Harness didn't say whether a session may work it.") }
        return action.allowed ? nil : .refused(action.reason ?? "The Harness doesn't allow it.")
    }

    /// Binds a ticket to a session already open: your words named it, or your
    /// click took its card. The machine says whose it is before anything here does.
    func bind(_ taskId: UUID, to id: UUID) async throws {
        if let blocked = blockedBinding(taskId, session: id) { throw blocked }
        guard held(by: id) == nil, let machine, let s = session(id) else { return }
        try await machine.claim(taskId, id, s.kind)
        store().edit(taskId) { t in
            guard !t.runs.contains(where: { $0.id == id }) else { return }
            var run = BoardRun(id: id, agentSessionId: s.agentSessionId, kind: s.kind, startedAt: Date(), state: .working, deviceId: device)
            run.engine = s.harness
            t.runs.append(run)
            t.agent = s.kind
            t.comments.append(BoardComment(author: .luna, name: "Luna", body: "Worked in the session “\(s.title)”", kind: .status, runId: id))
        }
    }

    /// The pull request a bound session opened, told to the machine.
    func reportPull(_ taskId: UUID, run: UUID, repo: String, number: Int, branch: String) {
        machine?.pull(taskId, run, repo, number, branch)
    }

    /// Hands a bound session's ticket to the machine's pipeline, from your
    /// click on its card: the binding ends there and the pipeline starts.
    func handOff(_ taskId: UUID, from id: UUID, branch: String?, note: String?, seq: Int) async throws {
        guard let machine else { throw BindError.notTheMachines }
        guard held(by: id)?.id == taskId else { throw BindError.refused("This session doesn't hold that ticket any more.") }
        if let why = store().board.machine?.readOnly { throw BindError.refused(why) }
        // As it was read, or not at all.
        guard store().tickets?.version(of: MachineBoardMap.wire(taskId)) == seq else { throw BindError.refused("The ticket changed since it was read.") }
        try await machine.handOff(taskId, id, branch, note)
        store().edit(taskId) { t in
            guard let i = t.runs.lastIndex(where: { $0.id == id }) else { return }
            t.runs[i].state = .done
            t.runs[i].waitingReason = nil
            t.runs[i].endedAt = t.runs[i].endedAt ?? Date()
        }
    }

    /// A session the user wants tracked: a ticket in the folder's project,
    /// titled by the session, the run linked.
    @discardableResult
    func saveAsTask(session: AgentSession) -> BoardTask {
        let s = store()
        let project = s.projectId(at: session.cwd)
        let first = session.messages.first { $0.role == .user }?.text ?? ""
        let task = s.addTask(title: session.title, brief: first, project: project, agent: session.kind,
                             model: session.chosenModel, mode: session.mode, effort: session.effort, source: .board)
        s.edit(task.id) { t in
            t.runs.append(BoardRun(id: session.id, agentSessionId: session.agentSessionId, kind: session.kind, startedAt: session.lastActivity,
                                   state: .working, deviceId: device))
            t.comments.append(BoardComment(author: .you, body: "Saved the session as a ticket", kind: .status, runId: session.id))
        }
        return s.task(task.id) ?? task
    }
}

/// What the Luna machine hears of a session working one of its tickets: that
/// it takes it, and what it has to say after (told through the outbox).
struct RunMachine {
    /// Throws what the machine refuses (another session holds it): the run doesn't start.
    var claim: @MainActor (_ task: UUID, _ run: UUID, _ kind: AgentKind) async throws -> Void
    var told: @MainActor (_ task: UUID, _ run: BoardRun, _ summary: String?) -> Void
    /// The pull request a session opened, "host/owner/name", its number and the branch it is on.
    var pull: @MainActor (_ task: UUID, _ run: UUID, _ repo: String, _ number: Int, _ branch: String) -> Void = { _, _, _, _, _ in }
    /// A step ticked by the session, marked as its own.
    var check: @MainActor (_ task: UUID, _ run: UUID, _ step: UUID, _ done: Bool) -> Void = { _, _, _, _ in }
    /// The session gives its ticket to the pipeline, as itself: never by force.
    var handOff: @MainActor (_ task: UUID, _ run: UUID, _ branch: String?, _ note: String?) async throws -> Void = { _, _, _, _ in throw RunController.BindError.notTheMachines }
}

/// Where `RunController` makes a run's own worktree: the flag, git's
/// branches and folders, `git worktree add` through `ComposerGit`, and a
/// linked ticket's Jira branch pattern. Live, it never runs in the test host
/// or the App Store build; a test hands in its own.
struct RunWorktrees {
    var enabled: @MainActor () -> Bool
    var branches: (URL) async -> [String]
    var exists: (URL) -> Bool
    var add: (RunFolder.Worktree) async throws -> Void
    var jiraPattern: @MainActor (BoardTask) -> String?

    @MainActor static var live: RunWorktrees { live() }

    @MainActor static func live(flags: FeatureFlags = .shared, jira: JiraStore = .shared) -> RunWorktrees {
        #if APPSTORE
        let direct = false
        #else
        let direct = true
        #endif
        return RunWorktrees(
            enabled: { RunFolder.enabled(flag: flags.isOn(.sessionsPro), testHost: HookServer.isTestHost, direct: direct) },
            branches: { await ComposerGit.branches($0) },
            exists: { FileManager.default.fileExists(atPath: $0.path) },
            add: { w in try await ComposerGit.run(w.args, in: w.repo) },
            jiraPattern: { t in
                guard t.jira != nil, let p = t.projectId else { return nil }
                return jira.settings(for: p).branch
            })
    }

    /// Never: the run stays in the project's folder.
    static var off: RunWorktrees { RunWorktrees(enabled: { false }, branches: { _ in [] }, exists: { _ in false }, add: { _ in }, jiraPattern: { _ in nil }) }
}
