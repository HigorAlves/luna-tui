import Foundation

// MARK: - JiraInbox
// Jira, the window's fourth mode: your issues by status, what the intake
// would take in, the tickets that carry an issue and the ones whose sync is
// blocked. Every rule here is pure: what Jira's reads left, the board and a
// project's settings go in; the views, sections, counts and words come out.
// Nothing is fetched or written from this file.

/// What the list shows: the sidebar's views, a Jira project, or one issue
/// looked up by its key.
enum JiraView: Hashable, Sendable {
    case assigned, intake, linked, dueThisWeek
    /// A Jira project's issues, by its key: PLAT.
    /// `site` nil: the only one, or every site that has it.
    case project(String, site: String? = nil)
    /// An issue looked up by its key from the search, or just made.
    case found

    /// The sidebar's views, in its order.
    static let sidebar: [JiraView] = [.assigned, .intake, .linked, .dueThisWeek]

    var label: String {
        switch self {
        case .assigned: "Assigned to me"
        case .intake: "New from intake"
        case .linked: "Linked to tickets"
        case .dueThisWeek: "Due this week"
        case .project(let key, _): key
        case .found: "Found"
        }
    }

    /// An SF Symbol, as the study's glyphs read.
    var symbol: String {
        switch self {
        case .assigned: "person"
        case .intake: "tray"
        case .linked: "link"
        case .dueThisWeek: "flag"
        case .project: "folder"
        case .found: "magnifyingglass"
        }
    }
}

/// A status lozenge's look, from Jira's own category: grey for To do,
/// blue for In progress, green for Done. A status with no category reads as To do.
enum JiraLozenge: Sendable {
    case todo, progress, done

    static func of(_ category: JiraStatusCategory?) -> JiraLozenge {
        switch category {
        case .indeterminate: .progress
        case .done: .done
        case .new, nil: .todo
        }
    }
}

/// An issue's type as its tile draws it: the study's red bug, green story,
/// blue task; an epic in violet, anything else grey.
enum JiraIssueKind: Sendable {
    case bug, story, task, epic, other

    static func of(_ type: String?) -> JiraIssueKind {
        let t = (type ?? "").lowercased()
        if t.contains("bug") || t.contains("defect") || t.contains("incident") { return .bug }
        if t.contains("story") || t.contains("feature") { return .story }
        if t.contains("epic") { return .epic }
        if t.contains("task") || t.isEmpty { return .task }
        return .other
    }

    var symbol: String {
        switch self {
        case .bug: "circle"
        case .story: "plus"
        case .task: "checkmark"
        case .epic: "bolt.fill"
        case .other: "square"
        }
    }

    var hex: String {
        switch self {
        case .bug: "#E5484D"
        case .story: "#22AA5A"
        case .task: "#3B82F6"
        case .epic: "#8B5CF6"
        case .other: "#8A8A94"
        }
    }
}

/// The ticket an issue rides on, as its row's tag says it: "LUNA-41 · Ship".
struct JiraTicketTag: Equatable, Sendable {
    let id: UUID
    /// "LUNA-41", or the ticket's title when it has no number.
    let label: String
    let stage: BoardStage
    let branch: String?

    var text: String { label + " · " + stage.name }
}

/// One row of the list: the issue and the ticket carrying it, if one does.
struct JiraIssueItem: Identifiable, Equatable, Sendable {
    let issue: JiraIssue
    let ticket: JiraTicketTag?
    var id: String { issue.id }
}

/// The list's groups, by status category, in the study's order.
enum JiraSectionKind: String, CaseIterable, Sendable {
    case progress, todo, done
}

struct JiraSection: Identifiable, Equatable, Sendable {
    let kind: JiraSectionKind
    let title: String
    let rows: [JiraIssueItem]
    var id: String { kind.rawValue }
    /// Done sits folded at the bottom: it waits on no one.
    var folded: Bool { kind == .done }
}

/// What the list is worked out from: the machine's reads (your issues, the
/// intake), the window's own (an issue looked up) and the board.
struct JiraInputs: Sendable {
    var assigned: [JiraIssue] = []
    var doneThisWeek: [JiraIssue] = []
    /// What the projects' intake JQL matched, on the board or not.
    var intake: [JiraIssue] = []
    var found: JiraIssue? = nil
    /// What a search found on the machine's sites.
    var hits: [JiraIssue] = []
    /// Where each site's due day ends.
    var zones: [String: TimeZone] = [:]
    var board = Board()
}

/// The due date's words: "today" in red, a weekday, a date, a dash.
struct JiraDue: Equatable, Sendable {
    enum Tone: Sendable { case plain, today, overdue }
    let text: String
    let tone: Tone
}

/// A description split for its card: the text, and its tick boxes as the
/// acceptance criteria.
struct JiraCriteria: Equatable, Sendable {
    struct Check: Equatable, Sendable {
        let text: String
        let done: Bool
    }
    let body: String
    let checks: [Check]

    var ticked: Int { checks.filter(\.done).count }
    /// "Acceptance criteria · 3 of 4 ticked"; nil with no tick box.
    var line: String? { checks.isEmpty ? nil : "Acceptance criteria · \(ticked) of \(checks.count) ticked" }
}

/// What the inspector's left button can do with the issue's link.
enum JiraUnlink: Equatable, Sendable {
    /// No ticket carries it: Link to a ticket… or Import.
    case none
    case unlink
    /// The ticket works on a branch made for the issue: the link can't change.
    case branchMade(String)

    static func of(_ ticket: BoardTask?) -> JiraUnlink {
        guard let ticket, ticket.jira != nil else { return .none }
        if let branch = ticket.branch, !branch.isEmpty { return .branchMade(branch) }
        return .unlink
    }

    var title: String {
        switch self {
        case .none: "Link to a ticket…"
        case .unlink: "Unlink"
        case .branchMade: "Unlink · branch made"
        }
    }

    /// The button's tooltip: why it is off, or what it does.
    var help: String {
        switch self {
        case .none: "Link the issue to a ticket already on the board"
        case .unlink: "Forget the link on the board; nothing changes in Jira"
        case .branchMade(let branch): "The ticket works on \(branch), named from this issue"
        }
    }
}

enum JiraInbox {

    // MARK: Tickets

    /// Issue key → the tickets carrying it, and each ticket by its id.
    struct Tickets {
        var byKey: [String: [BoardTask]] = [:]
        var byId: [UUID: BoardTask] = [:]
    }

    static func tickets(in board: Board) -> Tickets {
        var found = Tickets()
        for t in board.tasks {
            found.byId[t.id] = t
            if let key = t.jira?.key { found.byKey[key, default: []].append(t) }
        }
        return found
    }

    /// The ticket carrying the issue: the open one, or the latest when all
    /// are done.
    static func ticket(of issue: JiraIssue, in tickets: Tickets) -> BoardTask? {
        let carrying = (tickets.byKey[issue.key] ?? []).filter { $0.jira?.isTo(issue) == true }
        return carrying.last { !$0.isDone } ?? issue.ticketId.flatMap { tickets.byId[$0] } ?? carrying.last
    }

    static func tag(_ t: BoardTask, in board: Board) -> JiraTicketTag {
        JiraTicketTag(id: t.id, label: board.displayId(of: t) ?? t.title, stage: BoardLogic.stage(of: t), branch: t.branch)
    }

    /// An issue as its link last saw it, for a ticket whose issue isn't among
    /// those read: the ticket's title stands for its summary.
    static func issue(from link: JiraLink, title: String) -> JiraIssue {
        JiraIssue(key: link.key, url: link.url, summary: title, description: "", status: link.status,
                  issueType: link.issueType, priority: link.priority,
                  dueAt: link.dueAt, site: link.site, isWhole: false)
    }

    // MARK: Views

    /// The rows a view holds, before the search and the Filter.
    static func rows(_ view: JiraView, _ inputs: JiraInputs, now: Date, timeZone: TimeZone) -> [JiraIssueItem] {
        let board = inputs.board
        let tickets = tickets(in: board)
        var known: [String: JiraIssue] = [:]
        for i in inputs.hits + inputs.intake + inputs.doneThisWeek + inputs.assigned + [inputs.found].compactMap({ $0 }) { known[i.id] = i }
        func row(_ i: JiraIssue) -> JiraIssueItem { JiraIssueItem(issue: i, ticket: ticket(of: i, in: tickets).map { tag($0, in: board) }) }
        func linkedIssues(_ keep: (BoardTask) -> Bool) -> [JiraIssue] {
            board.tasks.filter { !$0.isDone && $0.jira != nil && keep($0) }.compactMap { t in
                guard let link = t.jira else { return nil }
                let id = link.site.map { "\($0)/\(link.key)" } ?? link.key
                return known[id] ?? issue(from: link, title: t.title)
            }
        }
        // New to the board: no ticket yet, or one still waiting in Intake (the intake lands them there as written).
        let intake = inputs.intake.filter { i in
            guard let t = ticket(of: i, in: tickets) else { return true }
            return !t.isDone && BoardLogic.stage(of: t) == .intake
        }
        let mine = unique(inputs.assigned + inputs.doneThisWeek)
        switch view {
        case .assigned:
            return mine.map(row)
        case .intake:
            return intake.map(row)
        case .linked:
            return unique(linkedIssues { _ in true }).map(row)
        case .dueThisWeek:
            return unique(inputs.assigned + linkedIssues { _ in true }).filter { i in
                guard JiraLozenge.of(i.statusCategory) != .done, let due = i.dueAt,
                      let d = dayDiff(due, now: now, timeZone: i.site.flatMap { inputs.zones[$0] } ?? timeZone) else { return false }
                return d <= 6
            }.map(row)
        case .project(let key, let site):
            return unique(mine + linkedIssues { _ in true } + intake).filter { $0.projectKey == key && (site == nil || $0.site == site) }.map(row)
        case .found:
            return unique([inputs.found].compactMap { $0 } + inputs.hits).map(row)
        }
    }

    /// How many each sidebar view holds: the open issues assigned to you,
    /// the intake's not on the board, the open tickets linked, blocked, due.
    static func counts(_ inputs: JiraInputs, now: Date, timeZone: TimeZone) -> [JiraView: Int] {
        var counts: [JiraView: Int] = [:]
        for v in JiraView.sidebar {
            let rows = rows(v, inputs, now: now, timeZone: timeZone)
            counts[v] = v == .assigned ? rows.filter { JiraLozenge.of($0.issue.statusCategory) != .done }.count : rows.count
        }
        return counts
    }

    /// Whether a row is kept by the search (its key or summary) and the Filter (its project).
    static func matches(_ row: JiraIssueItem, query: String, project: String?, site: String? = nil) -> Bool {
        if let site, row.issue.site != site { return false }
        if let project, row.issue.projectKey != project { return false }
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return true }
        return row.issue.key.localizedCaseInsensitiveContains(q) || row.issue.summary.localizedCaseInsensitiveContains(q)
    }

    /// The list as shown: In progress, To do, then Done (folded), the empty ones left out.
    static func sections(_ rows: [JiraIssueItem], view: JiraView, query: String = "", project: String? = nil, site: String? = nil) -> [JiraSection] {
        let kept = rows.filter { matches($0, query: query, project: project, site: site) }
        return JiraSectionKind.allCases.compactMap { kind in
            let in_ = kept.filter { section(of: $0.issue) == kind }
            guard !in_.isEmpty else { return nil }
            return JiraSection(kind: kind, title: title(kind, view: view), rows: in_)
        }
    }

    static func section(of issue: JiraIssue) -> JiraSectionKind {
        switch JiraLozenge.of(issue.statusCategory) {
        case .progress: .progress
        case .todo: .todo
        case .done: .done
        }
    }

    static func title(_ kind: JiraSectionKind, view: JiraView) -> String {
        switch kind {
        case .progress: "In progress"
        case .todo: "To do"
        case .done: view == .assigned ? "Done this week" : "Done"
        }
    }

    /// Whether a section shows its rows: its default, unless the user toggled it.
    static func isOpen(_ s: JiraSection, toggled: Set<JiraSectionKind>) -> Bool {
        s.folded ? toggled.contains(s.kind) : !toggled.contains(s.kind)
    }

    /// The rows the arrows walk: every open section's, top to bottom.
    static func order(_ sections: [JiraSection], toggled: Set<JiraSectionKind>) -> [String] {
        sections.filter { isOpen($0, toggled: toggled) }.flatMap { $0.rows.map(\.id) }
    }

    /// The band's title for a view; a project by its key and Jira name.
    static func title(_ view: JiraView, projectName: String? = nil, found: String? = nil) -> String {
        switch view {
        case .project(let key, _): projectName.map { "\(key) · \($0)" } ?? key
        case .found: found ?? "Found"
        default: view.label
        }
    }

    /// "7 open · 5 on the board · by status": the open rows, how many of
    /// them a ticket carries, and how they're grouped; "8 open on 2 sites" where sites meet.
    static func subtitle(_ sections: [JiraSection]) -> String {
        let open = sections.filter { $0.kind != .done }.flatMap(\.rows)
        let onBoard = open.filter { $0.ticket != nil }.count
        let sites = Set(open.compactMap(\.issue.site)).count
        return "\(open.count) open\(sites > 1 ? " on \(sites) sites" : "") · \(onBoard) on the board · by status"
    }

    // MARK: Due

    /// Whole days from today to the due day, both in the account's zone; nil
    /// when the date isn't Jira's `YYYY-MM-DD`.
    static func dayDiff(_ dueAt: String, now: Date, timeZone: TimeZone) -> Int? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let day = day(dueAt, calendar: cal) else { return nil }
        return cal.dateComponents([.day], from: cal.startOfDay(for: now), to: day).day
    }

    /// When the due day ends: 23:59 in the account's zone, the machine's rule.
    static func deadline(_ dueAt: String, timeZone: TimeZone) -> Date? {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = timeZone
        guard let day = day(dueAt, calendar: cal) else { return nil }
        return cal.date(bySettingHour: 23, minute: 59, second: 0, of: day)
    }

    private static func day(_ text: String, calendar: Calendar) -> Date? {
        let parts = text.prefix(10).split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }

    /// The row's due: "today" (red), "yesterday" or a past date (red), a
    /// weekday this week, a date after, "—" with none.
    static func due(_ dueAt: String?, now: Date, timeZone: TimeZone) -> JiraDue {
        guard let dueAt, let d = dayDiff(dueAt, now: now, timeZone: timeZone), let deadline = deadline(dueAt, timeZone: timeZone) else {
            return JiraDue(text: "—", tone: .plain)
        }
        switch d {
        case 0: return JiraDue(text: "today", tone: .today)
        case -1: return JiraDue(text: "yesterday", tone: .overdue)
        case ..<0: return JiraDue(text: format(deadline, "MMM d", timeZone), tone: .overdue)
        case 1...6: return JiraDue(text: format(deadline, "EEE", timeZone), tone: .plain)
        default: return JiraDue(text: format(deadline, "MMM d", timeZone), tone: .plain)
        }
    }

    /// The inspector's line: "High · due today 23:59 (São Paulo)". The city
    /// is the account's zone's; nil leaves it out.
    static func dueLine(priority: String?, dueAt: String?, now: Date, timeZone: TimeZone, city: String?) -> String {
        var parts: [String] = []
        if let p = priority?.trimmingCharacters(in: .whitespaces), !p.isEmpty { parts.append(p) }
        if let dueAt, let deadline = deadline(dueAt, timeZone: timeZone) {
            let word = due(dueAt, now: now, timeZone: timeZone).text
            parts.append("due \(word) \(format(deadline, "HH:mm", timeZone))" + (city.map { " (\($0))" } ?? ""))
        } else {
            parts.append("no due date")
        }
        return parts.joined(separator: " · ")
    }

    /// A zone's city as people write it: America/Sao_Paulo → São Paulo.
    static func city(_ identifier: String?) -> String? {
        guard let identifier, let zone = TimeZone(identifier: identifier) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US")
        f.timeZone = zone
        f.dateFormat = "VVV"
        let city = f.string(from: Date())
        if !city.isEmpty, !city.hasPrefix("GMT"), city != "Unknown" { return city }
        return identifier.split(separator: "/").last.map { $0.replacingOccurrences(of: "_", with: " ") }
    }

    private static func format(_ date: Date, _ pattern: String, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = pattern
        return f.string(from: date)
    }

    // MARK: The ticket's card

    /// The stages a ticket goes through in order; a run's two states are not steps.
    static let steps: [JiraStage] = [.triage, .approved, .build, .verify, .evidence, .ship, .done]

    /// What makes a ticket enter each stage, for the pending line.
    static func trigger(_ stage: JiraStage) -> String {
        switch stage {
        case .intake: "when it lands"
        case .triage: "when Triage starts"
        case .approved: "when the plan is approved"
        case .build: "when the build starts"
        case .verify: "when the work is verified"
        case .evidence: "when the evidence is in"
        case .ship: "when the PR opens"
        case .done: "when the PR merges"
        case .waiting: "when it waits on you"
        case .blocked: "when its run is blocked"
        }
    }

    /// The next move the mapping will make: "Done → Done, when the PR
    /// merges". The first stage after the ticket's that moves the issue to a
    /// status other than the one it is in; nil when none is left.
    static func nextStep(stage: BoardStage, issueStatus: String?, settings: JiraProjectSettings) -> String? {
        guard settings.isLinked, let at = steps.firstIndex(of: JiraStage(stage)) ?? (stage == .intake ? -1 : nil) else { return nil }
        for s in steps.dropFirst(at + 1) {
            guard let status = settings.status(for: s) else { continue }
            if let current = issueStatus, current.caseInsensitiveCompare(status) == .orderedSame { continue }
            return "\(s.name) → \(status), \(trigger(s))"
        }
        return nil
    }

    /// The branch the ticket works on, or the one its project's pattern names for the issue.
    static func branch(ticket: BoardTask?, issue: JiraIssue, settings: JiraProjectSettings) -> String? {
        if let b = ticket?.branch, !b.isEmpty { return b }
        guard JiraBranch.problem(settings.branch) == nil else { return nil }
        return JiraBranch.name(settings.branch, issueType: issue.issueType, key: issue.key, title: issue.summary,
                               id: ticket?.id.uuidString.lowercased() ?? "")
    }

    /// "Tue 10:12", "today 09:40": when Luna did something, on this Mac's clock.
    static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = calendar.timeZone
        f.dateFormat = "HH:mm"
        let time = f.string(from: date)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        switch days {
        case 0: return "today " + time
        case 1: return "yesterday " + time
        case 2...6:
            f.dateFormat = "EEE HH:mm"
            return f.string(from: date)
        default:
            f.dateFormat = "MMM d HH:mm"
            return f.string(from: date)
        }
    }

    // MARK: Description

    /// How many comments show before "Show earlier".
    static let commentsShown = 3

    /// The comments the inspector shows, oldest first: the latest few, or
    /// all of them; and how many wait behind "Show earlier".
    static func comments(_ all: [JiraComment], showAll: Bool) -> (shown: [JiraComment], earlier: Int) {
        guard !showAll, all.count > commentsShown else { return (all, 0) }
        return (Array(all.suffix(commentsShown)), all.count - commentsShown)
    }

    /// The comment is the connected account's own: its avatar in the accent.
    static func isMine(_ comment: JiraComment, accountId: String?) -> Bool {
        guard let id = comment.authorId, let accountId else { return false }
        return id == accountId
    }

    /// "Comments · 3"; nil with none, and the card stays away.
    static func commentsTitle(_ count: Int) -> String? {
        count > 0 ? "Comments · \(count)" : nil
    }

    /// Jira's stamp, "2026-10-27T09:00:00.000+0000", as a date.
    static func commentDate(_ created: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            f.dateFormat = format
            if let d = f.date(from: created) { return d }
        }
        return nil
    }

    /// The description without its tick boxes, and the tick boxes; a heading
    /// naming the acceptance criteria just above them goes with them.
    static func criteria(_ markdown: String) -> JiraCriteria {
        var body: [String] = []
        var checks: [JiraCriteria.Check] = []
        for line in markdown.components(separatedBy: "\n") {
            if let m = line.wholeMatch(of: /\s*[-*]\s+\[( |x|X)\]\s+(.*)/) {
                let text = String(m.output.2).trimmingCharacters(in: .whitespaces)
                if !text.isEmpty { checks.append(.init(text: text, done: m.output.1 != " ")) }
                // The heading that introduced them, and blank lines, go with them.
                while let last = body.last, last.trimmingCharacters(in: .whitespaces).isEmpty || isCriteriaHeading(last) {
                    body.removeLast()
                }
                continue
            }
            body.append(line)
        }
        while let last = body.last, last.trimmingCharacters(in: .whitespaces).isEmpty { body.removeLast() }
        while let first = body.first, first.trimmingCharacters(in: .whitespaces).isEmpty { body.removeFirst() }
        return JiraCriteria(body: body.joined(separator: "\n"), checks: checks)
    }

    private static func isCriteriaHeading(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: CharacterSet(charactersIn: "#*: ").union(.whitespaces)).lowercased()
        return t == "acceptance criteria" || t == "acceptance" || t == "criteria"
    }

    // MARK: Keys

    /// A key typed in the search, as Jira writes it: "plat-123" → PLAT-123; nil when it isn't one.
    static func key(in text: String) -> String? {
        let k = text.trimmingCharacters(in: .whitespaces).uppercased()
        return JiraKey.isValid(k) ? k : nil
    }

    private static func unique(_ issues: [JiraIssue]) -> [JiraIssue] {
        var seen = Set<String>()
        return issues.filter { seen.insert($0.id).inserted }
    }
}
