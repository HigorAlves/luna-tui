import Foundation

/// The proposals sessions have open, and what became of each: what may be shown, what one click may send,
/// what is left after a part of it failed. It holds and decides; the caller sends, from the user's click only.
public struct ProposalBook: Equatable, Sendable {
    /// Where a row is.
    public enum RowState: Equatable, Sendable {
        case open
        case sending
        /// "LUNA-61".
        case done(String)
        /// Not done, in words. `retry` false: the same click again can't help.
        case failed(String, retry: Bool)
        /// The user left it out.
        case left

        public var isDone: Bool { if case .done = self { true } else { false } }
        var isLeft: Bool { self == .left }
        /// The machine's words as they can be drawn.
        var drawn: RowState {
            switch self {
            case .done(let what): .done(OutgoingText.line(what))
            case .failed(let why, let retry): .failed(OutgoingText.line(why), retry: retry)
            case .open, .sending, .left: self
            }
        }
    }

    public enum Phase: String, Equatable, Sendable { case open, sending, partly, done, refused }

    public struct Card: Equatable, Sendable, Identifiable {
        public let id: UUID
        public let session: UUID
        /// As it is now: one that is revised has another, and `revision` says so.
        public internal(set) var content: ProposalContent
        public internal(set) var revision = 0
        /// "Claude Code in Tighten the hook state".
        public let who: String
        public let since: Date
        public internal(set) var rows: [String: RowState]
        public internal(set) var phase: Phase
        /// The user's click was on it once: it is theirs until they put it away.
        public internal(set) var wasAccepted = false
        /// From a session outside Luna: who asks is its process's word.
        public let unverified: Bool
        /// Its session ended while it was on its way.
        public internal(set) var isOrphan = false
        /// An earlier one there may have gone: said on this one.
        public internal(set) var warning: String?

        /// It waits on the user.
        public var isOpen: Bool { phase == .open || phase == .partly }
        public func row(_ key: String) -> RowState { rows[key] ?? .open }
        /// What a click may still send.
        public var pending: [String] {
            content.keys.filter { key in
                switch row(key) {
                case .open: true
                case .failed(_, let retry): retry
                case .sending, .done, .left: false
                }
            }
        }
        /// Names of what was done, in order: "LUNA-61", "LUNA-62".
        public var made: [String] { content.keys.compactMap { if case .done(let name) = row($0) { name } else { nil } } }
        public var failures: [String] { content.keys.compactMap { if case .failed(let why, _) = row($0) { why } else { nil } } }
    }

    public static let openAtMost = 3
    /// Those of sessions outside Luna, in all.
    public static let outsideAtMost = 4
    /// Ended ones kept for `proposal_status`, a session.
    public static let keptAtMost = 12

    public private(set) var cards: [Card] = []
    /// Where one that was accepted failed, or may have gone, and its card is away: the next one there says it.
    private var leftThere: [String: String] = [:]
    public init() {}

    public func card(_ id: UUID) -> Card? { cards.first { $0.id == id } }
    public func cards(of session: UUID) -> [Card] { cards.filter { $0.session == session } }
    /// What waits on the user.
    public var open: [Card] { cards.filter { $0.isOpen || $0.phase == .sending } }

    /// A new one, or an open one revised where it stands, under its own id.
    public mutating func propose(_ content: ProposalContent, session: UUID, who: String, unverified: Bool = false, replacing: UUID? = nil, id: UUID = UUID(), at now: Date) -> Result<(card: Card, revised: Bool), ProposalRefusal> {
        var old: Card?
        if let replacing {
            guard let named = card(replacing), named.session == session else { return .failure(ProposalRefusal("No proposal of yours has that id.")) }
            guard named.isOpen || named.phase == .sending else { return .failure(ProposalRefusal("That proposal ended: \(Self.word(named)).")) }
            old = named
        } else if let place = content.place {
            old = cards(of: session).first { $0.content.place == place && ($0.isOpen || $0.phase == .sending) }
        }
        // Whoever asked, one that was accepted and isn't settled stays in the way: what may have gone is the user's to look at.
        if let unsettled = cards.first(where: { $0.wasAccepted && ($0.phase == .sending || $0.phase == .partly) && $0.content.says(thesame: content) }) {
            return .failure(ProposalRefusal(unsettled.phase == .sending
                ? "The user accepted one there and it is being sent: wait for its answer."
                // Another session's failure is its own to read.
                : "The user accepted one there and it failed, or may have gone\(unsettled.session == session ? " (\(unsettled.failures.joined(separator: "; ")))" : ""). It is theirs to retry or put away: propose nothing there until they do."))
        }
        if let old {
            guard !old.wasAccepted else {
                return .failure(ProposalRefusal("The user accepted that proposal" + (old.made.isEmpty ? "" : ", and a part of it is done (\(old.made.joined(separator: ", ")))") + ": it can't be replaced. Wait for its answer."))
            }
            guard let i = cards.firstIndex(where: { $0.id == old.id }) else { return .failure(ProposalRefusal("That proposal is gone.")) }
            revise(i, content)
            return .success((cards[i], true))
        }
        guard cards(of: session).filter({ $0.isOpen || $0.phase == .sending }).count < Self.openAtMost else {
            return .failure(ProposalRefusal("You already have \(Self.openAtMost) proposals open. Wait for an answer, or replace one."))
        }
        guard !unverified || cards.count(where: { $0.unverified && ($0.isOpen || $0.phase == .sending) }) < Self.outsideAtMost else {
            return .failure(ProposalRefusal("\(Self.outsideAtMost) proposals from sessions outside Luna are open already. Wait for an answer."))
        }
        var card = Card(id: id, session: session, content: content, who: OutgoingText.line(who, max: 160), since: now,
                        rows: Dictionary(uniqueKeysWithValues: content.keys.map { ($0, .open) }), phase: .open, unverified: unverified)
        card.warning = warning(content)
        cards.append(card)
        trim(session)
        return .success((card, false))
    }

    /// What to know before pressing: one there that may have gone, or a batch in the same project that isn't settled.
    private func warning(_ content: ProposalContent) -> String? {
        if let left = content.places.compactMap({ leftThere[$0] }).first { return left }
        let projects = content.projects
        let unsettled = cards.filter { $0.wasAccepted && ($0.phase == .sending || $0.phase == .partly) && $0.content != content }
        guard let project = unsettled.lazy.flatMap({ $0.content.projects }).first(where: { projects[$0.key] != nil })?.value else { return nil }
        return "An earlier batch in \(project) was accepted and isn't settled: some of its tickets may be made."
    }

    /// What it is about moved since it was drawn: the card is what it is now, and nothing was sent.
    public mutating func refresh(_ id: UUID, _ content: ProposalContent) {
        guard let i = cards.firstIndex(where: { $0.id == id }), cards[i].phase == .open, cards[i].content != content else { return }
        revise(i, content)
    }

    private mutating func revise(_ i: Int, _ content: ProposalContent) {
        cards[i].content = content
        cards[i].revision += 1
        cards[i].rows = Dictionary(uniqueKeysWithValues: content.keys.map { ($0, .open) })
        cards[i].warning = warning(content)
    }

    /// The user's click: the rows to send, once, and only as they were shown. A second click, a card that
    /// changed since it was drawn, or rows it doesn't have, send nothing.
    public mutating func accept(_ id: UUID, shown: ProposalContent, rows: Set<String>) -> Result<[String], ProposalRefusal> {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return .failure(ProposalRefusal("That proposal is gone.")) }
        guard cards[i].isOpen else { return .failure(ProposalRefusal("Already answered.")) }
        guard cards[i].content == shown else { return .failure(ProposalRefusal("The proposal changed since you read it.")) }
        let pending = cards[i].pending
        let send = pending.filter(rows.contains)
        guard !send.isEmpty else { return .failure(ProposalRefusal("Nothing is ticked.")) }
        if let why = Self.missing(cards[i], sending: Set(send)) { return .failure(ProposalRefusal(why)) }
        for key in pending { cards[i].rows[key] = send.contains(key) ? .sending : .left }
        cards[i].phase = .sending
        cards[i].wasAccepted = true
        return .success(send)
    }

    /// Why these rows can't go alone: one of them depends on a row that isn't made and isn't among them.
    public static func missing(_ card: Card, sending: Set<String>) -> String? {
        guard case .tickets(let tickets) = card.content.act else { return nil }
        for row in tickets where sending.contains(row.key) {
            for need in row.dependsOn where !sending.contains(need) && !card.row(need).isDone {
                let title = tickets.first { $0.key == need }?.title ?? "another"
                return "“\(row.title)” depends on “\(title)”: tick both, or neither."
            }
        }
        return nil
    }

    /// What became of the rows that were sent. One not answered was not done.
    public mutating func landed(_ id: UUID, _ results: [String: RowState]) {
        guard let i = cards.firstIndex(where: { $0.id == id }), cards[i].phase == .sending else { return }
        for (key, state) in cards[i].rows where state == .sending {
            cards[i].rows[key] = (results[key] ?? .failed("No answer came for it.", retry: true)).drawn
        }
        let rows = cards[i].rows.values
        let failed = rows.contains { if case .failed = $0 { true } else { false } }
        cards[i].phase = failed ? .partly : .done
        if !failed { for place in cards[i].content.places { leftThere[place] = nil } }
        trim(cards[i].session)
    }

    /// Not now, the user's click. What was done stays done.
    @discardableResult
    public mutating func refuse(_ id: UUID) -> Card? {
        guard let i = cards.firstIndex(where: { $0.id == id }), cards[i].isOpen else { return nil }
        leave(cards[i])
        for key in cards[i].content.keys where !cards[i].row(key).isDone { cards[i].rows[key] = .left }
        cards[i].phase = cards[i].made.isEmpty ? .refused : .done
        return cards[i]
    }

    /// An ended card put away from the thread.
    public mutating func dismiss(_ id: UUID) { cards.removeAll { $0.id == id && !$0.isOpen && $0.phase != .sending } }

    /// One that landed after its session ended: what it came to is said, then it goes.
    public mutating func takeOrphan(_ id: UUID) -> Card? {
        guard let i = cards.firstIndex(where: { $0.id == id && $0.isOrphan && $0.phase != .sending }) else { return nil }
        leave(cards[i])
        return cards.remove(at: i)
    }

    /// Its session ended: its cards with it, but for one on its way.
    public mutating func closed(_ session: UUID) -> [UUID] {
        let gone = cards(of: session).filter { $0.phase != .sending }
        gone.forEach { leave($0) }
        let ids = Set(gone.map(\.id))
        cards.removeAll { ids.contains($0.id) }
        // One on its way stays until it lands: what became of it is said.
        for i in cards.indices where cards[i].session == session { cards[i].isOrphan = true }
        return Array(ids)
    }

    /// What it leaves behind where it was going, once it is put away or its session ends.
    private mutating func leave(_ card: Card) {
        guard card.wasAccepted, card.phase != .done, card.phase != .refused else { return }
        let why = "An earlier one there was accepted and may have gone" + (card.failures.isEmpty ? "." : ": " + card.failures.joined(separator: "; "))
        for place in card.content.places { leftThere[place] = why }
    }

    private mutating func trim(_ session: UUID) {
        let ended = cards(of: session).filter { !$0.isOpen && $0.phase != .sending }
        let spare = Set(ended.prefix(max(0, ended.count - Self.keptAtMost)).map(\.id))
        if !spare.isEmpty { cards.removeAll { spare.contains($0.id) } }
    }

    // MARK: Words

    public static func word(_ card: Card) -> String {
        switch card.phase {
        case .open: "waiting on the user"
        case .sending: "accepted, being sent"
        case .partly: "partly done"
        case .done: "done"
        case .refused: "the user said not now"
        }
    }

    /// The answer its agent hears.
    public static func answer(_ card: Card) -> String {
        let made = card.made.joined(separator: ", "), left = card.rows.values.filter(\.isLeft).count
        switch card.phase {
        case .open: return "Still waiting on the user. Carry on with what doesn't need it, or end your turn; you'll be told."
        case .sending: return "The user accepted it; it is being sent. proposal_status says how it went."
        case .refused: return "The user said not now: nothing was sent. Don't propose it again unless they ask."
        case .done:
            return "The user accepted it. Done: \(made)." + (left > 0 ? " They left \(left == 1 ? "one row" : "\(left) rows") out." : "")
        case .partly:
            return "The user accepted it, and a part failed." + (made.isEmpty ? "" : " Done: \(made).") + " Failed: \(card.failures.joined(separator: "; ")). "
                + "The card stays open for them to retry: don't propose it again."
        }
    }
}
