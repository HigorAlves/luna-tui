import Foundation

/// Search every session's words (Labs: Session tools): the prompts and
/// replies of the sessions open in Luna, those in Previous, and those read
/// from Claude Code's and Codex's own history (`OutsideSessions`). Built off
/// the main actor into an index held in memory, again only when the list of
/// sessions changes (a message added, a turn ended, one closed or restored),
/// never per streamed piece. Nothing is sent anywhere: the words stay on this Mac.
enum SessionSearch {
    enum Place: String, Sendable, CaseIterable { case open, previous, outside }
    enum Role: Sendable, Equatable { case prompt, reply }

    struct Message: Sendable, Equatable {
        let role: Role
        let text: String
        var at: Date? = nil
        /// Its place in the session's messages, and its turn's prompt's: Open at it lands there.
        var index: Int = 0
        var anchorIndex: Int? = nil
        /// The prompt's #M number.
        var number: Int? = nil
    }

    /// One session's words.
    struct Entry: Sendable, Identifiable, Equatable {
        /// A Luna session's UUID string, or an outside session's own key.
        let id: String
        let title: String
        let folder: String
        let place: Place
        /// Where it runs, as a card says it: "Claude Code", "Codex in the terminal".
        var source: String = ""
        var lastActivity: Date = .distantPast
        var messages: [Message] = []
    }

    struct Hit: Sendable, Identifiable, Equatable {
        let entry: String
        let title: String
        let folder: String
        let place: Place
        let source: String
        let role: Role
        let messageIndex: Int
        let anchorIndex: Int?
        let number: Int?
        let at: Date
        let score: Int
        /// ±60 characters around the first match, on one line; the matches in it, by character offset.
        let snippet: String
        let marks: [Range<Int>]
        var id: String { "\(entry)#\(messageIndex)" }
    }

    enum RoleFilter: Sendable, Equatable { case all, prompts, replies }

    struct Filter: Sendable, Equatable {
        var role: RoleFilter = .all
        /// One place, or every one.
        var place: Place? = nil
    }

    struct Results: Sendable, Equatable {
        var hits: [Hit] = []
        /// Sessions the hits are in.
        var sessions = 0
        /// The tabs' counts, the place picked applied.
        var counts = (all: 0, prompts: 0, replies: 0)

        static func == (a: Results, b: Results) -> Bool {
            a.hits == b.hits && a.sessions == b.sessions && a.counts == b.counts
        }
    }

    /// Each message's text is searched up to this many characters.
    nonisolated static let textLimit = 20_000
    nonisolated static let radius = 60

    // MARK: - Entries

    /// The sessions Luna has, open and in Previous, as entries. Tool rows, thoughts and markers are not searched.
    nonisolated static func entries(open: [AgentSession], previous: [SavedSession]) -> [Entry] {
        var out: [Entry] = []
        for s in open {
            let numbers = MessageNumbers.numbers(s.messages)
            let lines = s.messages.enumerated().map { i, m -> (Role?, String, Date?, Int?) in
                let role: Role? = switch m.role { case .user: .prompt; case .assistant: .reply; default: nil }
                return (role, m.text, m.sentAt, numbers[m.id])
            }
            out.append(Entry(id: s.id.uuidString, title: s.title, folder: s.cwd.path, place: .open, source: s.kind.displayName,
                             lastActivity: s.lastActivity, messages: messages(lines)))
        }
        for s in previous {
            var n = 0
            let lines = s.messages.map { m -> (Role?, String, Date?, Int?) in
                let role: Role? = m.role == "user" ? .prompt : m.role == "assistant" ? .reply : nil
                if role == .prompt { n += 1 }
                return (role, m.text, m.sentAt, role == .prompt ? n : nil)
            }
            out.append(Entry(id: s.id.uuidString, title: s.title, folder: s.cwd, place: .previous,
                             source: AgentKind(rawValue: s.kind)?.displayName ?? "", lastActivity: s.closedAt ?? s.lastActivity,
                             messages: messages(lines)))
        }
        return out
    }

    /// Rows in order: each reply knows its turn's prompt.
    nonisolated static func messages(_ lines: [(Role?, String, Date?, Int?)]) -> [Message] {
        var out: [Message] = []
        var prompt: Int?
        var number: Int?
        for (i, l) in lines.enumerated() {
            guard let role = l.0 else { continue }
            if role == .prompt { prompt = i; number = l.3 }
            out.append(Message(role: role, text: String(l.1.prefix(textLimit)), at: l.2, index: i, anchorIndex: prompt, number: number))
        }
        return out
    }

    /// What the index is built from changes: sessions come or go, a message
    /// is added, a turn ends. A streamed piece changes none of it.
    nonisolated static func signature(open: [AgentSession], previous: [SavedSession], outside: Int) -> [String] {
        open.map { "\($0.id.uuidString):\($0.messages.count):\($0.isBusy)" }
            + previous.map { "p\($0.id.uuidString)" } + ["o\(outside)"]
    }

    // MARK: - The index

    struct Index: Sendable {
        fileprivate struct Line: Sendable {
            let entry: Int
            let message: Int
            let lower: String
        }
        let entries: [Entry]
        fileprivate let lines: [Line]
        /// Where it was built: never on the main thread.
        let builtOnMainThread: Bool

        init(_ entries: [Entry]) {
            self.entries = entries
            var lines: [Line] = []
            for (e, entry) in entries.enumerated() {
                for (m, message) in entry.messages.enumerated() {
                    lines.append(Line(entry: e, message: m, lower: message.text.lowercased()))
                }
            }
            self.lines = lines
            builtOnMainThread = Thread.isMainThread
        }

        nonisolated func search(_ query: String, filter: Filter = Filter()) -> Results {
            let words = SessionSearch.words(query)
            guard !words.isEmpty else { return Results() }
            var all: [Hit] = []
            for line in lines {
                let entry = entries[line.entry]
                if let place = filter.place, entry.place != place { continue }
                var score = 0
                for w in words {
                    let n = line.lower.components(separatedBy: w).count - 1
                    guard n > 0 else { score = 0; break }
                    score += n
                }
                guard score > 0 else { continue }
                let m = entry.messages[line.message]
                let snip = SessionSearch.snippet(m.text, query: words)
                all.append(Hit(entry: entry.id, title: entry.title, folder: entry.folder, place: entry.place, source: entry.source,
                               role: m.role, messageIndex: m.index, anchorIndex: m.anchorIndex, number: m.number,
                               at: m.at ?? entry.lastActivity, score: score, snippet: snip.text, marks: snip.hits))
            }
            var r = Results()
            r.counts = (all.count, all.filter { $0.role == .prompt }.count, all.filter { $0.role == .reply }.count)
            let hits = all.filter {
                switch filter.role { case .all: true; case .prompts: $0.role == .prompt; case .replies: $0.role == .reply }
            }
            r.hits = hits.enumerated().sorted { a, b in
                (a.element.score, a.element.at, -a.offset) > (b.element.score, b.element.at, -b.offset)
            }.map(\.element)
            r.sessions = Set(r.hits.map(\.entry)).count
            return r
        }
    }

    /// The index, built away from the main actor.
    nonisolated static func build(_ entries: [Entry]) async -> Index {
        await Task.detached(priority: .utility) { Index(entries) }.value
    }

    /// The words searched for, lowercased: every one must be in a message.
    nonisolated static func words(_ query: String) -> [String] {
        query.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The message on one line, ±60 characters around the first match, with
    /// "…" where it was cut; the matches inside, by character offset.
    nonisolated static func snippet(_ text: String, query words: [String]) -> (text: String, hits: [Range<Int>]) {
        let chars = Array(text.split(whereSeparator: \.isNewline).joined(separator: " "))
        let lower = chars.map { String($0).lowercased().first ?? $0 }
        let needles = words.map { Array($0) }.filter { !$0.isEmpty }
        var found: [Range<Int>] = []
        for n in needles where n.count <= lower.count {
            var i = 0
            while i + n.count <= lower.count {
                if Array(lower[i..<(i + n.count)]) == n { found.append(i..<(i + n.count)); i += n.count } else { i += 1 }
            }
        }
        found.sort { $0.lowerBound < $1.lowerBound }
        guard let first = found.first else { return (String(chars.prefix(radius * 2)), []) }
        let start = max(0, first.lowerBound - radius), end = min(chars.count, first.upperBound + radius)
        let lead = start > 0 ? "…" : "", tail = end < chars.count ? "…" : ""
        let shift = lead.count - start
        let marks = found.filter { $0.lowerBound >= start && $0.upperBound <= end }.map { ($0.lowerBound + shift)..<($0.upperBound + shift) }
        return (lead + String(chars[start..<end]) + tail, marks)
    }
}
