import Foundation
import LunaMachine
import BuddyEngine

/// What sessions propose, waiting on you (Labs: Session tools with the Luna
/// machine's tickets). An agent's tools are never asked about by their CLI
/// (Claude and Codex pass Luna's own), so the consent is here: a call only
/// shows a card, and only your click on it (`accept`) sends, once, exactly
/// the snapshot the card drew. The call waits up to five minutes; an answer
/// after that goes as a message. A card is its session's and goes with it.
@MainActor
@Observable
final class ProposalDesk {
    static let shared = ProposalDesk()
    nonisolated static let ticketsAtMost = ProposalReader.ticketsAtMost

    enum Outcome: Sendable { case answered, stillOpen, replaced, closed }

    private(set) var book = ProposalBook()
    @ObservationIgnored private let held: HeldAsk<Outcome>
    @ObservationIgnored private let port: () -> ProposalPort
    /// A message to the session that asked, from your click on a card whose call stopped waiting.
    @ObservationIgnored private let tell: @MainActor (UUID, String) -> Void
    /// Whether the session's turn still goes: one that was stopped has no call to answer.
    @ObservationIgnored private let working: @MainActor (UUID) -> Bool
    /// "LUNA-61" of a ticket that was made.
    @ObservationIgnored private let name: @MainActor (_ project: String?, _ number: Int?, _ id: String) -> String
    @ObservationIgnored private let isOn: () -> Bool
    @ObservationIgnored private var watching = false
    /// What became of one whose session is gone, said to you.
    @ObservationIgnored private let say: @MainActor (String) -> Void
    /// The same proposal on what it is about now; nil when it can't be made any more.
    @ObservationIgnored private let current: @MainActor (ProposalContent, UUID) -> ProposalContent?
    @ObservationIgnored private let turn: @MainActor (UUID) -> Int?
    /// The turn each call waits in.
    @ObservationIgnored private var askedIn: [UUID: Int] = [:]
    @ObservationIgnored private let now: () -> Date
    /// When each revision was drawn, by card.
    private var drawn: [UUID: (revision: Int, at: Date)] = [:]
    /// A revised card takes no click before it could be read.
    nonisolated static let readFor: TimeInterval = 1

    init(holdFor: Duration = SessionAsks.holdFor, isOn: @escaping () -> Bool = { SessionToolDesk.isOn() }, port: @escaping () -> ProposalPort = { .live },
         tell: @escaping @MainActor (UUID, String) -> Void = ProposalDesk.send,
         working: @escaping @MainActor (UUID) -> Bool = ProposalDesk.isWorking,
         current: @escaping @MainActor (ProposalContent, UUID) -> ProposalContent? = { SessionToolDesk.shared.current($0, session: $1) },
         say: @escaping @MainActor (String) -> Void = ProposalDesk.say,
         turn: @escaping @MainActor (UUID) -> Int? = ProposalDesk.turn, now: @escaping () -> Date = Date.init, name: @escaping @MainActor (String?, Int?, String) -> String = ProposalDesk.ticketName,
         sleep: (@MainActor (Duration) async -> Void)? = nil) {
        held = HeldAsk(holdFor: holdFor, sleep: sleep)
        self.isOn = isOn
        self.port = port
        self.tell = tell
        self.working = working
        self.current = current
        self.say = say
        self.turn = turn
        self.now = now
        self.name = name
    }

    /// What shows in a session's thread: what waits, what goes, what went until it is put away.
    func cards(of session: UUID) -> [ProposalBook.Card] {
        // One on its way is shown whatever else: it can't be called back.
        book.cards(of: session).filter { $0.phase == .sending || (isOn() && $0.phase != .refused) }
    }
    /// What waits on you, for the Inbox.
    var waiting: [ProposalBook.Card] { isOn() ? book.open.filter(\.isOpen) : [] }

    /// A hand-off of this ticket is on its way.
    func isHandingOver(_ ticket: String) -> Bool {
        book.cards.contains { card in
            guard card.phase == .sending, case .handOff(let handOff) = card.content.act else { return false }
            return handOff.ticket == ticket
        }
    }

    /// A card of the session's waits on you: it isn't closed by itself.
    func waits(in session: UUID) -> Bool { waiting.contains { $0.session == session } }

    /// A test's own.
    func show(_ book: ProposalBook) { if HookServer.isTestHost { self.book = book } }

    // MARK: From a tool

    /// Shows the card and waits; nothing is sent.
    func propose(_ content: ProposalContent, session: UUID, who: String, unverified: Bool = false, replacing: UUID? = nil) async -> LunaMCPHost.ToolResult {
        guard isOn() else { return .init(text: SessionToolDesk.off, isError: true) }
        watchClosing()
        let card: ProposalBook.Card
        switch book.propose(content, session: session, who: who, unverified: unverified, replacing: replacing, at: Date()) {
        case .failure(let refusal): return .init(text: refusal.words, isError: true)
        case .success(let made):
            card = made.card
            if made.revised {
                held.finish(card.id, .replaced)
                refusals[card.id] = nil
            }
        }
        askedIn[card.id] = turn(session)
        let outcome = await held.wait(card.id, late: .stillOpen)
        return .init(text: reply(outcome, card: card.id), isError: outcome == .closed)
    }

    /// What one came to, for you.
    nonisolated static func came(_ card: ProposalBook.Card) -> String {
        [card.made.isEmpty ? nil : "done, \(card.made.joined(separator: ", "))", card.failures.isEmpty ? nil : "not done: \(card.failures.joined(separator: "; "))"].compactMap { $0 }.joined(separator: ". ")
    }

    private func reply(_ outcome: Outcome, card id: UUID) -> String {
        switch outcome {
        case .answered, .stillOpen: book.card(id).map { "Proposal \(id.uuidString.lowercased()): " + ProposalBook.answer($0) } ?? "The proposal is gone."
        case .replaced: "A newer proposal of yours took its place: wait for that one's answer."
        case .closed: "The proposal is gone: its session closed, or the tools were turned off. Nothing was sent."
        }
    }

    func status(session: UUID, id: UUID?) -> LunaMCPHost.ToolResult {
        let cards = book.cards(of: session).filter { id == nil || $0.id == id }
        guard !cards.isEmpty else { return .init(text: id == nil ? "No proposal of yours." : "No proposal of yours has that id.", isError: id != nil) }
        return .init(text: cards.map { "\($0.id.uuidString.lowercased()) · \($0.content.heading) · \(ProposalBook.word($0))" + ($0.isOpen && $0.phase == .open ? "" : "\n  \(ProposalBook.answer($0))") }.joined(separator: "\n"))
    }

    // MARK: Your clicks

    /// Why the last click sent nothing, by card.
    private(set) var refusals: [UUID: String] = [:]

    /// The card, as it is now, is on screen.
    func shown(_ id: UUID, revision: Int) {
        guard let card = book.card(id), card.revision == revision, drawn[id]?.revision != revision else { return }
        drawn[id] = (revision, now())
    }

    /// Whether a click on it may be one on what it says: always on a first drawing, a moment after a revision's.
    func isReady(_ card: ProposalBook.Card) -> Bool {
        guard card.revision > 0 else { return true }
        guard let seen = drawn[card.id], seen.revision == card.revision else { return false }
        return now().timeIntervalSince(seen.at) >= Self.readFor
    }

    /// Your click: sends the ticked rows of the card exactly as it was drawn, once.
    func accept(_ id: UUID, shown: ProposalContent, rows: Set<String>) async {
        guard isOn() else { return }
        if let card = book.card(id), card.content == shown, !isReady(card) {
            refusals[id] = "It was just revised. Read it, then press again."
            return
        }
        if let card = book.card(id), card.isOpen, card.content == shown {
            guard let now = current(shown, card.session) else {
                refusals[id] = "It can't be done any more: the ticket isn't this session's, or a change of it is on its way."
                return
            }
            if now != shown {
                book.refresh(id, now)
                refusals[id] = "The ticket changed since you read this. Read it again."
                return
            }
        }
        switch book.accept(id, shown: shown, rows: rows) {
        case .failure(let refusal): refusals[id] = refusal.words
        case .success(let keys):
            refusals[id] = nil
            guard let card = book.card(id) else { return }
            let results = await send(card, keys: keys)
            book.landed(id, results)
            if let orphan = book.takeOrphan(id) { return say("A closed session's “\(orphan.content.heading)”: " + Self.came(orphan)) }
            answer(id)
        }
    }

    /// Not now, your click.
    func refuse(_ id: UUID) {
        guard let card = book.refuse(id) else { return }
        refusals[id] = nil
        answer(card.id)
    }

    /// A card that ended, put away.
    func dismiss(_ id: UUID) {
        book.dismiss(id)
        refusals[id] = nil
        drawn[id] = nil
    }

    /// The call that waits hears it; with none, or a turn that was stopped, the session is told.
    private func answer(_ id: UUID) {
        guard let card = book.card(id) else { return }
        let wasWaiting = held.finish(id, .answered)
        // A turn that was stopped, or one before this: its call is nobody's, so the session is told.
        let sameTurn = askedIn.removeValue(forKey: id) == turn(card.session)
        if wasWaiting, sameTurn, working(card.session) { return }
        tell(card.session, "\(card.content.heading): \(ProposalBook.answer(card))")
    }

    // MARK: Sending

    private func send(_ card: ProposalBook.Card, keys: [String]) async -> [String: ProposalBook.RowState] {
        if case .tickets(let all) = card.content.act { return await make(all.filter { keys.contains($0.key) }) }
        let key = "proposal:\(card.id.uuidString.lowercased())", port = port()
        do {
            let done: String
            switch card.content.act {
            case .tickets: return [:]
            case .handOff(let handOff):
                try await port.handOff(handOff, card.session)
                done = "handed to the Harness's pipeline, which starts"
            case .startWork(let ticket):
                try await port.bind(ticket, card.session)
                done = "the ticket is this session's: task_read reads it"
            case .reportPull(let ticket, let repo, let number, let branch):
                try port.pull(ticket, card.session, repo, number, branch)
                done = "reported \(repo)#\(number): the Harness reads it from now on"
            case .jiraComment(let ref, let body):
                try await port.jiraComment(ref, body, key)
                done = "commented on \(ref.key)"
            case .jiraIssue(let issue): done = "made \(try await port.jiraIssue(issue, key))"
            case .slackReply(let item, let text):
                try await port.slackReply(item, text, key)
                done = "replied in Slack"
            case .githubComment(let repo, let number, let body):
                try await port.githubComment(repo, number, body, key)
                done = "commented on \(repo)#\(number)"
            case .githubReply(let repo, let number, let thread, let body):
                try await port.githubReply(repo, number, thread, body, key)
                done = "replied on \(repo)#\(number)"
            case .githubPull(let pr): done = "opened \(try await port.githubPull(pr, key))"
            }
            return [ProposalContent.only: .done(done)]
        } catch { return [ProposalContent.only: Self.failure(error)] }
    }

    private func make(_ rows: [ProposalContent.Ticket]) async -> [String: ProposalBook.RowState] {
        do {
            let answer = try await port().tickets(rows)
            return Dictionary(answer.tickets.compactMap { made -> (String, ProposalBook.RowState)? in
                guard let row = rows.first(where: { $0.key == made.ref }) else { return nil }
                let named = name(row.project, made.number, made.id)
                if let start = made.start, !start.ok { return (row.key, .failed("\(named) is made but didn't start: \(start.message ?? start.error ?? "the Harness didn't say why")", retry: true)) }
                return (row.key, .done(named))
            }, uniquingKeysWith: { a, _ in a })
        } catch {
            // All of a batch or none: the row it names is why the others weren't made either.
            let failed = Self.failure(error)
            guard case .failed(let why, let retry) = failed else { return [:] }
            let named = rows.filter { why.contains($0.key) }
            let said = named.reduce(why) { $0.replacingOccurrences(of: $1.key, with: "“\($1.title)”") }
            return Dictionary(uniqueKeysWithValues: rows.map { row in
                named.isEmpty ? (row.key, failed) : named.contains(row) ? (row.key, .failed(said, retry: false)) : (row.key, .failed("Not made: it goes with the others, or not at all.", retry: retry))
            })
        }
    }

    /// One that may have gone is never sent again by itself, and never again under this key.
    nonisolated static func failure(_ error: any Error) -> ProposalBook.RowState {
        guard let error = error as? MachineError else { return .failed(error.localizedDescription, retry: true) }
        if error.refusal == .idempotencyPending { return .failed("It may have gone: look there before asking again. \(error.message)", retry: false) }
        return .failed(error.message, retry: true)
    }

    // MARK: Its session, the flags

    /// The session closed, or ended: its cards go, a waiting call hears so.
    func closed(session: UUID) {
        // Its call hears that it is being sent: it is.
        for card in book.cards(of: session) where card.phase == .sending { held.finish(card.id, .answered) }
        for id in book.closed(session) {
            refusals[id] = nil
            drawn[id] = nil
            askedIn[id] = nil
            held.finish(id, .closed)
        }
    }

    /// The tools were turned off: nothing stays open.
    func closeAll() {
        for session in Set(book.cards.map(\.session)) { closed(session: session) }
    }

    private func watchClosing() {
        guard !watching, self === Self.shared else { return }
        watching = true
        AgentSessionStore.shared.watch(status: { _, _ in }, closed: { [weak self] s in self?.closed(session: s.id) })
        FeatureFlags.shared.onChange(of: .sessionsPro) { [weak self] on in if !on { self?.closeAll() } }
    }

    static func send(_ session: UUID, _ text: String) {
        if let outside = OutsideTools.shared.agentSession(of: session) {
            HookServer.shared.send(.submit(text), to: outside)
        } else {
            Task { try? await AgentSessionStore.shared.send(text, to: session, yours: false) }
        }
    }

    static func isWorking(_ session: UUID) -> Bool {
        if let outside = OutsideTools.shared.agentSession(of: session) {
            return IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: outside) }.map { ![.idle, .finished, .error].contains($0.state) } ?? false
        }
        return AgentSessionStore.shared.sessions.first { $0.id == session }?.isBusy == true
    }

    /// By the buddy, as the board's own lines are, and at the window's foot.
    static func say(_ line: String) {
        guard !HookServer.isTestHost else { return }
        PlanSay.shared.say(PlanNudge(kind: .due, text: line))
        BoardStore.shared.refuse(line)
    }

    static func turn(_ session: UUID) -> Int? {
        guard let outside = OutsideTools.shared.agentSession(of: session) else { return AgentSessionStore.shared.turn(of: session) }
        return IslandState.shared.tasks.first { $0.id == HookServer.taskId(forSession: outside) }?.turnStartedAt.map { Int($0.timeIntervalSince1970 * 1000) }
    }

    static func ticketName(_ project: String?, _ number: Int?, _ id: String) -> String {
        let prefix = project.flatMap { BoardStore.shared.tickets?.planner.projects.visible[$0]?.prefix }
        guard let prefix, let number else { return String(id.prefix(8)) }
        return BoardLogic.displayId(prefix: prefix, number: number)
    }
}

extension ProposalContent {
    /// The card's heading: "Create 6 tickets".
    var heading: String {
        switch act {
        case .tickets(let rows): (rows.count == 1 ? "Create 1 ticket" : "Create \(rows.count) tickets") + (starts(keys).isEmpty ? "" : " and start \(starts(keys).count)")
        case .handOff: "Hand the ticket to the Harness"
        case .startWork: "Work the ticket in this session"
        case .reportPull(_, let repo, let number, _): "Report \(repo)#\(number) as the ticket's"
        case .jiraComment(let ref, _): "Comment on \(ref.key)"
        case .jiraIssue: "Create a Jira issue"
        case .slackReply: "Reply in Slack"
        case .githubComment(let repo, let number, _): "Comment on \(repo)#\(number)"
        case .githubReply(let repo, let number, _, _): "Reply on \(repo)#\(number)"
        case .githubPull(let pr): "Open a pull request in \(pr.repo)"
        }
    }

    /// The one button that sends: "Create these 6 tickets".
    func button(_ ticked: [String]) -> String {
        switch act {
        case .tickets:
            ticked.count == 1 ? "Create this ticket" + (starts(ticked).isEmpty ? "" : " and start it")
                : "Create these \(ticked.count) tickets" + (starts(ticked).isEmpty ? "" : " and start \(starts(ticked).count)")
        case .handOff: "Hand it over"
        case .startWork: "Start work"
        case .reportPull: "Report it"
        case .jiraComment, .githubComment: "Post the comment"
        case .jiraIssue: "Create the issue"
        case .slackReply, .githubReply: "Send the reply"
        case .githubPull: "Open the pull request"
        }
    }

    /// "Nothing is created until you press it".
    func promise(_ ticked: [String]) -> String {
        switch act {
        case .tickets where !starts(ticked).isEmpty: "Nothing is created or started until you press it"
        case .tickets, .jiraIssue: "Nothing is created until you press it"
        case .handOff, .startWork: "Nothing starts until you press it"
        case .reportPull, .jiraComment, .slackReply, .githubComment, .githubReply, .githubPull: "Nothing is sent until you press it"
        }
    }

    /// Which of these rows start the machine's pipeline.
    private func starts(_ rows: [String]) -> [String] {
        guard case .tickets(let tickets) = act else { return [] }
        return tickets.filter { $0.start && rows.contains($0.key) }.map(\.key)
    }

    /// The text that goes out, whole.
    var outgoing: String? {
        switch act {
        case .tickets, .startWork: nil
        case .reportPull: because
        case .handOff(let handOff):
            [handOff.branch.map { "Branch: \($0)" }, handOff.note].compactMap { $0 }.joined(separator: "\n\n").nonEmpty
        case .jiraComment(_, let body), .githubComment(_, _, let body), .githubReply(_, _, _, let body): body
        case .jiraIssue(let issue): [issue.summary, issue.description].filter { !$0.isEmpty }.joined(separator: "\n\n")
        case .slackReply(_, let text): text
        case .githubPull(let pr): [pr.title, pr.body].compactMap { $0 }.joined(separator: "\n\n")
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
