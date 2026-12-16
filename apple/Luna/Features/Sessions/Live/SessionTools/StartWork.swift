import Foundation

/// Working a ticket from your own words: a message that begins by starting
/// one ("Start @LUNA-14", "work on @LUNA-14") shows "Binds LUNA-14" on the draft, with a ×; sent with it there,
/// the ticket is this session's before its agent hears a thing. What your last
/// message named is also what `ticket_start_work` may bind with no card
/// (`AgentSessionStore.named`). Only a composer's words count: never a
/// message of Luna's, another session's, an armed send or a ticket's reply.
enum StartWork {
    /// Words that turn it round, put it off or make it someone's: a line with one starts nothing.
    nonisolated static let against: Set<String> = [
        "not", "never", "no", "nor", "neither", "cannot", "cant", "dont", "wont", "shouldnt", "couldnt", "wouldnt", "doesnt", "didnt", "isnt", "arent", "mustnt", "stop", "without", "leave", "skip",
        "ignore", "avoid", "hold", "wait", "cancel", "undo", "later", "after", "before", "until", "till", "tomorrow", "yet", "instead", "unless", "if", "when", "once", "whether", "why", "what", "how",
        "who", "should", "would", "could", "might", "maybe", "said", "says", "asked", "reply", "tell",
        "actually", "thought", "paused", "rejected", "declined", "blocked", "cancelled", "canceled", "off", "out", "example", "next", "week", "month", "hour", "hours", "minute", "minutes", "tonight", "soon",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
    ]

    /// The whole of what may lead to it, at the very start of the message: a courtesy, then a start, then the ticket,
    /// which ends its sentence, or is followed by "and", "please" or a comma.
    private nonisolated static func start(of line: String) -> Substring? {
        let shape = /^(?:(?:please|ok|okay|now|let['’]s|go ahead and)[,!]?[ ]+)*(?:start(?:[ ]+work(?:ing)?[ ]+on)?|work[ ]+on|begin(?:[ ]+work[ ]+on)?|pick[ ]+up|take)[ ]+(@[\w#\/-]+)(?=$|[.!,]|[ ]+(?:and|please)\b)/
        return line.firstMatch(of: shape.ignoresCase())?.1
    }

    /// Whether nothing in the words turns a start round.
    nonisolated static func stands(_ line: String) -> Bool {
        let flat = line.lowercased().replacingOccurrences(of: "’", with: "'")
        // A question, or a time: someone's, or someone else's line.
        guard !flat.contains("?"), flat.firstMatch(of: /[0-9]{1,2}[:.h][0-9]{2}/) == nil else { return false }
        return flat.split { !($0.isLetter || $0 == "'") }.allSatisfy { !$0.hasSuffix("n't") && !against.contains(String($0)) }
    }

    /// A message longer than this, or of more lines, is in part someone else's words.
    nonisolated static let ownAtMost = 600, linesAtMost = 8

    /// Your own words of a message: no quoted line, no fence, no code, no indented block, nothing in quotation marks;
    /// none at all of one long enough to be a paste.
    nonisolated static func own(_ text: String) -> String {
        guard text.count <= ownAtMost, text.split(whereSeparator: \.isNewline).count <= linesAtMost else { return "" }
        let bare = text.replacing(/(?s)(```|~~~).*?(\1|\z)/, with: " ").replacing(/`[^`]*(`|$)/, with: " ")
            .replacing(/(?s)["“„«][^"”»]*(["”»]|\z)/, with: " ")
        return bare.split(separator: "\n", omittingEmptySubsequences: false)
            .filter { line in !line.drop { $0 == " " }.hasPrefix(">") && !line.hasPrefix("    ") && !line.hasPrefix("\t") }
            .joined(separator: "\n")
    }

    /// The ticket your own words start: they name exactly one, and begin by starting it.
    /// `named` says which a piece of text names.
    nonisolated static func plan(_ text: String, unbound: Set<UUID>, named: (String) -> Set<UUID>) -> (naming: Set<UUID>, binds: UUID?) {
        let all = named(own(text))
        // A chip taken off is a no: nothing of that message binds anything.
        guard all.count == 1, let ticket = all.first, !unbound.contains(ticket),
              // The first line, and yours: a name, a time, a quote or a greeting before it and it may be anyone's.
              let first = text.split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }).map(String.init),
              own(text).split(whereSeparator: \.isNewline).first(where: { !$0.allSatisfy(\.isWhitespace) }).map(String.init) == first,
              stands(own(text)), let mention = start(of: first), named(String(mention)) == [ticket] else { return ([], nil) }
        return (all, ticket)
    }

    nonisolated static func tickets(_ mentions: [SessionMention]) -> Set<UUID> {
        Set(mentions.compactMap { if case .task(let id) = $0.ref { id } else { nil } })
    }

    struct Refused: LocalizedError, Equatable {
        let name: String
        let why: String
        var title: String { "\(name) isn't this session's" }
        var errorDescription: String? { why }
    }

    /// What the agent is told after your words, and what was refused.
    nonisolated static func context(binding name: String) -> String {
        "\n\n(Luna: the user's message binds \(name) to this session as it is taken. task_read reads it once it is, and says so if it isn't; report with task_status and task_comment.)"
    }

    // MARK: At work

    @MainActor
    static func plan(_ text: String, picked: [SessionMention], unbound: Set<UUID>, kind: AgentKind) -> (naming: Set<UUID>, binds: UUID?) {
        guard SessionToolDesk.holdsTickets(), [.claudeCode, .codex].contains(kind) else { return ([], nil) }
        return plan(text, unbound: unbound) { tickets(MentionSources.resolve($0, picked: picked)) }
    }

    /// The chip on the draft; none when the session already holds it, or the machine can't let it.
    @MainActor
    static func chip(_ text: String, picked: [SessionMention], unbound: Set<UUID>, kind: AgentKind, session: UUID?) -> (ticket: UUID, name: String)? {
        guard let id = plan(text, picked: picked, unbound: unbound, kind: kind).binds, let task = BoardStore.shared.task(id) else { return nil }
        // Only what would go: a chip that says it binds, binds.
        guard offers(id, session: session) else { return nil }
        return (id, name(task))
    }

    /// Whether sending would bind it: to this session, or to the one a first message opens.
    @MainActor
    static func offers(_ ticket: UUID, session: UUID?, runs: RunController = .shared) -> Bool {
        guard let session else { return runs.blockedTaking(ticket) == nil }
        return runs.held(by: session)?.id != ticket && runs.blockedBinding(ticket, session: session) == nil
    }

    /// What goes with the message that binds it.
    @MainActor
    static func context(_ ticket: UUID?) -> String {
        ticket.flatMap { BoardStore.shared.task($0) }.map { context(binding: name($0)) } ?? ""
    }

    /// Each message of yours that binds, as its agent takes it (`AgentSessionStore.onBinds`), once, at launch; what
    /// can't be is said to you, and its agent hears it from task_read.
    @MainActor
    static func follow() {
        AgentSessionStore.shared.onBinds = { session, ticket in
            Task { if let refused = await bind(ticket, to: session) { ProposalDesk.say("\(refused.title): \(refused.why)") } }
        }
    }

    /// Nothing is bound by a message that wasn't taken. Why not, when it can't be.
    @MainActor
    static func bind(_ ticket: UUID?, to session: UUID, runs: RunController = .shared) async -> Refused? {
        guard let ticket, runs.held(by: session)?.id != ticket else { return nil }
        do {
            try await runs.bind(ticket, to: session)
            return nil
        } catch {
            return Refused(name: BoardStore.shared.task(ticket).map(name) ?? "The ticket", why: MachineBacking.words(error))
        }
    }

    @MainActor
    private static func name(_ task: BoardTask) -> String { name(task, board: BoardStore.shared.board) }

    /// What a ticket is called where it is nobody's text: its number, else its id. Never its title.
    nonisolated static func name(_ task: BoardTask, board: Board) -> String {
        board.displayId(of: task).map { $0.filter { $0.isLetter || $0.isNumber || $0 == "-" } } ?? "ticket \(task.id.uuidString.lowercased().prefix(8))"
    }
}
