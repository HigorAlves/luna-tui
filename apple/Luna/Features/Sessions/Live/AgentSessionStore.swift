import Foundation
import LunaCore
import Observation
import BuddyEngine

/// Every session Luna started, and the transports behind them. Views read
/// `sessions`; nothing else holds transport state.
@MainActor
@Observable
final class AgentSessionStore {
    /// kind, folder, resume id, model, mode.
    typealias Factory = @MainActor (AgentKind, URL, String?, String?, String) -> AgentTransport

    static let shared = AgentSessionStore()

    /// Written by the collaborators beside it (`SessionSender`, `SessionEventReducer`), nowhere else.
    var sessions: [AgentSession] = []
    /// Closed sessions kept with Restore (Labs: Session tools), newest closed
    /// first: none of them runs, counts or shows outside Previous.
    var previous: [SavedSession] { previousStore.list }
    @ObservationIgnored let previousStore: PreviousSessionsStore
    /// Working sessions gone quiet (`StallWatch`, Labs: Session tools): its own
    /// property, so Needs you follows it without reading `sessions` per beat.
    var quiet: [UUID: StallWatch.Quiet] = [:]
    /// Each session's last event, and each working session's one-shot wait for quiet.
    @ObservationIgnored let stalls: StallTimers
    /// Each armed send's one-shot wait; none in the test host unless a test asks.
    @ObservationIgnored let armedWaits: ArmedSends
    @ObservationIgnored var transports: [UUID: AgentTransport] = [:]
    @ObservationIgnored var readers: [UUID: Task<Void, Never>] = [:]
    /// A resting session's agent starting again: one per session, awaited by
    /// every message sent meanwhile, so two quick sends never start two.
    @ObservationIgnored private var wakes: [UUID: Task<AgentTransport?, Error>] = [:]
    /// The send path, and what a transport says read into a session: the facade's collaborators.
    @ObservationIgnored private(set) lazy var sender = SessionSender(store: self)
    @ObservationIgnored private(set) lazy var reducer = SessionEventReducer(store: self)
    /// The session the window shows: a turn ending there is not unread.
    @ObservationIgnored var viewing: UUID?
    /// `HookServer`'s whole queue, as the sessions' cards and states read it.
    @ObservationIgnored let held: HookServer.HeldRequests
    @ObservationIgnored let makeTransport: Factory
    /// Told each time a session's status changes, with the one it had: the
    /// board follows its runs through this, never by watching `sessions`.
    @ObservationIgnored var onStatusChange: ((AgentSession, AgentStatus) -> Void)?
    /// Told when a session is closed from the window: no status change says so,
    /// and the board's Start queue frees the slot it held.
    @ObservationIgnored var onClosed: ((AgentSession) -> Void)?
    /// A session deleted for good (Delete for good, a close with Previous off, a purge at launch):
    /// its Live pages go with it. Nowhere in the test host.
    var onDeleted: ((UUID) -> Void)? {
        get { previousStore.onDeleted }
        set { previousStore.onDeleted = newValue }
    }
    /// A turn on a · API key ended: what it cost, for the key's month
    /// (`HarnessSetup.recordTurn`, its 80/90/100 % said through `PlanSay`).
    /// Nowhere in the test host.
    @ObservationIgnored var onKeySpend: ((AssistantProvider, Double) -> Void)?
    /// A subscription session said it hit its plan's usage limit (until when),
    /// or a turn on it went through: Start's fallback reads it (`HarnessSetup.limits`).
    @ObservationIgnored var onSubscriptionLimit: ((AssistantProvider, Date?) -> Void)?
    @ObservationIgnored var onSubscriptionTurn: ((AssistantProvider) -> Void)?
    /// Others told of the same two things (Git follows its agents this way,
    /// the board keeps `onStatusChange` and `onClosed`).
    @ObservationIgnored private var statusWatchers: [(AgentSession, AgentStatus) -> Void] = []
    @ObservationIgnored private var closeWatchers: [(AgentSession) -> Void] = []

    func watch(status: @escaping (AgentSession, AgentStatus) -> Void, closed: @escaping (AgentSession) -> Void) {
        statusWatchers.append(status)
        closeWatchers.append(closed)
    }

    func statusChanged(_ session: AgentSession, from before: AgentStatus) {
        // A turn starting: noted, and an armed close waits for its end instead.
        if session.status == .working, before != .working, let i = index(session.id) {
            sessions[i].turnStartedAt = Date()
            autoCloses.cancel(session.id)
        }
        if session.closesWhenDone, before == .working || before == .approval || before == .question, !session.isBusy {
            armAutoClose(session.id)
        }
        // Waiting on you: off its snooze and out of the parked fold.
        if [.approval, .question].contains(session.status), session.snoozedUntil != nil || session.parked, let i = index(session.id) {
            sessions[i].snoozedUntil = nil
            sessions[i].parked = false
            keep(session.id)
        }
        followStall(session.id)
        // A coordinator free again: the reports that waited are its next message.
        if session.leads, !session.isBusy { deliverReports(session.id) }
        // Send when this one finishes: its turn ended.
        if [.working, .approval, .question].contains(before), session.status == .idle {
            for s in sessions where s.armed?.after == session.id { if let a = s.armed { fireArmed(a, in: s.id) } }
        }
        onStatusChange?(session, before)
        for w in statusWatchers { w(session, before) }
    }

    /// How often a reply being streamed reaches `sessions`. Claude hands a
    /// reply over a few characters at a time, and every piece was a change
    /// of `sessions`: the window, the board and the sidebar re-read
    /// themselves for each. The pieces gather for a beat and land as one;
    /// thirty a second reads as typing, and costs a thirtieth as much.
    static let streamBeat: TimeInterval = SessionStreamer.beat
    /// The pieces gathered since the last beat, by session, and the beat to come.
    @ObservationIgnored let streamer: SessionStreamer
    /// What each Claude session has told the notch: its process has no hook.
    @ObservationIgnored var notches: [UUID: RunNotch] = [:]
    /// Where those notes go; nowhere in the test host, which shares the notch.
    @ObservationIgnored var tellNotch: ((RunNotch.Note) -> Void)?
    /// An MCP form the notch's question card can carry is held there too
    /// (`HookServer`'s queue); whichever surface answers first wins.
    @ObservationIgnored var holdForm: ((_ payload: [String: Any], HookServer.StreamReply) -> UUID?)?
    @ObservationIgnored var releaseForm: (UUID) -> Void = { _ in }
    /// The user's answer to a request relayed in a coordinator's chat, through the one decision path.
    func decide(_ decision: HookServer.Decision, for id: UUID) { hooks.decide(decision, for: id) }
    func answerQuestion(_ answer: String, for id: String) { hooks.answerQuestion(answer, for: id) }
    /// The flags this store reads (Session tools), handed in once.
    @ObservationIgnored let flags: FeatureFlags
    @ObservationIgnored private let hooks: HookServer
    /// The next turn's process, started early (Settings → Sessions drops them).
    @ObservationIgnored let warmPool: ClaudeWarmPool
    /// The collaborators the session code reads through the store: the models each CLI offers, the notch's state, each session's git.
    @ObservationIgnored let modelCatalog: AgentCatalog
    @ObservationIgnored let island: IslandState
    @ObservationIgnored let gitContext: SessionGitContext
    /// The notch's hold of each session's form.
    @ObservationIgnored private var formHolds: [UUID: UUID] = [:]

    /// Where sessions are kept between launches; none in the test host.
    @ObservationIgnored let archive: SessionArchive?
    /// Claude Code's transcripts, for the names in them; none in the test host.
    @ObservationIgnored let titles: ClaudeTitles?

    /// Close keeps the session in Previous (Labs: Session tools); off, Close deletes it as it always did.
    @ObservationIgnored let keepsClosed: @MainActor () -> Bool
    /// A new session closes its folder's empty ones (Settings → Sessions, off by default).
    @ObservationIgnored let closesEmpty: @MainActor () -> Bool
    @ObservationIgnored let autoCloseDelay: Duration
    /// Each armed session's wait after its turn: a new turn or closing cancels it.
    @ObservationIgnored let autoCloses = KeyedTasks()
    /// The secrets the user gave sessions, each its own Keychain item.
    @ObservationIgnored let secrets: SessionSecrets

    init(makeTransport: @escaping Factory = AgentSessionStore.defaultFactory,
         archive: SessionArchive? = HookServer.isTestHost ? nil : .shared,
         held: HookServer.HeldRequests? = nil,
         titles: ClaudeTitles? = HookServer.isTestHost ? nil : .live,
         keepsClosed: (@MainActor () -> Bool)? = nil,
         keepDays: @MainActor () -> Int? = { SessionsSettings.previousKeepDays() },
         closesEmpty: @escaping @MainActor () -> Bool = { SessionsSettings.closesEmptySessions() },
         autoCloseDelay: Duration = .seconds(AutoClose.delay),
         secrets: SessionSecrets = .shared,
         stallAfter: TimeInterval = StallWatch.quietAfter,
         armedSends: Bool = !HookServer.isTestHost,
         armedNow: @escaping () -> Date = Date.init,
         armedSleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         stallNow: @escaping () -> Date = Date.init,
         stallSleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         streamSleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         flags: FeatureFlags = .shared, hooks: HookServer = .shared, harness: HarnessSetup = .shared, say: @escaping @MainActor () -> PlanSay = { .shared },
         modelCatalog: AgentCatalog = .shared, island: IslandState = .shared, gitContext: SessionGitContext = .shared, warmPool: ClaudeWarmPool = .shared) {
        self.flags = flags
        self.hooks = hooks
        self.warmPool = warmPool
        self.modelCatalog = modelCatalog
        self.island = island
        self.gitContext = gitContext
        let keepsClosed = keepsClosed ?? { flags.isOn(.sessionsPro) }
        self.makeTransport = makeTransport
        self.archive = archive
        self.held = held ?? hooks.held
        self.titles = titles
        self.keepsClosed = keepsClosed
        self.closesEmpty = closesEmpty
        self.autoCloseDelay = autoCloseDelay
        self.secrets = secrets
        self.stalls = StallTimers(after: stallAfter, now: stallNow, sleep: stallSleep)
        self.armedWaits = ArmedSends(enabled: armedSends, now: armedNow, sleep: armedSleep)
        self.streamer = SessionStreamer(sleep: streamSleep)
        // Saved chats come back at rest: no process until their next message.
        let saved = archive?.load() ?? []
        sessions = saved.filter { $0.closedAt == nil }.compactMap { $0.restored(catalog: modelCatalog) }
        // Kept past what Settings → Sessions says: gone at launch (`PreviousSessionsStore`).
        previousStore = PreviousSessionsStore(archive: archive, closed: saved.filter { $0.closedAt != nil },
                                              keepsClosed: keepsClosed(), keepDays: keepDays())
        if !HookServer.isTestHost {
            onKeySpend = { provider, usd in if let nudge = harness.recordTurn(usd, for: provider) { say().say(nudge) } }
            onSubscriptionLimit = { provider, until in harness.noteLimit(provider, until: until) }
            onSubscriptionTurn = { provider in harness.clearLimit(provider) }
            tellNotch = { hooks.processEvent(name: $0.name, payload: $0.fields) }
            holdForm = { hooks.processPermissionRequest(reply: .stream($1), payload: $0) }
        }
        releaseForm = { hooks.cancelStream($0) }
        watchNotch()
        // A snooze that ended while Luna was closed comes back now; the next at its time.
        wakeSnoozes()
        // A name set in the terminal while Luna was closed comes back now.
        for s in sessions { readNames(s.id) }
        // A send armed before the relaunch waits for its time again (or is skipped, said, if long past).
        for s in sessions where s.armed != nil { scheduleArmed(s.id) }
    }

    // MARK: - The notch's held requests

    /// A permission request or question `HookServer` holds for one of these
    /// sessions is that session's state too: the window shows the same card.
    /// The whole queue is read, not its head: each session its own.
    private func watchNotch() {
        withObservationTracking {
            _ = held.approvals
            _ = held.questions
            _ = held.approvedPlans
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.notchChanged()
                self?.watchNotch()
            }
        }
    }

    private func notchChanged() {
        // A plan allowed (the window's card or the notch's): its session's next turn builds.
        if !held.approvedPlans.isEmpty {
            let approved = Set(held.approvedPlans)
            held.approvedPlans = []
            for idx in sessions.indices where sessions[idx].mode == "plan" && approved.contains(sessions[idx].agentSessionId ?? "") {
                // The transport keeps its own flag for the next run: the one path that sets both.
                let id = sessions[idx].id
                sessions[idx].mode = "default"
                Task { try? await self.setMode("default", for: id) }
            }
        }
        for idx in sessions.indices {
            guard let id = sessions[idx].agentSessionId else { continue }
            let before = sessions[idx].status
            let approval = held.approvals.first { $0.sessionId == id }.map(AgentApproval.init(held:))
            if sessions[idx].pendingApproval != approval { sessions[idx].pendingApproval = approval }
            if approval != nil { sessions[idx].status = .approval }
            else if held.questions.contains(where: { $0.sessionId == id }) { sessions[idx].status = .question }
            // A form asked only in the window still waits.
            else if [.approval, .question].contains(before), sessions[idx].pendingForm == nil { sessions[idx].status = .working }
            if sessions[idx].status != before { statusChanged(sessions[idx], from: before) }
        }
    }

    /// Which transport each kind gets.
    static let defaultFactory: Factory = { kind, cwd, resume, model, mode in
        switch kind {
        case .claudeCode: ClaudeCodeTransport(cwd: cwd, resume: resume, permissionMode: mode, model: model)
        case .codex:      CodexAppServerTransport(cwd: cwd, resume: resume, model: model, sandbox: mode)
        case .apple:      AppleAgentTransport(cwd: cwd, resume: resume, mode: mode)
        case .opencode:   OpenCodeTransport(cwd: cwd, resume: resume)
        }
    }

    /// Reports waiting for each coordinator to be free, oldest first.
    @ObservationIgnored var pendingReports: [UUID: [ThreadReports.Report]] = [:]
    /// Threads that reported through `thread_report` this turn: their turn's end says nothing more.
    @ObservationIgnored var reportedThisTurn: Set<UUID> = []
    /// One one-shot sleep to the next snooze's end, set again after each change; never a poll.
    @ObservationIgnored var snoozeWake: Task<Void, Never>?
    /// Sessions open in Luna's terminal view: their composer refuses meanwhile.
    var terminals: Set<UUID> = []

    // MARK: - Lifecycle

    /// The agent can't keep a session's deny rules: it never starts without them.
    struct CannotDeny: LocalizedError {
        var errorDescription: String? { "This agent can't be kept from merging or posting: only Claude Code runs Git's jobs." }
    }

    struct IdTaken: LocalizedError {
        var errorDescription: String? { "That session is already open." }
    }

    /// The engine picked doesn't run on this agent, or its transport can't take the key.
    struct CannotBill: LocalizedError {
        let choice: HarnessChoice
        var errorDescription: String? { "\(choice.name) can't run this session." }
    }

    /// Starts a session; throws when the CLI cannot start, leaving nothing
    /// behind. `id` lets a caller name the session before it exists (Git
    /// marks its pull request as starting); `denied` are deny rules every
    /// turn starts with.
    /// `harness` is who pays (`HarnessChoice`): a · API choice's key is read
    /// from the Keychain for each of its turns' spawns, and only its own CLI
    /// gets it; nil is the CLI's sign-in.
    @discardableResult
    func open(kind: AgentKind, cwd: URL, resume: String? = nil, model: String? = nil, mode: String? = nil,
              environment: [String: String] = [:], id: UUID = UUID(), denied: [String] = [],
              harness: HarnessChoice? = nil, title: String? = nil, coordinator: UUID? = nil, leads: Bool = false) async throws -> UUID {
        guard index(id) == nil else { throw IdTaken() }
        if let harness, harness.agentKind != kind { throw CannotBill(choice: harness) }
        var session = AgentSession(id: id, kind: kind, cwd: cwd, title: title, mode: mode, agentSessionId: resume)
        session.denied = denied
        session.harness = harness
        session.leads = leads
        session.coordinator = coordinator
        // A thread's name is its title from the start: its first prompt doesn't rename it.
        if let title { session.autoTitle = title }
        let transport = makeTransport(kind, cwd, resume, model, session.mode)
        // Apple's runner has no CLI and no key: it is never asked who pays.
        guard kind == .apple || transport.setBilling(session.billing) else { transport.stop(); throw CannotBill(choice: harness ?? HarnessChoice(agent: kind)) }
        // A coordinator's or a thread's role, for the tools Luna's MCP lists it (Labs: Session tools).
        let environment = environment.merging(ThreadReports.roleEnvironment(leads: leads, coordinator: coordinator)) { $1 }
        if !environment.isEmpty { transport.setEnvironment(environment) }
        transport.setSecrets(secretLookup(id))
        guard transport.deny(denied) else { transport.stop(); throw CannotDeny() }
        transport.setAsksContext(flags.isOn(.sessionsPro))
        try await transport.start()
        session.chosenModel = model
        session.saver = TokenSaver.savedDefaults()
        session.models = kind.builtInModels
        sessions.append(session)
        attach(transport, to: session.id)
        keep(session.id)
        // A new session in a folder: its empty ones go to Previous, when asked (Labs: Session tools).
        if keepsClosed(), closesEmpty() {
            for empty in AutoClose.empties(in: cwd, except: session.id, among: sessions) { close(empty) }
        }
        return session.id
    }

    private func attach(_ transport: AgentTransport, to id: UUID) {
        // One reader per session: one it replaces stops reading, and its agent stops.
        readers[id]?.cancel()
        if let old = transports[id], old !== transport { old.stop() }
        transports[id] = transport
        readers[id] = Task { [weak self] in
            for await event in transport.events { self?.reducer.apply(event, to: id) }
        }
    }

    /// The session's agent: the live one, or (a saved or forked session) its
    /// agent started again, on its own id when it has one (Claude's session,
    /// Codex's thread). Every message sent while it starts waits for the same
    /// start. Nil when the session closed meanwhile.
    func agent(for id: UUID) async throws -> AgentTransport? {
        if let live = transports[id] { return live }
        if let waking = wakes[id] { return try await waking.value }
        guard let s = sessions.first(where: { $0.id == id }) else { return nil }
        let waking = Task { [weak self, makeTransport] () throws -> AgentTransport? in
            defer { self?.wakes[id] = nil }
            let transport = makeTransport(s.kind, s.cwd, s.agentSessionId, s.chosenModel, s.mode)
            guard s.kind == .apple || transport.setBilling(s.billing) else { transport.stop(); throw CannotBill(choice: s.harness ?? HarnessChoice(agent: s.kind)) }
            guard transport.deny(s.denied) else { transport.stop(); throw CannotDeny() }
            let role = ThreadReports.roleEnvironment(leads: s.leads, coordinator: s.coordinator)
            if !role.isEmpty { transport.setEnvironment(role) }
            if let lookup = self?.secretLookup(id) { transport.setSecrets(lookup) }
            transport.setAsksContext(self?.flags.isOn(.sessionsPro) ?? false)
            // An agent with no transcript of its own picks the conversation up from here.
            transport.carry(s.messages)
            try await transport.start()
            if let effort = s.effort { try await transport.setEffort(effort) }
            guard let self, self.index(id) != nil else { transport.stop(); return nil }
            self.attach(transport, to: id)
            return transport
        }
        wakes[id] = waking
        return try await waking.value
    }

    /// What a rename changed, for its Undo.
    struct RenameUndo: Equatable, Sendable {
        let id: UUID
        let title: String
        let renamed: Bool
    }

    /// The user's name for a session (`SessionName.clean`: trimmed, 80 at
    /// most); an empty one brings the auto name back. A Claude Code session's
    /// name goes to its transcript as `/rename` writes it. Never touches the
    /// branch, the folder or a pull request; a turn running goes on.
    @discardableResult
    func rename(_ id: UUID, to name: String) -> RenameUndo? {
        guard let idx = index(id) else { return nil }
        let s = sessions[idx]
        let undo = RenameUndo(id: id, title: s.title, renamed: s.renamed)
        guard let title = SessionName.clean(name) else {
            sessions[idx].title = s.autoTitle ?? s.title
            sessions[idx].renamed = false
            keep(id)
            return undo
        }
        guard title != s.title || !s.renamed else { return nil }
        if s.title != title {
            sessions[idx].previousTitles = (s.previousTitles.filter { $0.name != s.title && $0.name != title }
                + [SessionName.Previous(name: s.title, at: Date())]).suffix(10)
        }
        sessions[idx].title = title
        sessions[idx].renamed = true
        sessions[idx].seenCustomTitle = title
        keep(id)
        tellAgent(title, for: sessions[idx])
        return undo
    }

    /// Undo: the name, and whose it was, as before the rename.
    func undo(_ undo: RenameUndo) {
        guard let idx = index(undo.id) else { return }
        sessions[idx].title = undo.title
        sessions[idx].renamed = undo.renamed
        if undo.renamed {
            sessions[idx].seenCustomTitle = undo.title
            tellAgent(undo.title, for: sessions[idx])
        }
        keep(undo.id)
    }

    /// The name to the agent's own lists: Claude Code's transcript, as
    /// `/rename` writes it (off the main actor; none without a transcript), or
    /// Codex's thread (`thread/name/set`, its agent woken if it rests: no
    /// process until it has something to say). Apple's runner keeps no name.
    func tellAgent(_ title: String, for s: AgentSession) {
        switch s.kind {
        case .claudeCode:
            guard SessionsSettings.writesTranscriptNames(), let sessionId = s.agentSessionId, let titles else { return }
            Task.detached(priority: .utility) { titles.write(title, sessionId: sessionId) }
        case .codex:
            guard s.agentSessionId != nil else { return }
            let id = s.id
            Task { [weak self] in
                guard let agent = try? await self?.agent(for: id) else { return }
                await agent.setName(title)
            }
        default:
            break
        }
    }

    /// Claude Code's names, read at a turn's end: a `/rename` from the
    /// terminal is taken, its own name shows while the user hasn't named it,
    /// and the user's name is written again if the turn put another there.
    func readNames(_ id: UUID) {
        guard let s = sessions.first(where: { $0.id == id }), s.kind == .claudeCode,
              let sessionId = s.agentSessionId, let titles else { return }
        Task.detached(priority: .utility) { [weak self] in
            let names = titles.names(sessionId: sessionId)
            await MainActor.run { self?.apply(names, to: id) }
        }
    }

    func apply(_ names: SessionName.Names, to id: UUID) {
        guard let idx = index(id) else { return }
        let before = sessions[idx]
        if let custom = names.custom.flatMap(SessionName.clean), custom != before.seenCustomTitle {
            sessions[idx].seenCustomTitle = custom
            if custom != before.title {
                sessions[idx].previousTitles = (before.previousTitles + [SessionName.Previous(name: before.title, at: Date())]).suffix(10)
            }
            sessions[idx].title = custom
            sessions[idx].renamed = true
        } else if before.renamed, names.custom != before.title, before.seenCustomTitle == before.title {
            tellAgent(before.title, for: before)
        }
        if let ai = names.ai.flatMap(SessionName.clean) {
            sessions[idx].autoTitle = ai
            if !sessions[idx].renamed { sessions[idx].title = ai }
        }
        if sessions[idx] != before { keep(id) }
    }

    /// Saved now (a moment later, once): what the window shows survives a relaunch.
    func keep(_ id: UUID) {
        if let archive, let s = sessions.first(where: { $0.id == id }), s.sideOf == nil { archive.save(s) }
    }

    // MARK: - Side questions (Labs: Session tools)

    /// The sessions the sidebar lists: every one but a side question's fork.
    nonisolated static func listed(_ sessions: [AgentSession]) -> [AgentSession] {
        sessions.filter { $0.sideOf == nil }
    }

    /// The side question asked beside a session, if one is open.
    func aside(of id: UUID) -> AgentSession? {
        sessions.first { $0.sideOf == id }
    }

    /// `/btw`: a hidden fork of the session at its last finished turn, on
    /// the same engine in its read-only mode, asked the question. The
    /// session's own turn is never touched: the fork runs its own agent.
    /// One at a time: a new question replaces the last. Nil where the engine
    /// has no read-only mode.
    @discardableResult
    func askAside(_ question: String, from id: UUID) async throws -> UUID? {
        guard let source = sessions.first(where: { $0.id == id }), source.sideOf == nil,
              let mode = SideQuestion.mode(source.kind) else { return nil }
        if let old = aside(of: id) { discardAside(old.id) }
        let kept = SideQuestion.kept(source.messages, busy: source.isBusy)
        var copy = AgentSession(id: UUID(), kind: source.kind, cwd: source.cwd, title: "Side question", mode: mode)
        copy.status = .idle
        copy.messages = kept
        copy.chosenModel = source.chosenModel; copy.effort = source.effort; copy.models = source.models
        copy.handoff = Self.handoff(kept)
        copy.denied = source.denied
        copy.harness = source.harness
        copy.sideOf = id
        sessions.append(copy)
        try await send(question, to: copy.id, steer: false, context: SideQuestion.instructions)
        return copy.id
    }

    /// Discard: the fork stops and is gone, not kept in Previous.
    func discardAside(_ id: UUID) {
        guard sessions.first(where: { $0.id == id })?.sideOf != nil else { return }
        close(id)
        deleteForGood(id)
    }

    /// A copy of the conversation as a new session; its first message carries
    /// the history (PandaCode's fork: 200 messages, 64 KiB at most).
    @discardableResult
    func fork(_ id: UUID, through prompt: UUID? = nil, on kind: AgentKind? = nil) -> UUID? {
        guard let source = sessions.first(where: { $0.id == id }) else { return nil }
        // From a turn: the conversation through its end; on another engine: its own models and modes.
        let kept = prompt.map { SessionBranch.through($0, in: source.messages) } ?? source.messages.filter { $0.waiting == nil }
        let engine = kind ?? source.kind
        let same = engine == source.kind
        var copy = AgentSession(id: UUID(), kind: engine, cwd: source.cwd, title: SessionBranch.forkTitle(source.title, from: source.kind, to: engine),
                                mode: same ? source.mode : SessionsSettings.defaultMode(engine))
        copy.status = .idle
        copy.messages = kept
        if same { copy.chosenModel = source.chosenModel; copy.effort = source.effort; copy.models = source.models }
        copy.saver = TokenSaver.State(packs: source.saver.packs, level: source.saver.level)
        copy.handoff = Self.handoff(kept)
        copy.denied = source.denied
        copy.harness = same ? source.harness : nil
        sessions.append(copy)
        keep(copy.id)
        return copy.id
    }

    nonisolated static let handoffMessages = 200
    nonisolated static let handoffBytes = 64 << 10

    /// The conversation as text for a fresh agent, newest kept when it is long.
    nonisolated static func handoff(_ messages: [AgentMessage]) -> String? {
        var lines: [String] = []
        var size = 0
        for m in messages.filter({ $0.waiting == nil }).suffix(handoffMessages).reversed() {
            let line: String
            switch m.role {
            case .user: line = "User: \(m.text)"
            case .assistant: line = "Assistant: \(m.text)"
            case .tool: line = "Tool: \(m.tool?.label ?? m.text)"
            case .thought, .marker: continue   // its reasoning and the window's dividers, not the conversation
            }
            guard size + line.utf8.count <= handoffBytes else { break }
            size += line.utf8.count
            lines.insert(line, at: 0)
        }
        guard !lines.isEmpty else { return nil }
        return "\n\nEarlier in this conversation (it was forked from another session; continue from here):\n" + lines.joined(separator: "\n")
    }

    /// Test hook: a session shown as if it ran, with no transport behind it
    /// (the notch's snapshots); the same id replaces it.
    func preview(_ session: AgentSession) {
        if let i = index(session.id) { sessions[i] = session } else { sessions.append(session) }
    }

    /// What Clear history may remove: no session that works, waits on you,
    /// holds a form or has messages queued.
    var clearable: [AgentSession] { sessions.filter { !$0.isBusy && $0.pendingForm == nil && $0.queue.isEmpty } }

    /// Closes every clearable session (its row and its saved copy; Claude
    /// Code's and Codex's own transcripts are never touched). How many went.
    @discardableResult
    func clearHistory() -> Int {
        let ids = clearable.map(\.id)
        for id in ids { close(id) }
        return ids.count
    }

    /// Closes a session: its process stops and its row goes. With Previous
    /// (Labs: Session tools) it is kept there, `closedAt` set; else deleted.
    func close(_ id: UUID, at now: Date = Date()) {
        let keeps = keepsClosed()
        if !keeps { previousStore.discard(id) }
        if let session = sessions.first(where: { $0.id == id }), session.kind == .claudeCode, session.sideOf == nil {
            for note in notches[id, default: RunNotch()].closed(session) { tellNotch?(note) }
        }
        notches[id] = nil
        autoCloses.cancel(id)
        stalls.forget(id); quiet[id] = nil
        armedWaits.cancel(id)
        if let i = index(id) { sessions[i].armed = nil }
        // Whatever it held on the queue comes off as it stops.
        transports[id]?.stop()
        readers[id]?.cancel()
        releaseNotchForm(id)
        transports[id] = nil; readers[id] = nil; streamer.clear(id)
        reducer.compactions[id] = nil
        sender.forget(id)
        pendingReports[id] = nil; reportedThisTurn.remove(id)
        let closed = sessions.first { $0.id == id }
        // Its secrets leave the Keychain with it; Restore brings it back without them.
        if let closed, !closed.secretNames.isEmpty { secrets.removeAll(session: id, names: closed.secretNames) }
        sessions.removeAll { $0.id == id }
        if keeps, let closed {
            previousStore.keep(closed, at: now)
        }
        // A send waiting on it can't go now: dropped, and said.
        for s in sessions where s.armed?.after == id { if let a = s.armed { dropArmed(a, in: s.id) } }
        if let closed {
            onClosed?(closed)
            for w in closeWatchers { w(closed) }
        }
    }

    /// A Previous session back where it was, at rest: its next message
    /// resumes its agent on its own id. False when it isn't there.
    @discardableResult
    func restore(_ id: UUID) -> Bool {
        guard !sessions.contains(where: { $0.id == id }), let saved = previousStore.take(id), let session = saved.restored(catalog: modelCatalog) else { return false }
        sessions.append(session)
        keep(id)
        readNames(id)
        return true
    }

    // MARK: - Talking (`SessionSender`)

    /// At most this many messages wait for a turn, each at most this long.
    static let queueLimit = SessionSender.queueLimit
    static let messageLimit = SessionSender.messageLimit
    typealias QueueFull = SessionSender.QueueFull

    /// The ticket your own words named for the turn under way, in memory only.
    func named(in id: UUID) -> Set<UUID> { sender.named(in: id) }
    /// How many of the session's turns ended, since launch: the same number is the same turn.
    func turn(of id: UUID) -> Int { sender.turn(of: id) }
    /// A message of yours that binds a ticket was taken.
    var onBinds: @MainActor (_ session: UUID, _ ticket: UUID) -> Void {
        get { sender.onBinds }
        set { sender.onBinds = newValue }
    }

    func send(_ text: String, to id: UUID, steer: Bool = true, context: String = "", mentions: [SessionMention] = [],
              images: [URL] = [], yours: Bool = true, naming: Set<UUID> = [], binding: UUID? = nil) async throws {
        try await sender.send(text, to: id, steer: steer, context: context, mentions: mentions, images: images,
                              yours: yours, naming: naming, binding: binding)
    }
    @discardableResult
    func steerNow(_ message: UUID, in id: UUID) async -> Bool { await sender.steerNow(message, in: id) }
    @discardableResult
    func cancelQueued(_ message: UUID, in id: UUID) -> Bool { sender.cancelQueued(message, in: id) }
    func moveQueued(_ message: UUID, by offset: Int, in id: UUID) { sender.moveQueued(message, by: offset, in: id) }
    func editQueued(_ message: UUID, text: String, in id: UUID) { sender.editQueued(message, text: text, in: id) }
    func mergeQueued(_ message: UUID, in id: UUID) { sender.mergeQueued(message, in: id) }
    func resumeQueue(_ id: UUID) { sender.resumeQueue(id) }
    func retryNow(_ id: UUID) async { await sender.retryNow(id) }
    func stopTrying(_ id: UUID) { sender.stopTrying(id) }
    func outgoing(_ text: String, _ idx: Int) -> String { sender.outgoing(text, idx) }
    func cancelRetry(_ id: UUID) { sender.cancelRetry(id) }

    /// The sessions of a branch group, oldest first: ‹ 1 of 2 ›.
    func branches(of id: UUID) -> [UUID] {
        guard let group = sessions.first(where: { $0.id == id })?.branchGroup else { return [] }
        return sessions.filter { $0.branchGroup == group }.map(\.id)
    }

    func index(_ id: UUID) -> Int? { sessions.firstIndex { $0.id == id } }

    // MARK: - Claude Code's commands on disk

    /// Every slash command and skill Claude Code would list, with descriptions,
    /// for the palette before a session reports and for terminal rows.
    private(set) var catalog: [AgentCommand] = []

    /// Reads the catalog off the main actor; the project's own commands when a folder is given.
    func refreshCatalog(project: URL? = nil) {
        Task.detached(priority: .utility) { [weak self] in
            let found = ClaudeCommandCatalog.scan(project: project)
            await MainActor.run { self?.catalog = found }
        }
    }

    /// A session's list with the catalog's descriptions, or the catalog alone.
    nonisolated static func commands(reported: [AgentCommand], catalog: [AgentCommand]) -> [AgentCommand] {
        guard !reported.isEmpty else { return catalog }
        let described = Dictionary(catalog.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        return reported.map { c in
            c.description.isEmpty ? AgentCommand(name: c.name, description: described[c.name]?.description ?? "", isSkill: c.isSkill, path: c.path) : c
        }
    }

    /// The session's note: blank takes it away. Never part of what `send` writes to the agent.
    func setNote(_ note: String, for id: UUID) {
        guard let idx = index(id) else { return }
        let words = note.trimmingCharacters(in: .whitespacesAndNewlines)
        sessions[idx].note = words.isEmpty ? nil : words
        keep(id)
    }

    func setSaver(_ saver: TokenSaver.State, for id: UUID) {
        guard let idx = index(id) else { return }
        var next = saver
        next.sentKey = sessions[idx].saver.sentKey
        next.turns = sessions[idx].saver.turns
        sessions[idx].saver = next
    }

    /// The form's answer goes back to its agent; the form leaves at once.
    func answer(form answer: McpForm.Answer, for id: UUID) async {
        guard let idx = index(id), let form = sessions[idx].pendingForm else { return }
        releaseNotchForm(id)
        sessions[idx].pendingForm = nil
        if sessions[idx].status == .question { sessions[idx].status = .working }
        await transports[id]?.answer(form: form.id, answer)
    }

    /// The notch asks the form's fields as questions; its answers fill the
    /// form, which goes back only if it holds (else it waits in the window).
    func holdInNotch(_ form: McpForm, for id: UUID) {
        guard let questions = form.notchQuestions, let holdForm, let idx = index(id) else { return }
        var payload: [String: Any] = ["session_id": sessions[idx].agentSessionId ?? id.uuidString, "cwd": sessions[idx].cwd.path,
                                      "tool_name": "AskUserQuestion", "tool_input": ["questions": questions]]
        if sessions[idx].kind == .codex { payload["agent"] = "codex" }
        let reply = HookServer.StreamReply { [weak self] body in
            let decision = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [String: Any] ?? [:]
            guard decision["behavior"] as? String == "allow",
                  let answers = (decision["updatedInput"] as? [String: Any])?["answers"] as? [String: Any] else { return }
            let values = form.values(fromAnswers: answers)
            guard form.problems(values).isEmpty else { return }
            let content = form.content(values)
            Task { @MainActor [weak self] in
                guard let self, self.sessions.first(where: { $0.id == id })?.pendingForm?.id == form.id else { return }
                self.formHolds[id] = nil
                await self.answer(form: .accept(content), for: id)
            }
        }
        formHolds[id] = holdForm(payload, reply)
    }

    func releaseNotchForm(_ id: UUID) {
        if let token = formHolds.removeValue(forKey: id) { releaseForm(token) }
    }

    func link(_ pullRequest: URL, to id: UUID) {
        if let idx = index(id) { sessions[idx].linkedPullRequest = pullRequest }
    }

    /// The row was selected: nothing unread in it now.
    func markRead(_ id: UUID) {
        if let idx = index(id) { sessions[idx].unread = false; sessions[idx].unseenFrom = nil }
    }

    /// Stop: the turn ends, and what waits for the next one stays until the
    /// user sends again or says Send now.
    /// The Session tab came into view: a live Claude run is asked what fills its context now.
    func askContext(_ id: UUID) async {
        guard flags.isOn(.sessionsPro) else { return }
        await transports[id]?.askContext()
    }

    func interrupt(_ id: UUID) async {
        if let idx = index(id) {
            sessions[idx].queueHeld = true
            if sessions[idx].isBusy { reducer.land(id); mark(.stopped, at: idx) }
        }
        await transports[id]?.interrupt()
    }



}
