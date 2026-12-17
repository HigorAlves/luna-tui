import Foundation

// What a session asks to do outside itself, and what the user is shown of it. Nothing here sends: a
// proposal is read, checked and laid out; `ProposalBook` keeps it, and only the user's click sends it.

/// One proposal's content, as the card shows it whole and as it would be sent: the same value.
public struct ProposalContent: Equatable, Sendable {
    /// Everything a proposal can come to. There is none for a gate's decision, a merge, a close, an archive,
    /// a delete or an abort, and none is ever added: those are the user's alone.
    public enum Act: Equatable, Sendable {
        case tickets([Ticket])
        case handOff(HandOff)
        case startWork(ticket: String)
        case reportPull(ticket: String, repo: String, number: Int, branch: String)
        case jiraComment(JiraRef, body: String)
        case jiraIssue(MachineJiraNewIssue)
        case slackReply(item: String, text: String)
        case githubComment(repo: String, number: Int, body: String)
        case githubReply(repo: String, number: Int, thread: String, body: String)
        case githubPull(GitHubOpenPR)
    }

    public struct Ticket: Equatable, Sendable, Identifiable {
        /// The row's idempotency key, and its `ref` in the batch: the same across every retry.
        public let key: String
        /// The ticket's own id, from here: a retry names the same ticket.
        public let ticket: String
        public let title: String
        public let description: String?
        public let criteria: [String]
        public let project: String?
        public let projectName: String?
        public let repo: String?
        public let labels: [String]
        public let labelNames: [String]
        public let priority: String?
        public let estimateMinutes: Int?
        /// "yyyy-MM-dd".
        public let due: String?
        /// Other rows' keys.
        public let dependsOn: [String]
        public let start: Bool
        public var id: String { key }
    }

    /// The ticket the pipeline would start on: its text as the machine has it, and what this session made of it.
    public struct HandOff: Equatable, Sendable {
        public struct Text: Equatable, Sendable {
            public let title: String
            public let description: String
            public let criteria: [String]
            public init(title: String, description: String, criteria: [String]) {
                // As stored: a text a card can't show as it is makes no card (`cannotShow`).
                (self.title, self.description, self.criteria) = (title, description, criteria)
            }
        }
        /// The fields that hold what a card can't show: the pipeline would start on it, so no card says otherwise.
        public static func cannotShow(_ text: Text) -> [String] {
            func hides(_ line: String) -> Bool { OutgoingText.hides(line) || line.contains(where: \.isNewline) }
            return (hides(text.title) ? ["title"] : []) + (OutgoingText.hides(text.description) ? ["description"] : []) + (text.criteria.contains(where: hides) ? ["criteria"] : [])
        }
        /// A field a session wrote, and what was there before it did.
        public struct Change: Equatable, Sendable {
            public let field: String
            /// Nil when this Mac doesn't know it: another wrote it.
            public let before: String?
            public init(field: String, before: String?) { (self.field, self.before) = (OutgoingText.line(field), before.map { OutgoingText.block($0) }) }
        }
        public let ticket: String
        public let branch: String?
        public let note: String?
        public let text: Text
        public let changed: [Change]
        /// The ticket's, as it was read: another is another ticket to read.
        public let seq: Int
        public init(ticket: String, branch: String?, note: String?, text: Text, changed: [Change], seq: Int) {
            (self.ticket, self.branch, self.note, self.text, self.changed, self.seq) = (ticket, branch, note, text, changed, seq)
        }
    }

    public let act: Act
    /// Where it goes, whole: "#incidents in Acme, as you".
    public let destination: String
    /// What it answers, from outside: shown, tagged with where it is from, never sent.
    public let answers: Quote?
    /// What to know before pressing, in Luna's words: why it asks.
    public let because: String?

    public struct Quote: Equatable, Sendable {
        /// "Slack", "Jira", "GitHub".
        public let from: String
        public let text: String
        public init(from: String, text: String) { (self.from, self.text) = (from, OutgoingText.block(text)) }
    }

    public init(_ act: Act, destination: String, answers: Quote? = nil, because: String? = nil) {
        self.because = because.map { OutgoingText.line($0) }
        self.act = act
        self.destination = OutgoingText.line(destination)
        self.answers = answers
    }

    /// The rows the card lists; one for anything but tickets.
    public var keys: [String] { if case .tickets(let rows) = act { rows.map(\.key) } else { [Self.only] } }
    public static let only = "only"

    /// A proposal a newer one of the same kind takes the place of by itself: there is one thing to say there.
    var place: String? {
        switch act {
        case .tickets: nil
        case .handOff(let handOff): "handoff:\(handOff.ticket)"
        case .startWork(let ticket): "start:\(ticket)"
        case .reportPull(let ticket, _, _, _): "pull:\(ticket)"
        case .jiraComment(let ref, _): Self.same("jira", ref.site, ref.key)
        case .jiraIssue(let issue): Self.same("jira new", issue.site, issue.project, Self.words(issue.summary))
        case .slackReply(let item, _): "slack:\(item)"
        case .githubComment(let repo, let number, _): Self.same("github", repo, "\(number)")
        case .githubReply(let repo, let number, let thread, _): Self.same("github", repo, "\(number)") + "/" + thread
        case .githubPull(let pr): Self.same("github pull", pr.repo) + "@" + pr.branch
        }
    }

    /// Where it goes, for what may be there already: its own place, or each ticket's title in its project.
    var places: [String] {
        if case .tickets(let rows) = act { return rows.map { Self.same("ticket", $0.project ?? "", Self.words($0.title)) } }
        return place.map { [$0] } ?? []
    }
    /// The same thing however it is spelt: case, accents and blanks are no difference.
    private static func same(_ parts: String...) -> String {
        parts.map { OutgoingText.line($0).folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")) }.joined(separator: "\u{1F}")
    }
    /// A title's letters and digits: its punctuation is no difference either.
    private static func words(_ text: String) -> String {
        text.filter { $0 != "'" && $0 != "’" }.split { !($0.isLetter || $0.isNumber) }.joined(separator: " ")
    }
    /// The projects its tickets would be in, by id, with their names.
    var projects: [String: String] {
        guard case .tickets(let rows) = act else { return [:] }
        return Dictionary(rows.map { ($0.project ?? "", $0.projectName ?? "no project") }, uniquingKeysWith: { a, _ in a })
    }
    func says(thesame other: ProposalContent) -> Bool { !Set(places).isDisjoint(with: other.places) }
}

/// Why a proposal isn't shown, in words its agent can act on.
public struct ProposalRefusal: Error, Equatable, Sendable {
    public let words: String
    public init(_ words: String) { self.words = words }
}

/// What a proposal's names are looked up in, as the machine has them now.
public struct ProposalNames: Sendable {
    public struct Project: Equatable, Sendable {
        public let id, name: String
        public let prefix, repo: String?
        public init(id: String, name: String, prefix: String?, repo: String?) { (self.id, self.name, self.prefix, self.repo) = (id, name, prefix, repo) }
    }
    public var projects: [Project]
    /// Name → id.
    public var labels: [String: String]
    /// The project of the session's folder.
    public var own: String?
    public init(projects: [Project] = [], labels: [String: String] = [:], own: String? = nil) {
        (self.projects, self.labels, self.own) = (projects, labels, own)
    }

    func project(_ named: String) -> Result<Project, ProposalRefusal> {
        let needle = named.lowercased()
        let found = projects.filter { $0.id.lowercased() == needle || $0.name.lowercased() == needle || $0.prefix?.lowercased() == needle }
        if found.count == 1 { return .success(found[0]) }
        let names = projects.map(\.name).sorted().joined(separator: ", ")
        return .failure(ProposalRefusal(found.isEmpty ? "No project named \(OutgoingText.line(named, max: 60)). There is: \(names.isEmpty ? "none" : names)."
                                                      : "Several projects are named \(OutgoingText.line(named, max: 60)): use a prefix."))
    }
}

/// A call's arguments read into what would be shown. Text is never cut: one that is too long is refused, so
/// what is sent is what was shown.
public enum ProposalReader {
    public static let ticketsAtMost = 20
    public static let titleLimit = 200
    public static let textLimit = 8000

    public static func tickets(_ args: WireValue, names: ProposalNames, makeId: () -> String = { UUID().uuidString.lowercased() }) -> Result<[ProposalContent.Ticket], ProposalRefusal> {
        guard case .array(let rows)? = args["tickets"], !rows.isEmpty else { return .failure(ProposalRefusal("It needs tickets: [{title, …}].")) }
        guard rows.count <= ticketsAtMost else { return .failure(ProposalRefusal("A proposal has \(ticketsAtMost) tickets at most; this one has \(rows.count).")) }
        // A row is named by its `ref`, else by its place: 1, 2, ….
        var keys: [String: String] = [:]
        for (i, row) in rows.enumerated() {
            let ref = row["ref"]?.text?.trimmed ?? String(i + 1)
            guard keys[ref] == nil else { return .failure(ProposalRefusal("Two tickets have the ref \(OutgoingText.line(ref, max: 40)).")) }
            keys[ref] = "proposal:\(makeId())"
        }
        var made: [ProposalContent.Ticket] = []
        do {
            for (i, row) in rows.enumerated() {
                let ref = row["ref"]?.text?.trimmed ?? String(i + 1)
                made.append(try ticket(row, key: keys[ref] ?? "", at: i, keys: keys, names: names, id: makeId()))
            }
        } catch let refusal as ProposalRefusal { return .failure(refusal) } catch { return .failure(ProposalRefusal("The tickets couldn't be read.")) }
        return acyclic(made) ? .success(made) : .failure(ProposalRefusal("The tickets depend on each other in a circle."))
    }

    private static func ticket(_ row: WireValue, key: String, at i: Int, keys: [String: String], names: ProposalNames, id: String) throws -> ProposalContent.Ticket {
        let n = i + 1
        let title = OutgoingText.line(row["title"]?.text ?? "")
        guard !title.isEmpty else { throw ProposalRefusal("Ticket \(n) needs a title.") }
        guard OutgoingText.fits(title, scalars: titleLimit) else { throw ProposalRefusal("Ticket \(n)'s title is longer than \(titleLimit) characters.") }
        var project: ProposalNames.Project?
        if let named = row["project"]?.text?.trimmed, !named.isEmpty { project = try names.project(named).get() }
        else if let own = names.own { project = names.projects.first { $0.id == own } }
        var labels: [(String, String)] = []
        for name in row["labels"]?.texts ?? [] {
            guard let found = names.labels.first(where: { $0.key.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw ProposalRefusal("No label named \(OutgoingText.line(name, max: 40)). There is: \(names.labels.keys.sorted().joined(separator: ", ")).")
            }
            labels.append((found.value, found.key))
        }
        let priority = row["priority"]?.text?.lowercased()
        if let priority, !["none", "low", "medium", "high", "urgent"].contains(priority) { throw ProposalRefusal("Ticket \(n)'s priority is none, low, medium, high or urgent.") }
        let estimate = row["estimateMinutes"]?.int
        if let estimate, !(1...10_080).contains(estimate) { throw ProposalRefusal("Ticket \(n)'s estimate is in minutes, a week's at most.") }
        let due = row["due"]?.text
        if let due, ProposalContent.date(due) == nil { throw ProposalRefusal("Ticket \(n)'s due is a day: 2026-12-31.") }
        var depends: [String] = []
        for ref in row["dependsOn"]?.texts ?? [] {
            guard let other = keys[ref.trimmed], other != key else { throw ProposalRefusal("Ticket \(n) depends on \(OutgoingText.line(ref, max: 40)), which is no other ticket of this proposal.") }
            if !depends.contains(other) { depends.append(other) }
        }
        let criteria = (row["criteria"]?.texts ?? []).map { OutgoingText.line($0) }.filter { !$0.isEmpty }
        guard criteria.count <= 30, criteria.allSatisfy({ OutgoingText.fits($0, scalars: 500) }) else { throw ProposalRefusal("Ticket \(n) has 30 criteria at most, 500 characters each.") }
        return ProposalContent.Ticket(key: key, ticket: id, title: title, description: try text(row["description"], "Ticket \(n)'s description"), criteria: criteria,
                                      project: project?.id, projectName: project.map { OutgoingText.line($0.name, max: 80) }, repo: project?.repo, labels: labels.map(\.0), labelNames: labels.map { OutgoingText.line($0.1, max: 60) },
                                      priority: priority == "none" ? nil : priority, estimateMinutes: estimate, due: due, dependsOn: depends, start: row["start"]?.bool ?? false)
    }

    /// Text as it would be drawn and sent; nil when there is none.
    public static func text(_ value: WireValue?, _ what: String) throws -> String? {
        let text = OutgoingText.block(value?.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard OutgoingText.fits(text, scalars: textLimit) else { throw ProposalRefusal("\(what) is longer than \(textLimit) characters.") }
        return text.isEmpty ? nil : text
    }

    public static func needed(_ value: WireValue?, _ what: String) throws -> String {
        guard let text = try text(value, what) else { throw ProposalRefusal("It needs \(what.prefix(1).lowercased() + what.dropFirst()).") }
        return text
    }

    private static func acyclic(_ rows: [ProposalContent.Ticket]) -> Bool {
        var left = Dictionary(rows.map { ($0.key, Set($0.dependsOn)) }, uniquingKeysWith: { a, _ in a })
        while !left.isEmpty {
            let free = left.filter { $0.value.isEmpty }.map(\.key)
            guard !free.isEmpty else { return false }
            for key in free { left[key] = nil }
            for key in left.keys { left[key]?.subtract(free) }
        }
        return true
    }
}

extension ProposalContent {
    /// The batch for these rows, in order: what was made already is left out, its key still naming it.
    public static func batch(_ rows: [Ticket], calendar: Calendar = Calendar(identifier: .gregorian)) -> TicketBatch {
        TicketBatch(rows.map { row in
            var draft = TicketDraft(id: row.ticket, title: row.title, description: row.description, criteria: row.criteria.isEmpty ? nil : row.criteria,
                                    repo: row.repo, by: .session, projectId: row.project, start: row.start ? true : nil)
            draft.labels = row.labels.isEmpty ? nil : row.labels
            draft.manualPriority = row.priority
            draft.estimateMinutes = row.estimateMinutes
            draft.dueAt = row.due.flatMap { day($0, calendar) }
            return TicketBatch.Row(key: row.key, draft: draft, dependsOn: row.dependsOn)
        })
    }

    /// A day as the machine takes it: its start here.
    private static func day(_ day: String, _ calendar: Calendar) -> String? { date(day, calendar).map(MachineDate.text) }

    /// A day there is, written in plain digits, of this century or so; nil for anything else.
    static func date(_ day: String, _ calendar: Calendar = Calendar(identifier: .gregorian)) -> Date? {
        guard let m = day.wholeMatch(of: /([0-9]{4})-([0-9]{2})-([0-9]{2})/), let year = Int(m.1), let month = Int(m.2), let date = Int(m.3), (2000...2199).contains(year) else { return nil }
        let parts = DateComponents(year: year, month: month, day: date)
        guard parts.isValidDate(in: calendar) else { return nil }
        return calendar.date(from: parts)
    }
}

extension WireValue {
    /// A list of words, or one word alone.
    var texts: [String] {
        switch self {
        case .array(let items): items.compactMap(\.text)
        case .string(let one): [one]
        default: []
        }
    }
}

private extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
