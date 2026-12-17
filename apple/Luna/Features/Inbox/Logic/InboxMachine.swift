import Foundation
import LunaMachine
import Observation

/// The Inbox from the Luna machine, in both builds:
/// what the window's Inbox, the notch's, the counts and Up next draw while it
/// is on. `MachineInboxDomain` is the source; none, and everything here is as
/// it always was. Only what the machine reads comes from it: the tickets once
/// it keeps the board, the pull requests once it reads GitHub, Slack once it
/// reads Slack. What this Mac still reads itself it still derives itself, and
/// never both. Held requests of this Mac's sessions and Teams are always local.
@MainActor
protocol InboxMachineSource: AnyObject {
    /// Everything that waits, as the machine lists it, the marks on their way on top.
    var items: [MachineInbox.Item] { get }
    var digest: MachineDigest? { get }
    /// Why nothing can be changed now; nil while it is live.
    var refusal: String? { get }
    /// When it was last read; nil before.
    var readAt: Date? { get }
    /// Whether the machine makes notices; nil before it said.
    var makesNotices: Bool? { get }

    /// Nil when it went through, else why not. `rev` is what it stood at when it is no longer listed (an undo).
    func mark(_ key: String, _ mark: InboxMark, rev: Int?) async -> String?
    /// What its last mark left it at.
    func rev(of key: String) -> Int?
    func approveAll(_ gates: InboxApproveAll) async throws -> [InboxApproved.Result]
    func digestSeen() async -> String?
    func refresh()
}

@MainActor
@Observable
final class InboxMachine {
    static let shared = InboxMachine()

    /// What the machine reads in place of this Mac.
    struct Reads: Equatable, Sendable {
        var tickets = false, github = false, slack = false

        func has(_ kind: MachineInbox.Kind) -> Bool {
            switch kind {
            case .ticket, .budget, .jira: tickets
            case .pr: github
            case .slack: slack
            case .ticketDraft, .complianceDraft, .base, .mcp, .unknown: true
            }
        }

        func has(_ notice: MachineNotice) -> Bool {
            switch notice.ref.entity {
            case "pr": github
            case "slack": slack
            default: tickets
            }
        }
    }

    private(set) var source: (any InboxMachineSource)?
    /// What its last approve-all answered, row by row; until it is closed.
    private(set) var results: [Result] = []

    /// The last one marked done, while it can be taken back.
    private(set) var lastDone: Done?
    /// Who reads what; the tests and the snapshots hand in their own.
    @ObservationIgnored var readsNow: @MainActor () -> Reads

    init(reads: @escaping @MainActor () -> Reads = InboxMachine.liveReads) { readsNow = reads }

    var reads: Reads { readsNow() }
    var isOn: Bool { source != nil }

    func take(_ source: (any InboxMachineSource)?) {
        if self.source !== source { self.source = source; results = []; lastDone = nil }
    }

    /// What waits, of what the machine reads; nil while the machine has no say here.
    var items: [MachineInbox.Item]? {
        guard let source else { return nil }
        let reads = self.reads
        return source.items.filter { reads.has($0.kind) }
    }

    /// Whether the machine has told it makes no notices: what Luna reads of it is then said as before.
    var makesNoNotices: Bool { source?.makesNotices == false }

    // MARK: The digest

    /// What the notch says of it: never before it was looked at once, whose whole history it would be.
    var digestLine: String? {
        guard reads.tickets, let digest = source?.digest, digest.sinceAt != nil, let line = digest.line else { return nil }
        return line
    }

    /// Home's one line: the machine's, then what this Mac noted of its own.
    nonisolated static func away(machine: String?, local: String?) -> String? {
        guard let machine else { return local }
        return awayHead + [machine, local.map(short)].compactMap { $0 }.joined(separator: " · ")
    }

    /// Everything in it was looked at; nil when it went through, else why not.
    @discardableResult
    func digestSeen() async -> String? { await source?.digestSeen() }

    nonisolated static let awayHead = "While you were away: "
    /// Home's card has half the room: the line without its head.
    nonisolated static func short(_ line: String) -> String { line.hasPrefix(awayHead) ? String(line.dropFirst(awayHead.count)) : line }

    // MARK: What you do

    /// Nil when it went through, else why not.
    func mark(_ key: String, _ mark: InboxMark) async -> String? {
        guard let source else { return "The Inbox isn't the Harness's." }
        if let why = source.refusal { return why }
        return await source.mark(key, mark, rev: nil)
    }

    struct Done: Identifiable, Equatable {
        let id = UUID()
        let key: String
        let name: String
        let rev: Int
    }

    /// Done, and taken back for a moment.
    func done(_ item: MachineInbox.Item, name: String) async -> String? {
        if let why = await mark(item.key, .done(true)) { return why }
        lastDone = source?.rev(of: item.key).map { Done(key: item.key, name: name, rev: $0) }
        return nil
    }

    func undoDone() async -> String? {
        guard let source, let last = lastDone else { return nil }
        lastDone = nil
        if let why = source.refusal { return why }
        return await source.mark(last.key, .done(false), rev: last.rev)
    }

    func forgetDone(_ id: UUID) { if lastDone?.id == id { lastDone = nil } }

    /// A ticket's row of an approve-all, as it is shown.
    struct Result: Identifiable, Equatable {
        let id: String
        let name: String
        /// Nil: approved.
        let why: String?
    }

    func approveAll(_ gates: [GateTarget], split: MachineInbox.Split = .approve) async {
        guard let source else { return }
        let names = Dictionary(gates.map { ($0.ticket.id, $0.name) }) { a, _ in a }
        let body = InboxApproveAll(split: split, gates: gates.map { .init(taskId: $0.ticket.id, gate: $0.gate) })
        do {
            let answered = try await source.approveAll(body)
            results = Self.results(gates, answered)
        } catch is CancellationError {
        } catch {
            let why = MachineBacking.words(error)
            results = gates.map { Result(id: $0.ticket.id, name: names[$0.ticket.id] ?? $0.name, why: why) }
        }
        source.refresh()
    }

    /// Every gate asked has a row: one the machine didn't answer for says so.
    nonisolated static func results(_ gates: [GateTarget], _ answered: [InboxApproved.Result]) -> [Result] {
        gates.map { gate in
            let row = answered.first { $0.taskId == gate.ticket.id }
            let why = row.map { $0.ok ? nil : $0.message ?? $0.error ?? "The Harness didn't say why." } ?? "The Harness didn't answer for it."
            return Result(id: gate.ticket.id, name: gate.name, why: why)
        }
    }

    func closeResults() { results = [] }
    /// The snapshots' and the tests'.
    func show(_ results: [Result]) { self.results = results }
}

// MARK: - The window's rules, pure

extension InboxMachine {
    /// The source chips of the window's Inbox, one stream narrowed to where an item comes from. Slack's and Teams' follow them.
    enum Source: String, CaseIterable, Sendable {
        case all, tickets, pulls, setup

        var label: String {
            switch self {
            case .all: "All"
            case .tickets: "Tickets"
            case .pulls: "PRs"
            case .setup: "Setup"
            }
        }

        var symbol: String? {
            switch self {
            case .all: nil
            case .tickets: "checkmark.seal"
            case .pulls: "arrow.triangle.pull"
            case .setup: "slider.horizontal.3"
            }
        }

        var emptyLine: String {
            switch self {
            case .all: "Nothing needs you."
            case .tickets: "No ticket waits on you."
            case .pulls: "No pull request waits on you."
            case .setup: "Nothing waits on a setup."
            }
        }
    }

    /// What you will do with a row: it asks you now, or it waits on something else.
    enum Lane: Sendable { case needsYou, waiting }

    /// A stream's group, headed by its lane.
    struct Group: Identifiable, Equatable {
        let lane: Lane
        let rows: [Row]
        var id: String { lane == .needsYou ? "needs" : "waiting" }
        var title: String { lane == .needsYou ? "Needs you" : "Waiting" }
    }

    /// A row: what this Mac holds for you, or what the machine says waits.
    enum Row: Identifiable, Equatable {
        case local(Inbox.Item)
        case machine(MachineInbox.Item)

        var id: String {
            switch self {
            case .local(let item): item.id
            case .machine(let item): item.id
            }
        }

        var task: UUID? {
            switch self {
            case .local(let item): item.taskId
            case .machine(let item): item.taskId.flatMap(UUID.init(uuidString:))
            }
        }

        var since: Date {
            switch self {
            case .local(let item): item.since
            case .machine(let item): item.since ?? .distantPast
            }
        }

        var item: MachineInbox.Item? { if case .machine(let item) = self { item } else { nil } }

        /// A held request is answered: it is under Review.
        var split: MachineInbox.Split {
            switch self {
            case .local: .review
            case .machine(let item): item.split
            }
        }

        /// Where it comes from: a held request or a ticket's gate is a ticket; a pull request; the rest is a setup.
        var source: Source {
            switch self {
            case .local: .tickets
            case .machine(let item):
                switch item.kind {
                case .ticket: .tickets
                case .pr: .pulls
                case .budget, .jira, .ticketDraft, .complianceDraft, .base, .mcp, .slack, .unknown: .setup
                }
            }
        }

        /// A run gone quiet waits on something else; everything else asks you.
        var lane: Lane { split == .stale ? .waiting : .needsYou }

        /// Past its time, as the machine says.
        var overdue: Bool { item?.overdue == true }

        /// P0 first; none last.
        var priority: Int { item?.priority.flatMap(InboxSay.priority)?.rank ?? 9 }
    }

    /// Held requests and the machine's items but its Slack threads, which Slack's chip holds.
    nonisolated static func rows(asks: [Inbox.Item], items: [MachineInbox.Item]) -> [Row] {
        asks.map(Row.local) + items.filter { $0.kind != .slack }.map(Row.machine)
    }

    /// The stream for a chip: what asks you first, late and pressing on top (overdue, then P0 to P3, then oldest), then what waits.
    nonisolated static func stream(_ rows: [Row], source: Source) -> [Group] {
        let held = rows.filter { source == .all || $0.source == source }
        func ordered(_ lane: Lane) -> [Row] {
            held.filter { $0.lane == lane }.sorted {
                if $0.overdue != $1.overdue { return $0.overdue }
                if $0.priority != $1.priority { return $0.priority < $1.priority }
                return $0.since < $1.since
            }
        }
        return [Lane.needsYou, .waiting].compactMap { lane in
            let rows = ordered(lane)
            return rows.isEmpty ? nil : Group(lane: lane, rows: rows)
        }
    }

    /// The chips: All with the one count (the sum of the others), the machine's sources, then Slack's and Teams'.
    nonisolated static func chips(_ rows: [Row], more: [Inbox.Tab]) -> [Inbox.Tab] {
        let sources = Source.allCases.filter { $0 != .all }.map { source in
            Inbox.Tab(id: source.rawValue, label: source.label, symbol: source.symbol, count: rows.filter { $0.source == source }.count)
        }
        let all = sources.reduce(0) { $0 + $1.count } + more.reduce(0) { $0 + $1.count }
        return [Inbox.Tab(id: Source.all.rawValue, label: Source.all.label, count: all)] + sources.filter { $0.count > 0 || $0.id == Source.tickets.rawValue } + more
    }

    /// The chip shown for a kept one: a source Slack or Teams no longer offers, or an old tab's name, is All.
    nonisolated static func chip(_ kept: String, more: [Inbox.Tab]) -> String {
        Source(rawValue: kept) != nil || more.contains { $0.id == kept } ? kept : Source.all.rawValue
    }

    /// The tab `by` away, round the end.
    nonisolated static func step(_ ids: [String], from id: String, _ by: Int) -> String {
        guard !ids.isEmpty, let i = ids.firstIndex(of: id) else { return ids.first ?? id }
        return ids[((i + by) % ids.count + ids.count) % ids.count]
    }

    /// The row a step away, held at the ends; the first when none is picked.
    nonisolated static func walk(_ ids: [String], from id: String?, _ by: Int) -> String? {
        guard let id, let i = ids.firstIndex(of: id) else { return by > 0 ? ids.first : ids.last }
        return ids[min(max(0, i + by), ids.count - 1)]
    }

    /// A person's word for a split, the row's pill.
    nonisolated static func pill(_ split: MachineInbox.Split) -> String {
        switch split {
        case .approve: "Approve"
        case .review: "Review"
        case .failed: "Failed"
        case .stale: "Stale"
        case .reply: "Reply"
        case .decide: "Decide"
        case .pr: "PR"
        case .machine: "Harness"
        case .unknown: "Waits"
        }
    }

    nonisolated static func symbol(_ item: MachineInbox.Item) -> String {
        switch item.kind {
        case .ticket:
            switch item.split {
            case .approve: "checkmark.seal"
            case .failed: "exclamationmark.triangle"
            case .stale: "hourglass"
            default: "questionmark.circle"
            }
        case .pr: "arrow.triangle.pull"
        case .slack: "bubble.left"
        case .ticketDraft, .complianceDraft: "doc.text"
        case .base: "shippingbox.circle"
        case .budget: "dollarsign.circle"
        case .jira: "link"
        case .mcp: "key"
        case .unknown: "tray"
        }
    }

    /// Where `o`, ↩ and Open take an item.
    enum Place: Equatable, Sendable {
        case ticket(UUID)
        case pull(URL)
        case slack(String)
        case machine(MachineView)
        case machineSettings
        case nowhere
    }

    nonisolated static func place(_ item: MachineInbox.Item) -> Place {
        switch item.kind {
        case .pr: return pullURL(item.key).map(Place.pull) ?? .nowhere
        case .slack: return .slack(String(item.key.dropFirst("slack:".count)))
        case .ticketDraft: return .machine(.tickets)
        case .complianceDraft: return .machine(.compliance)
        case .base: return .machine(.repos)
        case .mcp: return .machineSettings
        case .ticket, .budget, .jira, .unknown: return item.taskId.flatMap(UUID.init(uuidString:)).map(Place.ticket) ?? .nowhere
        }
    }

    /// `pr:<owner>/<name>#<n>`, on github.com; nil for anything else. Each part is one a repository can have.
    nonisolated static func pullURL(_ key: String) -> URL? {
        guard key.hasPrefix("pr:"), let hash = key.lastIndex(of: "#"), let n = Int(key[key.index(after: hash)...]), n > 0 else { return nil }
        let parts = key[key.index(key.startIndex, offsetBy: 3)..<hash].split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        let repo = parts.count == 3 && parts[0] == "github.com" ? Array(parts.dropFirst()) : parts
        let fine = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.")
        guard repo.count == 2, repo.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." && $0.unicodeScalars.allSatisfy(fine.contains) }) else { return nil }
        return URL(string: "https://github.com/\(repo[0])/\(repo[1])/pull/\(n)")
    }

    /// A pull request's id as Git names it ("acme/app#7") from its key (`pr:github.com/acme/app#7`).
    nonisolated static func pullID(_ key: String) -> String? {
        guard key.hasPrefix("pr:") else { return nil }
        let id = String(key.dropFirst(3))
        return id.hasPrefix("github.com/") ? String(id.dropFirst("github.com/".count)) : id
    }

    /// The gates one yes answers together: the approve split's, each as it is shown.
    nonisolated static func together(_ items: [MachineInbox.Item], name: (MachineInbox.Item) -> String) -> [GateTarget] {
        items.compactMap { item in
            guard item.split == .approve, item.kind == .ticket, let id = item.taskId, let gate = item.gate, gate.together, item.action("approve")?.allowed != false else { return nil }
            return GateTarget(ticket: TicketTarget(id: id, name: name(item), seq: 0), gate: gate.id, kind: "together")
        }
    }

    /// The oldest, as Home's Up next says it: "LUNA-48", "approve plan", since when; its ticket, where it opens.
    struct Next: Equatable, Sendable {
        var name: String
        var why: String
        var since: Date?
        var ticket: UUID?
    }

    nonisolated static func next(_ item: MachineInbox.Item, board: Board) -> Next {
        let id: UUID? = if case .ticket(let id) = place(item) { id } else { nil }
        return Next(name: name(item, board: board) ?? item.title, why: item.why, since: item.since, ticket: id)
    }

    /// Its ticket's name on the board: "LUNA-48"; nil for an item of no ticket the board has.
    nonisolated static func name(_ item: MachineInbox.Item, board: Board) -> String? {
        guard let id = item.taskId.flatMap(UUID.init(uuidString:)), let t = board.tasks.first(where: { $0.id == id }) else { return nil }
        return board.displayId(of: t) ?? "“\(t.title)”"
    }
}

extension Inbox {
    /// What this Mac holds for you on the machine's board: a held request, or a session of its that waits.
    nonisolated static func asks(board: Board, facts: Facts, now: Date = Date()) -> [Item] {
        sorted(board.tasks.filter { !$0.isDone }.compactMap { item(for: $0, board: board, facts: facts, now: now) }.filter { $0.split == .answer }, board: board)
    }
}

// MARK: - The pane's layers

extension InboxMachine {
    /// What the Inbox's pane says of a row, as the Inbox Wide Pane Study's five layers: the eyebrow and status line (the decision), one
    /// sentence per verb (what happens if you act), and the few facts that matter. Pure, derived in the app from the kind, the split,
    /// the ticket and the pull request Luna already has; a line nothing supports is left out, never made up.
    /// Derived (the machine sends no text for them): every consequence, the eyebrow and the setup facts. Real: the status's wait, the
    /// ticket's risk, size, estimate, criteria and project, the pull request's checks, review and merge state.
    struct Layers: Equatable {
        struct Consequence: Equatable { let verb: String; let text: String }
        struct Fact: Equatable {
            enum Tone: Equatable { case plain, good, warn, bad }
            let label: String
            let value: String
            var tone = Tone.plain
        }
        var eyebrow: String
        var status: String
        var consequences: [Consequence] = []
        var facts: [Fact] = []
    }

    nonisolated static func layers(_ row: Row, ticket: MachineTicket?, pull: GitPull?, project: String?, now: Date) -> Layers {
        let waited = row.since == .distantPast ? nil : Inbox.span(max(0, now.timeIntervalSince(row.since)))
        var facts: [Layers.Fact] = []
        if let waited { facts.append(.init(label: "Waiting", value: waited, tone: row.overdue ? .bad : .plain)) }
        if let project { facts.append(.init(label: "Project", value: project)) }
        let put = Layers.Consequence(verb: "Snooze", text: "Hides it until the time you pick; it comes back earlier if it becomes something else.")
        let done = Layers.Consequence(verb: "Done", text: "Takes it off this list until it becomes something else. Nothing is answered.")
        switch row {
        case .local(let item):
            let asks = item.approval != nil ? "A tool is waiting for your yes" : item.question != nil ? "A session asked you a question" : "A session waits on you"
            var out = Layers(eyebrow: item.approval != nil ? "Permission" : item.question != nil ? "Question" : "Asks you", status: "\(asks)" + (waited.map { " · \($0)" } ?? ""), facts: facts)
            out.facts.insert(.init(label: "Ticket", value: item.ticket), at: 0)
            if item.approval != nil {
                out.consequences = [.init(verb: "Allow", text: "The session runs it now."), .init(verb: "Deny", text: "The session is told no and goes on without it.")]
            } else if item.question != nil {
                out.consequences = [.init(verb: "Answer", text: "Your answer goes to the session, which carries on with it.")]
            }
            return out
        case .machine(let item):
            let off = item.actions.filter { !$0.allowed }
            let offLine = off.compactMap { a in a.reason.map { "\(a.id.replacingOccurrences(of: "_", with: " ").sentence) is off: \($0)" } }.joined(separator: " ")
            var out = Layers(eyebrow: "", status: "", facts: facts)
            let snoozeDone = off.contains { $0.id == "done" || $0.id == "snooze" } ? [] : [put, done]
            switch item.kind {
            case .ticket, .budget, .jira, .unknown:
                let state = ticket?.state ?? ""
                if let r = ticket?.card.record {
                    if let risk = r.risk { out.facts.append(.init(label: "Risk", value: risk.sentence, tone: risk == "high" ? .bad : risk == "medium" ? .warn : .good)) }
                    out.facts.append(.init(label: "Size", value: r.size.uppercased()))
                }
                if let m = ticket?.plan.estimateMinutes { out.facts.append(.init(label: "Estimate", value: BoardLogic.duration(minutes: m))) }
                if let t = ticket, t.criteriaTotal > 0 { out.facts.append(.init(label: "Criteria", value: "\(t.criteriaDone) of \(t.criteriaTotal)")) }
                switch item.split {
                case .approve:
                    let ship = state == "awaiting_ship"
                    let approval = ReviewWords.approval(ticket)
                    out.eyebrow = ticket.map(TicketWords.postsReview) == true ? "Review to post" : ship ? "Ship decision" : state == "awaiting_design" ? "Design sign-off" : "Plan approval"
                    out.status = "Waiting on you" + (waited.map { " · \($0)" } ?? "")
                    out.consequences = [.init(verb: approval.verb, text: approval.text),
                                        .init(verb: "Send back…", text: "The Harness revises it with your note, and asks again.")]
                case .failed:
                    out.eyebrow = "Run gave up"
                    out.status = "Stopped and waiting on you" + (waited.map { " · \($0)" } ?? "")
                    out.consequences = [.init(verb: "Retry…", text: "Starts the run again from where it stopped; the Harness asks again if it fails.")]
                case .stale:
                    out.eyebrow = "Gone quiet"
                    out.status = "Nothing heard from it" + (waited.map { " · \($0)" } ?? "")
                    out.consequences = [.init(verb: "Open", text: "Opens the ticket to see where it stands.")]
                case .review:
                    out.eyebrow = "Question"
                    out.status = "Waiting on your answer" + (waited.map { " · \($0)" } ?? "")
                    out.consequences = [.init(verb: "Answer", text: "Your answers go to the Harness, which carries on with them.")]
                default:
                    out.eyebrow = item.kind == .budget ? "Budget spent" : item.kind == .jira ? "Jira" : "Waits on you"
                    out.status = "Waiting on you" + (waited.map { " · \($0)" } ?? "")
                    if item.kind == .budget { out.consequences = [.init(verb: "Raise…", text: "Held work on the ticket starts again under the limit you set.")] }
                }
                if item.kind != .budget { out.consequences.append(.init(verb: "Open", text: "Opens the ticket page.")) }
                out.consequences += snoozeDone
            case .pr:
                if let p = pull {
                    out.eyebrow = p.split.label
                    let checks = GitInbox.checksCard(p.checks)
                    out.facts = [.init(label: "Checks", value: [checks.title, checks.tally].compactMap { $0 }.joined(separator: " · "),
                                       tone: p.checks.state == .failure ? .bad : p.checks.state == .success ? .good : .plain),
                                 .init(label: "Review", value: GitInbox.reviewCard(p).title, tone: p.pr.review == .changesRequested ? .warn : p.pr.review == .approved ? .good : .plain),
                                 .init(label: "Merge", value: GitInbox.mergeCard(p).title)] + out.facts
                } else {
                    out.eyebrow = "Pull request"
                }
                out.status = item.why + (waited.map { " · \($0)" } ?? "")
                out.consequences = [.init(verb: "Open in Git", text: "Opens the pull request in Git, where its threads, checks and the merge are acted on.")] + snoozeDone
            case .slack:
                out.eyebrow = "Slack"
                out.status = item.why
            case .ticketDraft, .complianceDraft:
                out.eyebrow = "Draft waiting"
                out.status = "Nothing leaves before you approve" + (waited.map { " · \($0)" } ?? "")
                out.consequences = [.init(verb: "Read it", text: "Opens the draft in Harness mode, where you approve, edit or ignore it.")] + snoozeDone
            case .base:
                out.eyebrow = "Image approval"
                out.status = item.why
                out.consequences = [.init(verb: "Open Repos", text: "Opens the repository, where its image is approved. Until then builds run on the Harness's own image.")] + snoozeDone
            case .mcp:
                out.eyebrow = "Sign-in needed"
                out.status = item.why + (waited.map { " · \($0)" } ?? "")
                out.consequences = [.init(verb: "Settings", text: "Opens the Harness's settings, where you sign in. Sessions that use \(item.title) can't call it until you do.")] + snoozeDone
            }
            if !offLine.isEmpty { out.consequences.append(.init(verb: "Why not", text: offLine)) }
            return out
        }
    }
}
