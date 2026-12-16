import Foundation

/// A design request: the spec of a Figma link, or an audit of a QA target.
enum DesignAsk: Hashable, Sendable {
    case spec(String)
    case audit(String)
}

/// A `:` line, understood.
enum PaletteCommand: Hashable, Sendable {
    enum Order: String, CaseIterable, Hashable, Sendable { case stage, repo, age }
    enum Severity: String, CaseIterable, Hashable, Sendable { case blocker, shouldFix = "should_fix", nit }
    enum Context: String, CaseIterable, Hashable, Sendable { case repo, project, text }
    /// The candidates by the number the question lists them under.
    enum Dedup: Hashable, Sendable { case duplicate(Int), related([Int]), neither }

    case new(String?), filter(String), open(String), group(Order), fold, unfold, setup(String)
    case slots(Int), drain, resume
    case view(KeyScope), help, design(DesignAsk), report
    // On the ticket in focus.
    case start, repo(String?), whole, jira(String?)
    case dismiss(String, reason: String?), waive(String, reason: String), accept(String, reason: String)
    case finding(Severity, title: String)
    case ticketEdit(String), context(Context, String), dedup(Dedup), duplicateOf(String), undoDuplicate
}

extension PaletteCommand {
    /// What it asks before it acts, as a key's: with one, the desk asks the
    /// surface for a prompt (`KeySource.Commands.ask`) and never runs it.
    var risk: KeyRisk {
        switch self {
        // Closes the ticket it is typed on.
        case .duplicateOf: .destructive
        // Answers a gate, changes what is taken on, or is posted for others to read.
        case .drain, .slots, .setup, .whole, .dismiss, .waive, .accept, .dedup, .undoDuplicate, .ticketEdit, .jira(.some): .confirm
        case .new, .filter, .open, .group, .fold, .unfold, .resume, .view, .help, .design, .report, .start, .repo, .jira(.none), .finding,
             .context: .none
        }
    }
}

/// Why a line is not a command, for the palette to say.
struct PaletteProblem: Error, Hashable, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
}

/// The `:` palette's commands, as luna-tui has them, minus quit, the foreman
/// and the plan chat. What a name means lives here; what it does is the
/// surface's, through the same paths its keys take.
enum PaletteCommands {
    struct Entry: Hashable, Sendable {
        let name: String
        var aliases: [String] = []
        /// What follows the name: "<title>".
        var argument = ""
        let label: String
        /// It acts on the ticket in focus.
        var onTicket = false
        /// The words its argument can start with, completed.
        var words: [String] = []
        /// It asks before it acts (`PaletteCommand.risk`): its label ends in "…".
        var asks = false

        var title: String { label.sentence + (asks ? "…" : "") }
        var usage: String { ":\(name)" + (argument.isEmpty ? "" : " \(argument)") }
    }

    static let all: [Entry] = [
        Entry(name: "new", argument: "<title>", label: "new ticket, then edit it in place"),
        Entry(name: "filter", argument: "<text>", label: "filter: title, id or repo (bare clears)"),
        Entry(name: "open", argument: "<ticket>", label: "open a ticket"),
        Entry(name: "group", argument: "stage|repo|age", label: "order columns", words: PaletteCommand.Order.allCases.map(\.rawValue)),
        Entry(name: "fold", label: "fold the focused column"),
        Entry(name: "unfold", label: "unfold the focused column"),
        Entry(name: "start", label: "start the ticket", onTicket: true),
        Entry(name: "repo", argument: "<name>", label: "set the ticket's repo (bare: search)", onTicket: true),
        Entry(name: "jira", argument: "<KEY>", label: "link that Jira issue (bare: search)", onTicket: true, asks: true),
        Entry(name: "whole", label: "keep a split card whole (recorded)", onTicket: true, asks: true),
        Entry(name: "dismiss", argument: "<finding> [reason]", label: "dismiss a finding Verify reported", onTicket: true, asks: true),
        Entry(name: "waive", argument: "<finding> <reason>", label: "waive a design finding", onTicket: true, asks: true),
        Entry(name: "accept", argument: "<finding> <reason>", label: "accept a design difference as it is", onTicket: true, asks: true),
        Entry(name: "finding", argument: "blocker|should_fix|nit <title>", label: "add a finding Verify missed", onTicket: true,
              words: PaletteCommand.Severity.allCases.map(\.rawValue)),
        Entry(name: "ticket-edit", argument: "<text>", label: "post your text, not the draft's", onTicket: true, asks: true),
        Entry(name: "dedup", argument: "duplicate <n> | related <ns> | neither", label: "answer the duplicate question", onTicket: true,
              words: ["duplicate", "related", "neither"], asks: true),
        Entry(name: "dup", argument: "<ticket>", label: "close as a duplicate of that ticket", onTicket: true, asks: true),
        Entry(name: "undup", label: "bring a closed duplicate back", onTicket: true, asks: true),
        Entry(name: "context", argument: "repo|project|text <value>", label: "answer Intake: repo, project or text", onTicket: true,
              words: PaletteCommand.Context.allCases.map(\.rawValue)),
        Entry(name: "spec", argument: "<figma link>", label: "read a design into a spec"),
        Entry(name: "audit", argument: "<qa target>", label: "audit a QA target (WCAG)"),
        Entry(name: "report", label: "reopen a waiting design report"),
        Entry(name: "setup", argument: "<repo>", label: "propose the repo's luna.yaml", asks: true),
        Entry(name: "slots", argument: "<n>", label: "resize the pool", asks: true),
        Entry(name: "drain", label: "take no new work", asks: true),
        Entry(name: "resume", label: "carry on taking new work"),
        Entry(name: "floor", label: "open the Floor"),
        Entry(name: "running", label: "open what runs now"),
        Entry(name: "inbox", label: "open the Inbox"),
        Entry(name: "digest", label: "open the Digest"),
        Entry(name: "prs", aliases: ["pulls"], label: "open Pulls"),
        Entry(name: "backlog", label: "open the Backlog"),
        Entry(name: "economy", label: "open the Economy"),
        Entry(name: "tickets", label: "open the Tickets view"),
        Entry(name: "compliance", label: "open the Compliance view"),
        Entry(name: "slack", label: "open Slack"),
        Entry(name: "help", aliases: ["?"], label: "every key here"),
    ]

    static func named(_ name: String) -> Entry? {
        all.first { $0.name == name || $0.aliases.contains(name) }
    }

    /// The commands the text could become; once a space is typed the name is settled.
    static func completions(_ typed: String) -> [Entry] {
        guard !typed.contains(where: \.isWhitespace) else { return [] }
        let typed = typed.lowercased()
        return all.filter { ([$0.name] + $0.aliases).contains { $0.hasPrefix(typed) } }
    }

    /// The lines a settled name's first word could become: "group r" is "group repo".
    static func wordCompletions(_ typed: String) -> [String] {
        let (name, rest) = split(typed)
        guard typed.contains(where: \.isWhitespace), let entry = named(name.lowercased()), !rest.contains(where: \.isWhitespace) else { return [] }
        return entry.words.filter { $0.hasPrefix(rest.lowercased()) }.map { "\(entry.name) \($0)" }
    }

    /// A line's command, or what it takes instead.
    static func parse(_ line: String) -> Result<PaletteCommand, PaletteProblem> {
        let (typed, rest) = split(line)
        guard !typed.isEmpty else { return .failure(.init("Type a command.")) }
        guard let entry = named(typed.lowercased()) else { return .failure(.init("Unknown command: \(typed). Try :help.")) }
        if entry.argument.isEmpty, !rest.isEmpty { return .failure(.init("\(entry.name) takes nothing after it")) }
        switch entry.name {
        case "new": return .success(.new(rest.isEmpty ? nil : rest))
        case "filter": return .success(.filter(rest))
        case "open":
            let ticket = ticket(rest)
            return ticket.isEmpty ? .failure(.init("open takes a ticket, e.g. :open LUNA-14")) : .success(.open(ticket))
        case "group":
            return PaletteCommand.Order(rawValue: rest.lowercased()).map { .success(.group($0)) } ?? .failure(.init("group takes stage, repo or age"))
        case "fold": return .success(.fold)
        case "unfold": return .success(.unfold)
        case "start": return .success(.start)
        case "repo": return .success(.repo(rest.isEmpty ? nil : rest))
        case "jira": return jira(rest)
        case "whole": return .success(.whole)
        case "dismiss":
            let (finding, reason) = split(rest)
            guard !finding.isEmpty else { return .failure(.init("dismiss takes a finding, e.g. :dismiss f3 not a bug")) }
            return .success(.dismiss(finding, reason: reason.isEmpty ? nil : String(reason.prefix(500))))
        case "waive":
            return design(rest, "waive takes a finding and a reason, e.g. :waive D1 same token") { .waive($0, reason: $1) }
        case "accept":
            return design(rest, "accept takes a finding and a reason, e.g. :accept D1 as drawn") { .accept($0, reason: $1) }
        case "finding": return finding(rest)
        case "ticket-edit": return rest.isEmpty ? .failure(.init("Say what to post, e.g. :ticket-edit <text>")) : .success(.ticketEdit(rest))
        case "dedup": return dedup(rest)
        case "dup":
            let ticket = ticket(rest)
            return ticket.count < 4 ? .failure(.init("Give at least 4 characters of the ticket's id")) : .success(.duplicateOf(ticket))
        case "undup": return .success(.undoDuplicate)
        case "context":
            let (field, value) = split(rest)
            guard let field = PaletteCommand.Context(rawValue: field.lowercased()), !value.isEmpty else {
                return .failure(.init("context takes repo, project or text, then a value"))
            }
            return .success(.context(field, value))
        case "spec":
            return rest.isEmpty ? .failure(.init("spec takes a Figma link, e.g. :spec https://www.figma.com/design/…")) : .success(.design(.spec(rest)))
        case "audit":
            return rest.isEmpty ? .failure(.init("audit takes a QA target, e.g. :audit staging")) : .success(.design(.audit(rest)))
        case "report": return .success(.report)
        case "setup": return rest.isEmpty ? .failure(.init("setup takes a repository, e.g. :setup luna-tui")) : .success(.setup(rest))
        case "slots":
            guard let n = Int(rest), n >= 1 else { return .failure(.init("slots takes a number, e.g. :slots 3")) }
            return .success(.slots(n))
        case "drain": return .success(.drain)
        case "resume": return .success(.resume)
        case "help": return .success(.help)
        case "prs": return .success(.view(.pulls))
        default:
            // What is left opens a view, named as its scope is.
            guard let scope = KeyScope(rawValue: entry.name) else { return .failure(.init("Unknown command: \(typed). Try :help.")) }
            return .success(.view(scope))
        }
    }

    // MARK: - Arguments

    private static func split(_ text: String) -> (String, String) {
        let text = text.trimmingCharacters(in: .whitespaces)
        guard let space = text.firstIndex(where: \.isWhitespace) else { return (text, "") }
        return (String(text[..<space]), text[space...].trimmingCharacters(in: .whitespaces))
    }

    private static func ticket(_ text: String) -> String {
        text.hasPrefix("#") ? String(text.dropFirst()) : text
    }

    private static func design(_ rest: String, _ usage: String,
                               _ make: (String, String) -> PaletteCommand) -> Result<PaletteCommand, PaletteProblem> {
        let (finding, reason) = split(rest)
        guard !finding.isEmpty, (3...500).contains(reason.count) else { return .failure(.init(usage)) }
        return .success(make(finding, reason))
    }

    private static func finding(_ rest: String) -> Result<PaletteCommand, PaletteProblem> {
        let (severity, title) = split(rest)
        guard let severity = PaletteCommand.Severity(rawValue: severity.lowercased()) else {
            return .failure(.init("finding takes blocker, should_fix or nit, then a title, e.g. :finding nit rename x"))
        }
        guard !title.isEmpty else { return .failure(.init("Say what the finding is, e.g. :finding nit rename x")) }
        return .success(.finding(severity, title: String(title.prefix(200))))
    }

    private static func dedup(_ rest: String) -> Result<PaletteCommand, PaletteProblem> {
        let (choice, listed) = split(rest)
        var numbers: [Int] = []
        for part in listed.split(separator: ",").map({ $0.trimmingCharacters(in: .whitespaces) }) where !part.isEmpty {
            guard let n = Int(part) else { return .failure(.init("\(part) is not a number")) }
            if !numbers.contains(n) { numbers.append(n) }
        }
        switch choice.lowercased() {
        case "neither": return .success(.dedup(.neither))
        case "duplicate": return numbers.count == 1 ? .success(.dedup(.duplicate(numbers[0]))) : .failure(.init("Name one, e.g. :dedup duplicate 2"))
        case "related": return numbers.isEmpty ? .failure(.init("Name them, e.g. :dedup related 1,3")) : .success(.dedup(.related(numbers)))
        default: return .failure(.init("dedup takes duplicate <n>, related <ns> or neither"))
        }
    }

    private static func jira(_ rest: String) -> Result<PaletteCommand, PaletteProblem> {
        guard !rest.isEmpty else { return .success(.jira(nil)) }
        let key = rest.uppercased()
        guard key.wholeMatch(of: /[A-Z][A-Z0-9_]+-[0-9]+/) != nil else { return .failure(.init("\(rest) is not a Jira key like PLAT-123")) }
        return .success(.jira(key))
    }
}

/// The palette while it is typed: ⇥ and the arrows walk the completions, ↩
/// runs the one picked, else the only command the name can be, else the text
/// as typed. An argument is never finished unpicked: ":context r" is not ↩'s
/// to answer.
struct PaletteState: Hashable, Sendable {
    struct Row: Identifiable, Hashable, Sendable {
        /// The line a pick runs.
        let id: String
        let usage: String
        let label: String
        let onTicket: Bool
    }

    var text: String { didSet { if text != oldValue { pick = nil; problem = nil } } }
    private(set) var pick: Int?
    /// What the last line got wrong.
    var problem: String?

    init(text: String = "") { self.text = text }

    var rows: [Row] {
        let words = PaletteCommands.wordCompletions(text)
        if !words.isEmpty { return words.map { Row(id: $0, usage: ":\($0)", label: "", onTicket: false) } }
        return PaletteCommands.completions(text.trimmingCharacters(in: .whitespaces).isEmpty ? "" : text)
            .map { Row(id: $0.name, usage: $0.usage, label: $0.title, onTicket: $0.onTicket) }
    }

    mutating func move(_ by: Int) {
        let n = rows.count
        guard n > 0 else { return }
        pick = pick.map { ($0 + by + n) % n } ?? (by > 0 ? 0 : n - 1)
    }

    var line: String {
        let rows = rows
        if let pick, rows.indices.contains(pick) { return rows[pick].id }
        let typed = text.trimmingCharacters(in: .whitespaces)
        if rows.count == 1, !typed.isEmpty, !typed.contains(where: \.isWhitespace), PaletteCommands.wordCompletions(text).isEmpty { return rows[0].id }
        return typed
    }
}
