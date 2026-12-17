import AppKit
import LunaCore
import LunaDesign
import LunaMachine
import Observation
import BuddyEngine

/// The notch's Inbox at work: the queue read from every source
/// (`InboxQueue.entries`), the visit's place in it (`InboxVisit`), its keys
/// while it shows, its buttons, and Inbox zero's beat before the island
/// closes. It decides nothing of its own: every button goes down a path Luna
/// already has (`HookServer.decide` / `answerQuestion`, the board's gate,
/// `RunController.start`, Git's agents, the chat inboxes' snooze and done),
/// or opens Luna's window on the item.
///
/// Keys come through `IslandWindowController.takeKeys`, only while the Inbox
/// shows, or while a waiting session's card is docked in `.session`
/// (`InboxCardKeys`). When the notch opened unasked — a held request, GitHub's
/// line — the keys wait for the pointer to come to the island after the card
/// came up, or a press on it: the notch never takes the keyboard from what
/// you were typing, and a ↩ meant for your editor never allows a command. A
/// click in another app or in Luna's window gives them back at once.
///
/// The queue is cached (`entries()`): worked out at the first read after one
/// of its sources changed, never per draw or from a streamed reply.
@MainActor
@Observable
final class InboxDeck {
    static let shared = InboxDeck()

    /// What the deck asks of the island (`IslandWindowController`).
    struct Island {
        var close: @MainActor () -> Void
        var takeKeys: @MainActor (_ handle: @escaping @MainActor (UInt16, NSEvent.ModifierFlags, _ isRepeat: Bool) -> Bool,
                                  _ lost: (@MainActor () -> Void)?) -> Int
        var releaseKeys: @MainActor (Int) -> Void
        /// Puts a view up without closing the island.
        var show: @MainActor (IslandView) -> Void
        /// A press on the island just now: the user's own click opened what shows.
        var clickedJustNow: @MainActor () -> Bool = { false }
        /// What the island shows now, and whether it is open; nil skips the check.
        var showsNow: (@MainActor () -> (view: IslandView, open: Bool))? = nil

        @MainActor static func none(_ state: IslandState = .shared) -> Island { Island(close: {}, takeKeys: { _, _ in 0 }, releaseKeys: { _ in }, show: { state.setView($0) }) }
    }

    private(set) var visit = InboxVisit()
    /// The question's typed answer has the keyboard: letters go to the field.
    var typing = false
    /// Inbox zero's countdown, in seconds; nil while there is none.
    private(set) var closingIn: Int? = nil
    /// Why the gate said no, shown on that card for a moment.
    private(set) var refusal: (id: String, text: String)? = nil
    /// Pull requests snoozed from the notch, until when. In memory: a
    /// relaunch shows them again. Messages keep their own snooze (Slack's, Teams').
    private(set) var snoozes: [String: Date] = [:]
    /// Bumped a turn after one of the queue's sources changed (`watch`):
    /// whatever read `entries()` reads it again.
    private(set) var generation = 0

    /// Where the queue is read from. Tests hand in their own; a queue handed
    /// in has no terminal waits but those its tests hand in (`terminalTasks`).
    @ObservationIgnored var source: @MainActor (Date) -> InboxQueue.Sources = { _ in InboxQueue.Sources(now: Date()) } {
        didSet { terminalTasks = { [] }; invalidate() }
    }
    /// The sessions whose asks only the terminal can answer come from (`terminalWaits`).
    @ObservationIgnored var terminalTasks: @MainActor () -> [AgentTask] = { [] }
    /// Whether a focus's recap waits for Inbox zero to come back to it.
    @ObservationIgnored var recapWaits: @MainActor () -> Bool = { false }
    /// How many times the queue was worked out: the tests' window on the cache.
    @ObservationIgnored private(set) var builds = 0
    @ObservationIgnored private var island: Island
    @ObservationIgnored private var keys: Int?
    @ObservationIgnored private(set) var showing = false
    /// `.session` is open: a waiting session's card may be docked there.
    @ObservationIgnored private var dockShown = false
    /// The entry the session view docks (`docked(_:)`), nil when none.
    @ObservationIgnored private var dockedId: String?
    /// When `.session` came up: a card docked as it opens is the opening's.
    @ObservationIgnored private var dockSince: Date?
    /// The next opening is not the user's: its keys wait for the pointer.
    @ObservationIgnored private var unasked = false
    /// The next opening is a held request's: it shows the oldest that
    /// blocks an agent, and is put away if that leaves without a click.
    @ObservationIgnored private var forRequest = false
    /// Since when the card up has been up: a press in its first moment does nothing.
    @ObservationIgnored private var cardSince: Date?
    @ObservationIgnored private var shownId: String?
    @ObservationIgnored private var closing: Task<Void, Never>?
    @ObservationIgnored private var waking: Task<Void, Never>?
    @ObservationIgnored private var clearing: Task<Void, Never>?
    /// A button is going down its path: a queue emptying under it is the answer, not a release.
    @ObservationIgnored private var answering = false
    @ObservationIgnored private var cached: [InboxQueue.Entry]?
    @ObservationIgnored private var watching = false
    @ObservationIgnored private var landing = false
    @ObservationIgnored private let held: HookServer.HeldRequests
    /// The wait of Inbox zero's beat and the clock of a card's first moment: tests hand in their own.
    @ObservationIgnored private let sleep: @MainActor (Duration) async -> Void
    @ObservationIgnored private let now: @MainActor () -> Date

    /// The long-lived objects the deck reads and acts through, handed in at its one place (`Composition`); tests give their own.
    @MainActor struct Collaborators {
        var state: IslandState = .shared
        var focus: FocusSession = .shared
        var git: GitStore = .shared
        var needs: InboxNeeds = .shared
        var asks: SessionAskDesk = .shared
        var proposals: ProposalDesk = .shared
        var sessions: AgentSessionStore = .shared
        var drafts: IslandDrafts = .shared
        var hooks: HookServer = .shared
        var nav: BoardNavigator = .shared
        var outside: OutsideTools = .shared
        var gitActions: GitActions = .shared
        var machine: InboxMachine = .shared
        var slack: SlackInbox = .shared
        var teams: TeamsInbox = .shared
        var flags: FeatureFlags = .shared
        var runs: RunController = .shared
    }

    @ObservationIgnored private let c: Collaborators

    init(held: HookServer.HeldRequests? = nil, collaborators: Collaborators = Collaborators(),
         sleep: @escaping @MainActor (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         now: @escaping @MainActor () -> Date = { Date() }) {
        self.c = collaborators
        self.sleep = sleep
        self.now = now
        self.held = held ?? collaborators.hooks.held
        self.island = Island.none(collaborators.state)
        let c = collaborators
        source = { InboxDeck.liveSources(now: $0, c) }
        terminalTasks = { c.state.tasks }
        recapWaits = { c.focus.recapWaits }
    }

    /// Called once, by the island controller.
    func attach(island: Island) { self.island = island }

    /// A visit as given: the snapshots draw a queue part answered.
    func preview(_ visit: InboxVisit, closingIn: Int? = nil) {
        self.visit = visit
        self.closingIn = closingIn
    }

    // MARK: - The queue

    /// What needs you now, in the queue's order, without what the notch
    /// snoozed: the cached queue (`cachedEntries`), with the asks only the
    /// terminal can answer among what blocks an agent (`terminalWaits`).
    /// Cheap enough to read in any body: what the header, the rung, the
    /// sessions, the chat and the Inbox all read.
    func entries(now: Date = Date()) -> [InboxQueue.Entry] {
        _ = generation
        let base = cachedEntries()
        let waits = Self.terminalWaits(terminalTasks(), queued: Set(base.compactMap(\.sessionId)), now: now)
        var out = waits.isEmpty ? base : Self.inserting(waits, into: base)
        if !snoozes.isEmpty { out = out.filter { (snoozes[$0.id].map { $0 > now }) != true } }
        return out
    }

    /// The queue as its sources last said it: worked out at the first read
    /// after a change, and kept until the next.
    private func cachedEntries() -> [InboxQueue.Entry] {
        if let cached { return cached }
        watch()
        var s = source(Date())
        // Snoozes are applied as the queue is read: one ending needs no new working-out.
        s.snoozed = [:]
        let made = InboxQueue.entries(s)
        builds += 1
        cached = made
        return made
    }

    /// The queue's sources, read once so a change of any of them reaches
    /// `changed()`: `HookServer`'s held requests, a question seen on its way,
    /// the GitHub poll's snapshot, Git's pulls, and `InboxNeeds` (the board,
    /// its clocks, the runs and their sessions' status, Slack's and Teams'
    /// sections). Never the sessions' list itself: a streamed reply changes
    /// it 30 times a second and asks nothing new of you.
    private func watch() {
        guard !watching else { return }
        watching = true
        withObservationTracking {
            _ = held.approvals
            _ = held.questions
            _ = c.state.pendingQuestion
            _ = c.state.githubSnapshot
            _ = c.git.pulls
            _ = c.needs.generation
            _ = c.asks.steps
            _ = c.proposals.book
            _ = c.sessions.quiet
        } onChange: { [weak self] in
            // Observation calls this as the change begins, on the main actor where every source changes.
            MainActor.assumeIsolated {
                self?.watching = false
                self?.changed()
            }
        }
    }

    /// A source is changing: the queue is forgotten now, and again a turn
    /// later once the change has landed (a read in between would have seen
    /// the old value), and the readers are told.
    private func changed() {
        cached = nil
        guard !landing else { return }
        landing = true
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.landing = false
            self.cached = nil
            self.generation &+= 1
        }
    }

    /// Forgets the queue at once: a new source.
    func invalidate() {
        cached = nil
        generation &+= 1
    }

    /// A Claude Code session asking with nothing held for it — the mod gave
    /// up waiting (`heldReplyTimeout`) and Claude Code asks in the terminal,
    /// or the ask came on a hook that doesn't wait — still waits on you: one
    /// card each, a question the notch cannot answer ("answer in the
    /// terminal"; ↩ opens the session), so the rung, the Sessions dot and
    /// "N need you" count it and the cards say so.
    nonisolated static func terminalWaits(_ tasks: [AgentTask], queued: Set<String>, now: Date) -> [InboxQueue.Entry] {
        let prefix = "claude_"
        return tasks.compactMap { t in
            guard t.id.hasPrefix(prefix), t.state == .approval || t.state == .question,
                  now.timeIntervalSince(t.lastActivity) < HookServer.sessionIdleTimeout else { return nil }
            let sid = String(t.id.dropFirst(prefix.count))
            guard !queued.contains(sid) else { return nil }
            let words = t.state == .question ? (t.steps.last ?? terminalWords) : terminalWords
            var q = PendingQuestion(sessionId: sid, header: "Terminal", question: words, options: [])
            q.since = t.lastActivity
            return InboxQueue.Entry(id: "terminal-\(t.id)", kind: .question, since: t.lastActivity, question: q,
                                    asker: InboxQueue.Asker(who: "Claude Code", project: t.name))
        }
    }

    nonisolated static let terminalWords = "Waiting on you in the terminal"

    /// `waits` after the held requests, before the board's: what blocks an agent leads.
    nonisolated static func inserting(_ waits: [InboxQueue.Entry], into entries: [InboxQueue.Entry]) -> [InboxQueue.Entry] {
        let at = entries.firstIndex { !$0.kind.blocksAnAgent } ?? entries.endIndex
        var out = entries
        out.insert(contentsOf: waits, at: at)
        return out
    }

    /// The card up.
    func current(_ entries: [InboxQueue.Entry]) -> InboxQueue.Entry? { visit.currentEntry(entries) }

    /// The island holds open while the Inbox has the keys or counts down.
    var holdsIsland: Bool { showing && (keys != nil || closingIn != nil) }

    /// The Inbox opened unasked and the pointer hasn't come to it yet: a
    /// press elsewhere doesn't close it (`IslandOutsideClick`).
    var waitsForPointer: Bool { showing && unasked }

    /// Where the deck's card is now, for its keys.
    var place: InboxCardKeys.Place { InboxCardKeys.place(showing: showing, dockShown: dockShown, docked: dockedId) }

    /// A held request opens the notch on its card: an unasked opening, on the
    /// oldest that blocks an agent, put away if it leaves without a click.
    /// `HookServer` says so just before it shows the Inbox, never otherwise.
    func arriving() {
        guard !showing else { return }
        unasked = true
        forRequest = true
    }

    /// The notch opens the Inbox by itself (`hookExpand`: a held request,
    /// GitHub's line): its keys wait for the pointer.
    func openedUnasked() {
        guard !showing else { return }
        unasked = true
    }

    /// The pointer came onto the island, or pressed on it: an Inbox (or a
    /// docked card) without the keys takes them now.
    func pointerArrived() {
        // The user came to it: no longer an opening they didn't ask for.
        if showing { unasked = false }
        guard InboxCardKeys.takesOnPointer(place, keysHeld: keys != nil) else { return }
        takeKeys()
    }

    /// The island's view or mode changed.
    func islandShows(_ view: IslandView, open: Bool) {
        let shows = open && (view == .inbox || view == .inboxZero)
        if shows, !showing {
            showing = true
            began()
        } else if !shows, showing {
            showing = false
            ended()
        }
        let docks = open && view == .session
        if docks != dockShown {
            dockShown = docks
            dockSince = docks ? now() : nil
            // Out of the session, its card is forgotten: the next session docks its own.
            if !docks { dockedId = nil }
            dockChanged()
        }
    }

    /// The session view docks this entry's card (a waiting session), or none.
    func docked(_ id: String?) {
        guard id != dockedId else { return }
        dockedId = id
        dockChanged()
    }

    private func began() {
        let es = entries()
        if forRequest, let first = InboxQueue.firstBlocking(es) { visit.show(first.id, es) }
        visit.sync(es)
        cardChanged(es)
        // Opened by the user (a tab, the count, the rung): the keys are the
        // Inbox's now. Unasked, they wait for the pointer (`pointerArrived`).
        if InboxCardKeys.takesAtOnce(.inbox, unasked: unasked, clickedJustNow: false) { takeKeys() }
    }

    private func ended() {
        releaseKeys()
        unasked = false
        forRequest = false
        typing = false
        closing?.cancel()
        closing = nil
        closingIn = nil
        visit.end()
        // A visit opened again on the same card waits out its first moment again.
        shownId = nil
        cardSince = nil
    }

    /// How soon after `.session` comes up a card docking is part of its opening.
    nonisolated static let dockOpening: TimeInterval = 0.5

    /// The docked card came, changed or went.
    private func dockChanged() {
        guard !showing else { return }
        if case .docked(let id) = place {
            if id != shownId { shownId = id; cardSince = now(); typing = false }
            // A session the user just opened by a click, its card already
            // there: the keys are its. A card docking under the user's eyes
            // (a click on the composer a moment ago included) waits for the
            // pointer, as an unasked Inbox does.
            let opening = dockSince.map { now().timeIntervalSince($0) < Self.dockOpening } ?? false
            if keys == nil, InboxCardKeys.takesAtOnce(place, unasked: false, clickedJustNow: opening && island.clickedJustNow()) { takeKeys() }
        } else {
            releaseKeys()
            shownId = nil
            cardSince = nil
            typing = false
        }
    }

    private func takeKeys() {
        keys = island.takeKeys({ [weak self] code, modifiers, isRepeat in
            self?.key(code, modifiers, isRepeat: isRepeat) ?? false
        }, { [weak self] in
            // A click in another app, or in Luna's window: the keys go back
            // with it, until the pointer comes to the island again.
            self?.releaseKeys()
        })
    }

    private func releaseKeys() {
        if let keys { island.releaseKeys(keys) }
        keys = nil
    }

    /// The queue changed under the visit: it catches up, and says Inbox
    /// zero, or puts the card away when it left without an answer.
    func sync() {
        guard showing else { return }
        let es = entries()
        visit.sync(es)
        cardChanged(es)
        let zero = visit.isZero(es)
        if zero, closingIn == nil {
            beginZero()
        } else if !zero, closingIn != nil {
            // Something new came in during the beat: back to the queue.
            closing?.cancel(); closing = nil; closingIn = nil
            island.show(.inbox)
        } else if putsAway(es) {
            island.show(c.state.tasks.isEmpty ? .empty : .overview)
        }
    }

    /// A held request left without the Inbox's click (the terminal answered,
    /// its turn ended, it expired): `HookServer` says so as its queue empties.
    func released() {
        guard !answering, c.state.view == .inbox else { return }
        let es = entries()
        if putsAway(es) { island.show(c.state.tasks.isEmpty ? .empty : .overview) } else { sync() }
    }

    /// The notch opened for a held request, nothing was answered here and
    /// nothing that blocks an agent is left: the card is put away, never
    /// left up empty.
    private func putsAway(_ es: [InboxQueue.Entry]) -> Bool {
        forRequest && visit.answered.isEmpty && InboxQueue.firstBlocking(es) == nil
    }

    private func cardChanged(_ es: [InboxQueue.Entry]) {
        let id = visit.currentEntry(es)?.id
        if id != shownId { shownId = id; cardSince = now(); typing = false }
    }

    // MARK: - Inbox zero

    /// How long Inbox zero shows before the island closes.
    nonisolated static let zeroBeat = 3

    private func beginZero() {
        c.state.buddy.emote(.happy)
        closingIn = Self.zeroBeat
        island.show(.inboxZero)
        closing?.cancel()
        // The closing beat: three one-second steps, cancelled by anything new.
        closing = Task { [weak self] in
            for left in stride(from: Self.zeroBeat - 1, through: 0, by: -1) {
                await self?.sleep(.seconds(1))
                guard let self, !Task.isCancelled else { return }
                self.closingIn = left
            }
            guard let self, !Task.isCancelled, self.showing, self.visit.isZero(self.entries()) else { return }
            // Come from a focus's recap ("See the N held"): back to it, its break still waiting.
            if self.recapWaits() { self.island.show(.pomodoro) } else { self.island.close() }
        }
    }

    /// The line under Inbox zero's: what is next on the calendar today.
    func nextLine(now: Date = Date()) -> String? {
        let state = c.state
        guard let e = CalendarService.comingUp(state.calendarEvents, now: now).first,
              Calendar.current.isDate(e.startDate, inSameDayAs: now) else { return nil }
        return InboxVisit.next(title: e.title, startsIn: e.startDate.timeIntervalSince(now))
    }

    // MARK: - Keys

    /// A key while the Inbox (or a docked card) has them: true when it was
    /// the Inbox's. Nothing when the card isn't on screen: a key that reaches
    /// here late, the view gone, answers nothing.
    func key(_ code: UInt16, _ modifiers: NSEvent.ModifierFlags, isRepeat: Bool, now: Date = Date()) -> Bool {
        let place = self.place
        if let shows = island.showsNow?(), !InboxCardKeys.accepts(place, view: shows.view, open: shows.open) { return false }
        guard place != .none else { return false }
        if typing {
            // Letters go to the answer's field; esc leaves it.
            guard code == 53 else { return false }
            typing = false
            return true
        }
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        guard let key = InboxQueue.key(code: code, command: flags.contains(.command),
                                       otherModifiers: !flags.intersection([.control, .option]).isEmpty) else { return false }
        guard InboxCardKeys.handles(key, at: place) else { return false }
        if isRepeat, !InboxQueue.repeats(key) { return true }
        let es = entries(now: now)
        if key == .close { island.close(); return true }
        guard let e = cardUp(es, at: place) else { return true }
        // A card that just came up takes no answer yet.
        let answers: Bool = switch key {
        case .primary, .refuse, .pick, .snooze, .openInWindow: true
        default: false
        }
        if answers, !InboxQueue.settled(since: cardSince, now: now) { return true }
        switch key {
        case .primary:
            if let a = InboxQueue.primary(e, picks: picks(e).count) { perform(a, on: e) }
        case .refuse:
            if let a = InboxQueue.refusal(e) { perform(a, on: e) }
        case .pick(let n):
            pick(n, on: e)
        case .step(let d):
            visit.step(d, es); cardChanged(es)
        case .skip:
            visit.skip(es); cardChanged(es)
        case .openInWindow:
            openInWindow(e)
        case .snooze:
            if InboxQueue.snoozes(e) { perform(.snooze, on: e) }
        case .close:
            break
        }
        return true
    }

    /// The card the keys answer: the Inbox's up, or the one docked.
    private func cardUp(_ es: [InboxQueue.Entry], at place: InboxCardKeys.Place) -> InboxQueue.Entry? {
        switch place {
        case .inbox: visit.currentEntry(es)
        case .docked(let id): es.first { $0.id == id }
        case .none: nil
        }
    }

    /// ← → or the pager's arrows.
    func step(_ delta: Int) {
        let es = entries()
        visit.step(delta, es)
        cardChanged(es)
    }

    /// Puts an entry's card up in the Inbox: a compact row's "Answer…".
    func showInInbox(_ e: InboxQueue.Entry) {
        let es = entries()
        visit.show(e.id, es)
        cardChanged(es)
        island.show(.inbox)
    }

    // MARK: - A question's picks

    /// What is ticked on the question up.
    func picks(_ e: InboxQueue.Entry) -> Set<String> {
        guard let q = e.question else { return [] }
        return c.drafts.picks(for: q.stepId)
    }

    /// 1–4: ticks an option (several on a multi-select question, one
    /// otherwise); the slot after the options opens the typed answer.
    func pick(_ n: Int, on e: InboxQueue.Entry) {
        guard let q = e.question, q.answerable else { return }
        let options = InboxQueue.options(q)
        if n == options.count + 1, q.allowsFreeText { typing = true; return }
        guard options.indices.contains(n - 1) else { return }
        let option = options[n - 1]
        let drafts = c.drafts
        if !q.multiSelect {
            for other in drafts.picks(for: q.stepId) where other != option { drafts.togglePick(other, for: q.stepId) }
            if !drafts.picks(for: q.stepId).contains(option) { drafts.togglePick(option, for: q.stepId) }
        } else {
            drafts.togglePick(option, for: q.stepId)
        }
    }

    /// What Answer sends: the ticks in the options' order, then anything typed.
    func answer(_ q: PendingQuestion) -> String? {
        let drafts = c.drafts
        return q.answer(picking: drafts.picks(for: q.stepId), other: drafts.answer(to: q.stepId))
    }

    // MARK: - Doing

    /// A button or its key, on one entry. Each is a path Luna already has.
    func perform(_ action: InboxQueue.Action, on e: InboxQueue.Entry, now: Date = Date()) {
        let es = entries(now: now)
        answering = true
        defer { answering = false }
        switch action {
        case .allow, .alwaysAllow, .deny:
            guard let a = e.approval else { return }
            // Gone meanwhile (expired, answered in the terminal): `decide` answers nothing, and nothing is recorded.
            let wasHeld = held.approvals.contains { $0.id == a.id }
            c.hooks.decide(action == .deny ? .deny : action == .allow ? .allow : .always, for: a.id)
            if wasHeld { record(e, action == .deny ? .denied : .allowed, es) }
        case .openSession:
            if let own = e.step?.session ?? e.quiet?.session { c.nav.show(session: own.uuidString) } else { openSession(e.sessionId) }
        case .openProposal:
            guard let proposal = e.proposal else { return }
            c.outside.show(proposal.session)
        case .stepDone, .notNow:
            guard let step = e.step else { return }
            c.asks.resolve(step.id, action == .stepDone ? .done : .notNow)
            record(e, action == .stepDone ? .done : .snoozed, es)
        case .askWhere, .stopTurn, .keepWaiting:
            guard let q = e.quiet else { return }
            let store = c.sessions
            switch action {
            case .askWhere: Task { await store.askWhereItIs(q.session) }
            case .stopTurn: Task { await store.interrupt(q.session) }
            default: store.keepWaiting(q.session)
            }
            record(e, action == .keepWaiting ? .snoozed : .handed, es)
        case .answer:
            guard let q = e.question, let text = answer(q) else { return }
            let wasHeld = held.questions.contains { $0.id == q.id }
            c.hooks.answerQuestion(text, for: q.id)
            c.drafts.setAnswer("", to: q.stepId)
            typing = false
            // A question in several parts stays up on its next part; one gone meanwhile answered nothing.
            if wasHeld, !held.questions.contains(where: { $0.id == q.id }) { record(e, .answered, es) }
        case .skip:
            visit.skip(es); cardChanged(es)
        case .reply:
            if let id = e.item?.taskId { c.nav.show(task: id) }
        case .reviewWithAgent, .fixWithAgent:
            guard let pr = e.pr else { return }
            let job: GitAction = action == .reviewWithAgent ? .review : .fixCI
            guard let pull = c.git.pulls.first(where: { $0.pr.url == pr.url }),
                  GitInbox.blocker(pull, job, directBuild: GitStore.directBuild) == nil, !GitInbox.needsClone(pull, job) else {
                c.nav.open(pullRequest: pr.url)
                return
            }
            Task { try? await c.gitActions.start(job, pull) }
            record(e, .handed, es)
        case .openInGit:
            if let pr = e.pr { c.nav.open(pullRequest: pr.url) }
        case .snooze:
            let until = now.addingTimeInterval(InboxQueue.snoozeFor)
            if let item = e.machine {
                // The machine's own snooze: what it refuses is said on the card it left on.
                Task { [weak self] in if let why = await self?.c.machine.mark(item.key, .snooze(until: until)) { self?.say(why, on: e) } }
            } else if let m = e.message {
                switch m.source {
                case .slack: c.slack.snooze(m.itemId, until: until)
                case .teams: c.teams.snooze(m.itemId, until: until)
                }
            } else {
                snoozes[e.id] = until
                wakeSnoozes(now: now)
            }
            record(e, .snoozed, es)
        case .done:
            guard let m = e.message else { return }
            switch m.source {
            case .slack: Task { await c.slack.done(m.itemId) }
            case .teams: Task { await c.teams.done(m.itemId) }
            }
            record(e, .done, es)
        case .replyMessage:
            guard let m = e.message else { return }
            c.nav.showInbox(tab: m.source == .slack ? InboxSlack.tabId : InboxTeams.tabId)
        case .openMachine:
            if let item = e.machine { InboxMachine.open(item) }
        }
    }

    /// ⌘↩: the item in Luna's window.
    func openInWindow(_ e: InboxQueue.Entry) {
        if let item = e.machine { InboxMachine.open(item); return }
        switch e.kind {
        case .approval, .question: openSession(e.sessionId)
        case .plan, .ship, .waiting, .failed, .stale:
            if let id = e.item?.taskId { c.nav.show(task: id) }
        case .review, .checks: perform(.openInGit, on: e)
        case .message: perform(.replyMessage, on: e)
        case .step, .quiet: perform(.openSession, on: e)
        case .proposal: perform(.openProposal, on: e)
        case .pull, .machine: break
        }
    }

    /// The session that asks, in the window's Sessions: a session Luna runs
    /// by its own id, a terminal's by its pill.
    func openSession(_ sessionId: String?) {
        guard let sessionId else { return }
        let own = c.sessions.sessions.first { $0.agentSessionId == sessionId }
        c.nav.show(session: own?.id.uuidString ?? HookServer.taskId(forSession: sessionId))
    }

    /// What you did, for Inbox zero's line: only while the Inbox shows. An
    /// answer from a docked card, a Sessions, Home or Chat row is no part of
    /// a visit, and counted, it made the next opening a false Inbox zero.
    private func record(_ e: InboxQueue.Entry, _ outcome: InboxVisit.Outcome, _ es: [InboxQueue.Entry]) {
        refusal = nil
        guard showing else { return }
        visit.record(e.id, outcome, es)
        cardChanged(entries())
        sync()
    }

    private func say(_ text: String, on e: InboxQueue.Entry) {
        refusal = (e.id, text)
        clearing?.cancel()
        clearing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard let self, !Task.isCancelled else { return }
            self.refusal = nil
        }
    }

    /// One wake at the soonest snooze's end: nothing ticks in between.
    private func wakeSnoozes(now: Date) {
        snoozes = snoozes.filter { $0.value > now }
        waking?.cancel()
        guard let soonest = snoozes.values.min() else { return }
        waking = Task { [weak self] in
            try? await Task.sleep(for: .seconds(max(1, soonest.timeIntervalSince(now))))
            guard let self, !Task.isCancelled else { return }
            self.wakeSnoozes(now: Date())
        }
    }

    // MARK: - Live sources

    /// What every source holds now, from the caches each keeps: `HookServer`'s
    /// held requests, `InboxNeeds`' snapshot (the board's items, Slack's and
    /// Teams' sections), the GitHub poll's snapshot and Git's pulls.
    static func liveSources(now: Date, _ c: Collaborators = Collaborators()) -> InboxQueue.Sources {
        let state = c.state
        let held = c.hooks.held
        var s = InboxQueue.Sources(now: now)
        s.approvals = held.approvals
        s.questions = held.questions
        // A question seen on its way (no hold): it waits on you too, answered in the terminal.
        if let q = state.pendingQuestion, !q.answerable, !held.questions.contains(where: { $0.id == q.id }) {
            s.questions.append(q)
        }
        for id in Set(s.approvals.map(\.sessionId) + s.questions.map(\.sessionId)) { s.askers[id] = asker(id, state: state, c) }

        let inbox = c.needs.snapshot
        s.board = inbox.items
        for item in inbox.items where InboxQueue.Kind(item.kind) != nil {
            if let t = inbox.board.tasks.first(where: { $0.id == item.taskId }) { s.tickets[t.id] = ticket(t, board: inbox.board, c.runs) }
        }

        s.git = GitStore.hasMachine
        // While the machine works out the Inbox, what it reads comes from it (`InboxMachine`): its pull requests
        // are its items, with what this Mac knows of each; Slack's are in `messages` below, as ever.
        let reads = inbox.machine == nil ? InboxMachine.Reads() : c.machine.reads
        if let gh = state.githubSnapshot, !reads.github {
            s.reviews = GitInbox.reviewRequested(gh).map(\.pr)
            s.redChecks = gh.myPullRequests.filter { $0.checks == .failing }
            s.agentAtWork.formUnion(machineAtWork(s.reviews + s.redChecks))
            let wanted = Set((s.reviews + s.redChecks).map(\.url))
            if !wanted.isEmpty, s.git {
                for p in c.git.pulls where wanted.contains(p.pr.url) {
                    let job: GitAction = p.mine ? .fixCI : .review
                    if GitInbox.blocker(p, job, directBuild: GitStore.directBuild) == nil, !GitInbox.needsClone(p, job) {
                        s.agentReady.insert(p.pr.id)
                    }
                }
            }
        }

        if let items = inbox.machine { s.machine = machineCards(items, inbox: inbox, state: state, c, ready: &s.agentReady) }

        let slack = inbox.slack.map { InboxSlack.needingYou($0).filter { $0.priority == .p0 } } ?? []
        s.messages = slack.map {
            InboxQueue.Message(source: .slack, itemId: $0.id, author: $0.author.name, place: SlackWords.place($0.channel),
                               text: $0.triage?.summary.isEmpty == false ? $0.triage!.summary : ChatItems.firstLine($0.text),
                               since: $0.arrivedAt)
        }
        if let items = inbox.machine { s.messages += machineMessages(items, c.slack) }
        let teams = inbox.teams.map { InboxTeams.needingYou($0).filter { $0.priority == .p0 } } ?? []
        s.messages += teams.map {
            InboxQueue.Message(source: .teams, itemId: $0.id, author: $0.author.name, place: TeamsWords.place($0.place),
                               text: $0.triage?.summary.isEmpty == false ? $0.triage!.summary : ChatItems.firstLine($0.text),
                               since: $0.arrivedAt)
        }
        // Steps only you can do (Labs: Session tools): as if never built while off.
        if c.flags.isOn(.sessionsPro) {
            s.steps = c.asks.steps
            s.quiet = Array(c.sessions.quiet.values)
        }
        // What sessions propose: nothing while their tools are off.
        s.proposals = c.proposals.waiting.map(Self.proposal)
        return s
    }

    /// The machine's items as the queue takes them, less its Slack's (`machineMessages`) and the pull requests an agent is on.
    static func machineCards(_ items: [MachineInbox.Item], inbox: InboxNeeds.Snapshot, state: IslandState, _ c: Collaborators, ready: inout Set<String>) -> [InboxQueue.MachineCard] {
        let gh = state.githubSnapshot
        let pulls = items.contains { $0.kind == .pr } ? c.git.pulls : []
        var out: [InboxQueue.MachineCard] = []
        for item in items where item.kind != .slack {
            var card = InboxQueue.MachineCard(item: item)
            if let id = item.taskId.flatMap(UUID.init(uuidString:)), let t = inbox.board.tasks.first(where: { $0.id == id }) {
                card.ticket = ticket(t, board: inbox.board, c.runs)
                card.state = t.machine?.state
            }
            if item.kind == .pr, let url = InboxMachine.pullURL(item.key) {
                card.pr = (gh?.reviewRequests ?? []).first { $0.url == url } ?? (gh?.myPullRequests ?? []).first { $0.url == url }
                if let pr = card.pr, !machineAtWork([pr]).isEmpty { continue }
                if let p = pulls.first(where: { $0.pr.url == url }) {
                    if GitStore.hasMachine, GitInbox.blocker(p, p.mine ? .fixCI : .review, directBuild: GitStore.directBuild) == nil,
                       !GitInbox.needsClone(p, p.mine ? .fixCI : .review) { ready.insert(p.pr.id) }
                }
            }
            out.append(card)
        }
        return out
    }

    /// The machine's P0 messages, as Slack's own tab has them when it does: answered there by the same paths.
    static func machineMessages(_ items: [MachineInbox.Item], _ slack: SlackInbox = .shared) -> [InboxQueue.Message] {
        items.filter { $0.kind == .slack && $0.priority == .p0 }.map { item in
            let id = String(item.key.dropFirst("slack:".count))
            if let known = slack.item(id) {
                return InboxQueue.Message(source: .slack, itemId: id, author: known.author.name, place: SlackWords.place(known.channel), text: item.why, since: item.since ?? known.arrivedAt)
            }
            // "#incidents @mika", as the machine names it.
            let parts = item.title.components(separatedBy: " @")
            return InboxQueue.Message(source: .slack, itemId: id, author: parts.count > 1 ? parts[parts.count - 1] : item.title, place: parts[0], text: item.why, since: item.since ?? .distantPast)
        }
    }

    /// The pull requests the Luna machine is working on: its task runs or is queued. One that needs
    /// you, or only watches, leaves its pull request waiting on you here.
    nonisolated static func machineAtWork(_ prs: [GitHubPullRequest]) -> Set<String> {
        Set(prs.filter { $0.machine?.job?.isWorking == true }.map(\.id))
    }

    /// Who asks: a session Luna runs ("Codex in the assistant"), else the terminal's.
    static func asker(_ sessionId: String, state: IslandState, _ c: Collaborators) -> InboxQueue.Asker {
        if let own = c.sessions.sessions.first(where: { $0.agentSessionId == sessionId }) {
            return InboxQueue.Asker(who: "\(own.kind.displayName) in \(own.title)", project: own.cwd.lastPathComponent)
        }
        let task = state.tasks.first { $0.id == HookServer.taskId(forSession: sessionId) }
        return InboxQueue.Asker(who: "Claude Code", project: task?.name)
    }

    /// A proposal as the queue shows it.
    static func proposal(_ card: ProposalBook.Card) -> InboxQueue.Proposal {
        InboxQueue.Proposal(id: card.id, session: card.session, title: card.content.heading, destination: card.content.destination, who: card.who, since: card.since)
    }

    /// What the card needs of a ticket.
    static func ticket(_ t: BoardTask, board: Board, _ runs: RunController = .shared) -> InboxQueue.Ticket {
        let since = BoardClocks.stageSince(t)
        return InboxQueue.Ticket(display: board.displayId(of: t) ?? "“\(t.title)”", title: t.title,
                                 project: board.project(t.projectId)?.name,
                                 stage: BoardLogic.stage(of: t).name, priority: t.effectivePriority,
                                 criteria: t.acceptance, estimateMinutes: t.estimateMinutes, subtasks: t.checklist.count,
                                 questions: t.comments.filter { $0.kind == .question && $0.at >= since }.count,
                                 canStart: runs.canStart(t))
    }
}

/// When the Inbox's card holds the island's keys (`InboxDeck`), pure: where
/// the card is, when it takes them, and which keys it answers there.
enum InboxCardKeys {
    /// Where the card is drawn: the Inbox's queue (`.inbox`, `.inboxZero`),
    /// docked in a waiting session (`.session`), or nowhere.
    enum Place: Equatable, Sendable {
        case none, inbox
        case docked(String)
    }

    nonisolated static func place(showing: Bool, dockShown: Bool, docked: String?) -> Place {
        if showing { return .inbox }
        if dockShown, let docked { return .docked(docked) }
        return .none
    }

    /// Whether the card takes the keys as it comes up: the Inbox the user
    /// opened (a tab, the count, the rung), never one that opened unasked; a
    /// docked card only in a session the user's own click just opened — one
    /// docking under a session being typed into would turn its ↩ into Allow.
    nonisolated static func takesAtOnce(_ place: Place, unasked: Bool, clickedJustNow: Bool) -> Bool {
        switch place {
        case .inbox: !unasked
        case .docked: clickedJustNow
        case .none: false
        }
    }

    /// The pointer coming to the island (or a press on it) gives a card up
    /// without the keys its keys.
    nonisolated static func takesOnPointer(_ place: Place, keysHeld: Bool) -> Bool {
        place != .none && !keysHeld
    }

    /// A key reaches the card only while the island is open on it: the
    /// Inbox's views for the queue, the session for a docked card.
    nonisolated static func accepts(_ place: Place, view: IslandView, open: Bool) -> Bool {
        guard open else { return false }
        switch place {
        case .inbox: return view == .inbox || view == .inboxZero
        case .docked: return view == .session
        case .none: return false
        }
    }

    /// The keys a docked card answers: its own (↩ ⌫ 1–4 ⌘↩, esc closes);
    /// the queue's ← → ⇥ and S stay the Inbox's.
    nonisolated static func handles(_ key: InboxQueue.Key, at place: Place) -> Bool {
        switch place {
        case .inbox: return true
        case .none: return false
        case .docked:
            switch key {
            case .primary, .refuse, .pick, .openInWindow, .close: return true
            case .step, .skip, .snooze: return false
            }
        }
    }
}
