import CryptoKit
import Foundation
import LunaMachine

/// The machine's tickets and planner as a `Board`: what the board's readers
/// already draw, so they don't know whose it is. Pure.
enum MachineBoardMap {
    /// What it is made of.
    struct Source {
        var tickets: [String: MachineTicket] = [:]
        var notes = TicketNotes()
        var planner = PlannerBook()
        /// `settings/planner`'s values; nil before they were read.
        var settings: WireValue? = nil
        var local = MachineBoardLocal()
        /// The user's edits that aren't out yet, by ticket.
        var unsent: [String: TicketEdit.Changes] = [:]
        /// Text a conflict keeps, by ticket.
        var conflicts: [String: [(id: String, changes: TicketEdit.Changes)]] = [:]
        var pending: Set<String> = []
        var state = BoardMachineState()
    }

    // MARK: - The board

    static func board(_ source: Source, made: Made? = nil) -> Board {
        var b = Board()
        b.machine = source.state
        let client = MachineBoardClient.read(planner: source.settings)
        b.collapsed = Set((client.collapsed ?? source.local.collapsed).compactMap(BoardStage.init(rawValue:)))
        let labels = labelNames(source.planner)
        b.labels = source.planner.labels.visible.values.sorted { ($0.name, $0.id) < ($1.name, $1.id) }
            .map { BoardLabel(name: $0.name, hue: Int($0.hue ?? 0), excludedFromCapacity: $0.excludedFromCapacity) }
        b.projects = source.planner.projects.visible.values.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }
            .compactMap(project)
        let recurring = source.planner.recurrences.visible.values.sorted { $0.id < $1.id }
        b.recurrences = recurring.compactMap { recurrence($0, source.planner, labels) }
        // A recurrence's own template is its, never one of the list.
        let own = Set(recurring.compactMap(\.templateId))
        b.templates = source.planner.templates.visible.values.filter { !own.contains($0.id) }
            .sorted { ($0.title.lowercased(), $0.id) < ($1.title.lowercased(), $1.id) }.compactMap { template($0, labels) }
        b.harnesses = source.planner.recipes.visible.values.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }.compactMap(recipe)
        b.savedViews = source.planner.views.visible.values.sorted { ($0.name.lowercased(), $0.id) < ($1.name.lowercased(), $1.id) }.compactMap(view)
        b.view = client.view ?? source.local.view
        b.settings = settings(source)
        b.focusBlocks = source.planner.keepsFocusBlocks
            ? source.planner.focusBlocks.visible.values.compactMap(focusBlock).sorted { ($0.day, $0.startMinute) < ($1.day, $1.startMinute) }
            : source.local.focusBlocks
        b.columnOrder = columnOrder(source.planner)
        b.tasks = tasks(source, labels, made)
        // Your manual order: a card's place in its stage's list; one not in it follows, by number.
        for i in b.tasks.indices {
            let list = b.columnOrder[b.tasks[i].columnId] ?? []
            b.tasks[i].order = list.firstIndex(of: b.tasks[i].id).map(Double.init) ?? Double(list.count) + Double(b.tasks[i].number)
        }
        return b
    }

    /// The manual order of each stage's cards, for all projects (`board_order` with no project).
    static func columnOrder(_ planner: PlannerBook) -> [String: [UUID]] {
        var out: [String: [UUID]] = [:]
        for row in planner.boardOrders.visible.values where row.projectId == nil {
            guard let stage = BoardStage.allCases.first(where: { column($0).rawValue == row.column }) else { continue }
            out[stage.rawValue] = row.ids.compactMap(uuid)
        }
        return out
    }

    static func stage(_ column: MachineColumn) -> BoardStage {
        switch column {
        case .intake, .unknown: .intake
        case .triage: .triage
        case .plan: .plan
        case .build: .build
        case .verify: .verify
        case .evidence: .evidence
        case .ship: .ship
        case .done: .done
        }
    }

    static func column(_ stage: BoardStage) -> MachineColumn {
        switch stage {
        case .intake: .intake
        case .triage: .triage
        case .plan: .plan
        case .build: .build
        case .verify: .verify
        case .evidence: .evidence
        case .ship: .ship
        case .done: .done
        }
    }

    // MARK: - A ticket

    // MARK: - A ticket's task

    /// All a ticket's task is made of: `task(_:)` reads nothing else, so equal parts are an equal task.
    struct Parts: Equatable {
        struct Conflict: Equatable { let id: String; let changes: TicketEdit.Changes }
        let ticket: MachineTicket
        let unsent: TicketEdit.Changes?
        let own: MachineBoardLocal.Ticket
        let made: TaskSource?
        let labels: [String: String]
        let subtasks: [TicketSubtask]
        let comments: [TicketComment]
        let focusLog: [String: Int]
        let conflicts: [Conflict]
        let pending: Bool

        init(_ ticket: MachineTicket, _ source: Source, _ labels: [String: String], subtasks: [TicketSubtask], comments: [TicketComment], focusLog: [String: Int]) {
            let id = MachineBoardMap.uuid(ticket.id)
            self.ticket = ticket
            unsent = source.unsent[ticket.id]
            own = id.flatMap { source.local.tickets[$0] } ?? .init()
            made = id.flatMap { source.local.made[$0] }
            self.labels = labels
            self.subtasks = subtasks
            self.comments = comments
            self.focusLog = focusLog
            conflicts = (source.conflicts[ticket.id] ?? []).map { Conflict(id: $0.id, changes: $0.changes) }
            pending = source.pending.contains(ticket.id)
        }
    }

    /// The tasks made last time: an update changes one ticket, and the rest are as they were.
    final class Made {
        fileprivate var tasks: [String: (parts: Parts, task: BoardTask)] = [:]
        /// How many the last board had to make.
        fileprivate(set) var fresh = 0
    }

    private static func tasks(_ source: Source, _ labels: [String: String], _ made: Made?) -> [BoardTask] {
        let subtasks = source.notes.subtasksByTicket(), comments = source.notes.commentsByTicket(), focus = source.planner.focusLogs()
        var kept: [String: (parts: Parts, task: BoardTask)] = [:]
        var fresh = 0
        let tasks = source.tickets.values.sorted { $0.id < $1.id }.compactMap { ticket -> BoardTask? in
            let parts = Parts(ticket, source, labels, subtasks: subtasks[ticket.id] ?? [], comments: comments[ticket.id] ?? [], focusLog: focus[ticket.id] ?? [:])
            if let before = made?.tasks[ticket.id], before.parts == parts {
                kept[ticket.id] = before
                return before.task
            }
            guard let task = task(parts) else { return nil }
            fresh += 1
            kept[ticket.id] = (parts, task)
            return task
        }
        made?.tasks = kept
        made?.fresh = fresh
        return tasks
    }

    /// One ticket's, on its own.
    static func task(_ ticket: MachineTicket, _ source: Source, _ labels: [String: String]) -> BoardTask? {
        task(Parts(ticket, source, labels, subtasks: source.notes.subtasks(of: ticket.id), comments: source.notes.comments(of: ticket.id), focusLog: source.planner.focusLog(of: ticket.id)))
    }

    private static func task(_ parts: Parts) -> BoardTask? {
        let server = parts.ticket
        guard let id = uuid(server.id) else { return nil }
        var ticket = server
        if let unsent = parts.unsent { ticket.set(unsent) }
        let own = parts.own
        let stage = stage(ticket.column)
        var t = BoardTask(number: ticket.number ?? 0, title: ticket.title, brief: ticket.description ?? "", columnId: stage.rawValue, kind: own.kind,
                          priority: BoardPriority(rawValue: (ticket.plan.manualPriority ?? .none).rawValue) ?? .none,
                          labels: ticket.plan.labels.compactMap { parts.labels[$0] }, agent: own.agent, model: own.model, mode: own.mode, effort: own.effort,
                          order: 0)
        t.id = id
        t.engine = own.engine
        t.runs = own.runs
        t.createdAt = date(ticket.createdAt) ?? .distantPast
        t.updatedAt = date(ticket.updatedAt) ?? t.createdAt
        t.acceptance = ticket.criteria.enumerated().map { BoardCheck(id: named(server.id, "criterion", "\($0.offset)", $0.element), text: $0.element) }
        t.checklist = parts.subtasks.compactMap { s in uuid(s.id).map { BoardCheck(id: $0, text: s.text, done: s.done) } }
        t.comments = parts.comments.compactMap(comment)
        t.projectId = ticket.plan.projectId.flatMap(uuid)
        t.day = ticket.plan.day
        t.dayOrder = ticket.plan.dayOrder
        t.startMinute = ticket.plan.day == nil ? nil : ticket.plan.startMinute
        t.estimateMinutes = ticket.plan.estimateMinutes
        t.dueAt = date(ticket.plan.dueAt)
        t.recurrenceId = ticket.plan.recurrenceId.flatMap(uuid)
        t.eventRef = ticket.plan.eventRef?.string
        t.actualSeconds = ticket.card.actualSeconds
        t.focusLog = parts.focusLog
        t.rolledCount = ticket.card.rolledCount
        t.lastRoll = ticket.card.lastRoll.map { BoardRoll(from: $0.from, onto: $0.onto) }
        if stage == .done { t.completedAt = date(ticket.card.completedAt) ?? t.updatedAt }
        t.stageSince = date(ticket.card.clocks?.gate?.since) ?? t.updatedAt
        t.branch = ticket.card.branch
        t.pullRequest = pullRequest(ticket)
        t.source = self.source(ticket)
        // Made from a chat message, here or on another Mac: what it stands for comes back from the machine.
        t.externalRef = ticket.source?.kind == "notch" ? ticket.source?.ref : nil
        t.jira = ticket.card.jira.map { j in
            JiraLink(key: j.key, url: j.url ?? j.site.map { "https://\($0)/browse/\(j.key)" } ?? "", issueType: j.issueType, status: j.status, priority: j.priority, dueAt: j.dueAt)
        }
        t.machine = facts(ticket, conflicts: parts.conflicts.map { ($0.id, $0.changes) }, pending: parts.pending || parts.unsent?.isEmpty == false)
        t.machine?.made = parts.made
        return t
    }

    static func facts(_ ticket: MachineTicket, conflicts: [(id: String, changes: TicketEdit.Changes)] = [], pending: Bool = false) -> BoardMachineFacts {
        BoardMachineFacts(
            ticketId: ticket.id, state: ticket.state, words: TicketWords.state(ticket.state), waitingOnYou: ticket.waitingOnYou, running: ticket.running, queued: ticket.queued,
            question: ticket.waitingOnYou ? TicketWords.question(ticket) : nil, gate: ticket.gate?.id, since: date(ticket.card.clocks?.gate?.since),
            reason: ticket.reason, hold: ticket.hold.map(holdWords), spentUsd: ticket.spentUsd ?? ticket.session?.costUsd,
            session: ticket.session.map { .init(id: $0.sessionId, agent: agentName($0.agent), status: $0.status?.rawValue, summary: $0.summary) },
            moves: ticket.moves.filter { $0.to != .unknown }.map { .init(to: stage($0.to), allowed: $0.allowed, reason: $0.reason, confirm: $0.confirm) },
            actions: ticket.actions.map { .init(id: $0.id, allowed: $0.allowed, reason: $0.reason, confirm: $0.confirm, needsReason: $0.needsReason) },
            clocks: clocks(ticket), archiveReason: ticket.card.archiveReason, isPending: pending,
            conflicts: conflicts.flatMap { conflict in
                conflict.changes.sorted { $0.key < $1.key }.map { .init(id: conflict.id, field: $0.key, text: words($0.value)) }
            },
            identifier: ticket.identifier, project: ticket.projectRef.map { .init(name: $0.name, prefix: $0.prefix, hue: $0.hue) },
            labels: ticket.labelRefs.map { .init(name: $0.name, hue: $0.hue) }, comments: ticket.commentCount,
            subtasks: ticket.subtaskCount, subtasksDone: ticket.subtasksDone, criteriaDone: ticket.criteriaDone, criteriaTotal: ticket.criteriaTotal,
            phase: ticket.buildPhase.map { .init(n: $0.n, of: $0.of, name: $0.name) },
            activity: TaskRunWords.activity(ticket).map { .init(label: $0.label, at: date($0.at)) },
            shipWait: TaskRunWords.shipWait(ticket).map { .init(ready: $0.ready, why: $0.why) }, evidence: ticket.evidenceSummary.map { .init(count: $0.count, seen: $0.seen) },
            thumbs: ticket.evidenceThumbs.map { .init(href: $0.href, kind: $0.kind.rawValue, label: $0.label) }, failedCheck: ticket.failedCheck,
            suggestion: TicketHints.chip(ticket.card.record?.suggestion), triagePriority: ticket.card.record?.priority)
    }

    /// The machine's clocks, each as it counts now.
    private static func clocks(_ ticket: MachineTicket) -> [BoardMachineFacts.Clock] {
        guard let sla = ticket.card.clocks else { return [] }
        let all: [(BoardMachineFacts.Clock.Kind, TicketCard.Clocks.Clock?)] = [(.gate, sla.gate), (.stage, sla.stage), (.cycle, sla.cycle), (.due, sla.jiraDue)]
        return all.compactMap { kind, clock in
            clock.map { .init(kind: kind, since: date($0.since), limit: $0.targetSecs, warn: $0.warn ?? false, overdue: $0.overdue) }
        }
    }

    private static func holdWords(_ hold: TicketHold) -> String {
        let money = { (n: Double?) in n.map { "$" + String(format: "%.2f", $0) } }
        let whose = switch hold.scope {
        case .ticket: "its budget"
        case .project: "its project's month"
        case .day: "the day's budget"
        case .repo: "its repository's budget"
        case .unknown: "a budget"
        }
        guard let spent = money(hold.spentUsd), let limit = money(hold.limitUsd) else { return "Paused for \(whose)" }
        return "Paused for \(whose): \(spent) of \(limit)"
    }

    private static func agentName(_ agent: TicketSession.Agent) -> String {
        switch agent {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .apple: "Apple Intelligence"
        case .unknown: "a session"
        }
    }

    /// A value as a person reads it: the text they wrote, a list by lines.
    private static func words(_ value: WireValue) -> String {
        switch value {
        case .string(let s): s
        case .array(let list): list.compactMap(\.string).joined(separator: "\n")
        case .null: "None"
        case .int(let n): "\(n)"
        case .double(let n): "\(n)"
        case .bool(let b): b ? "Yes" : "No"
        default: ""
        }
    }

    private static func pullRequest(_ ticket: MachineTicket) -> BoardPullRequest? {
        guard let pr = ticket.session?.pr, let url = URL(string: "https://\(pr.repo)/pull/\(pr.number)") else { return nil }
        let checks: BoardPullRequest.Checks = switch ticket.session?.checks?.state {
        case "passing", "success", "passed", "green": .passing
        case "failing", "failure", "failed", "red": .failing
        case "pending", "running": .running
        default: .none
        }
        let counted = ticket.session?.checks.flatMap { c in c.total.map { $0 - (c.passed ?? 0) } }
        return BoardPullRequest(number: pr.number, url: url, state: pr.state == "merged" ? .merged : pr.state == "closed" ? .closed : .open, checks: checks,
                                additions: 0, deletions: 0, failed: checks == .failing ? counted : nil)
    }

    private static func source(_ ticket: MachineTicket) -> TaskSource {
        switch ticket.source?.kind {
        case "github", "github_pr", "github_alert": .github
        case "jira": .jira
        case "slack": .slack
        case "notch" where ticket.source?.ref?.hasPrefix("teams:") == true: .teams
        case _ where ticket.plan.recurrenceId != nil: .recurrence
        default: .you
        }
    }

    static func comment(_ c: TicketComment) -> BoardComment? {
        guard let id = uuid(c.id) else { return nil }
        let kind: BoardComment.Kind = switch c.kind {
        case .note, .unknown: .note
        case .summary: .summary
        case .question: .question
        case .answer: .answer
        case .status: .status
        }
        let author: BoardComment.Author = switch c.author {
        case .person: .you
        case .session: .agent
        case .machine, .unknown: .luna
        }
        return BoardComment(id: id, at: date(c.at) ?? .distantPast, author: author, name: c.name ?? (author == .luna ? "Harness" : nil), body: c.body, kind: kind)
    }

    // MARK: - The planner

    static func project(_ p: PlannerProject) -> BoardProject? {
        guard let id = uuid(p.id) else { return nil }
        var out = BoardProject(id: id, name: p.name, prefix: p.prefix, hue: Int(p.hue ?? 0))
        out.harnessId = HarnessRecipe.claudeCodeId
        out.archived = p.archived
        out.paused = !p.active
        out.monthBudgetUSD = p.budgetUsd
        // Its run choices are its client on the machine, nothing else: what the Projects modal shows is what applies.
        MachineBoardClient.read(project: p.client, into: &out)
        if let recipe = p.recipeId { out.harnessId = "user.\(recipe)" }
        return out
    }

    static func focusBlock(_ f: PlannerFocusBlock) -> BoardFocusBlock? {
        guard let id = uuid(f.id) else { return nil }
        var out = BoardFocusBlock(day: f.day, startMinute: f.startMinute, minutes: f.minutes, taskId: f.taskId.flatMap(uuid))
        out.id = id
        return out
    }

    static func labelNames(_ planner: PlannerBook) -> [String: String] { planner.labels.visible.mapValues(\.name) }

    static func template(_ t: PlannerTemplate, _ labels: [String: String]) -> BoardTemplate? {
        guard let id = uuid(t.id) else { return nil }
        return BoardTemplate(id: id, title: t.title, brief: t.brief ?? "", estimateMinutes: t.estimateMinutes,
                             priority: BoardPriority(rawValue: (t.manualPriority ?? .none).rawValue) ?? .none,
                             labels: t.labels.compactMap { labels[$0] }, subtasks: t.subtasks, projectId: t.projectId.flatMap(uuid))
    }

    static func recurrence(_ r: PlannerRecurrence, _ planner: PlannerBook, _ labels: [String: String]) -> BoardRecurrence? {
        guard let id = uuid(r.id), let rule = r.rule.flatMap(rule), let start = r.startDay,
              let template = r.templateId.flatMap({ planner.templates[$0].visible }).flatMap({ template($0, labels) }) else { return nil }
        return BoardRecurrence(id: id, rule: rule, startDay: start, atMinute: r.atMinute, template: template, stoppedAfter: r.stoppedAfter)
    }

    static func rule(_ rule: PlannerRecurrence.Rule) -> RecurrenceRule? {
        switch rule.kind {
        case .daily: .daily
        case .weekdays: .weekdays
        case .weekly: rule.days.map { .weekly($0) }
        case .everyNDays: rule.n.map { .everyNDays($0) }
        case .monthly: rule.day.map { .monthly($0) }
        case .unknown: nil
        }
    }

    static func recipe(_ r: PlannerRecipe) -> HarnessRecipe? {
        guard let start = r.start?.string else { return nil }
        var out = HarnessRecipe(id: "user.\(r.id)", name: r.name, agent: r.agent.flatMap(HarnessRecipe.Agent.init(rawValue:)) ?? .claudeCode, start: start)
        out.needsPlugin = r.needsPlugin?.string
        if let reply = r.reply?.text { out.reply = reply }
        out.phases = r.phases?.strings ?? []
        out.doneWhen = r.doneWhen?.string.flatMap(HarnessRecipe.DoneWhen.init(rawValue:)) ?? .prMerged
        out.model = r.model
        out.mode = r.mode
        return out
    }

    static func view(_ v: PlannerView) -> BoardSavedView? {
        guard let id = uuid(v.id), let filter: BoardLogic.Filter = try? v.filter?.decoded() else { return nil }
        return BoardSavedView(id: id, name: v.name, filter: filter)
    }

    /// The planner's own settings, over what this Mac keeps.
    static func settings(_ source: Source) -> BoardSettings {
        var s = source.local.settings
        if let values = source.settings {
            for field in PlannerSetting.allCases { field.read(values[field.rawValue], into: &s) }
        }
        let client = MachineBoardClient.read(planner: source.settings)
        s.dueDates = client.dueDates ?? s.dueDates
        s.templates = client.templates ?? s.templates
        s.aiSuggestions = client.aiSuggestions ?? s.aiSuggestions
        let days = source.planner.days.visible.values
        s.plannedOn = days.filter { $0.plannedAt != nil }.map(\.id).max()
        s.shutDownOn = days.filter { $0.shutDownAt != nil }.map(\.id).max()
        return s
    }

    // MARK: - Words and ids

    static func uuid(_ id: String) -> UUID? { UUID(uuidString: id) }
    static func wire(_ id: UUID) -> String { id.uuidString.lowercased() }

    /// The same id for the same thing each time it is drawn.
    static func named(_ parts: String...) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(parts.joined(separator: "|").utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    static func date(_ iso: String?) -> Date? {
        guard let iso else { return nil }
        return (try? Date(iso, strategy: .iso8601.time(includingFractionalSeconds: true))) ?? (try? Date(iso, strategy: .iso8601))
    }

    static func iso(_ date: Date) -> String { date.formatted(.iso8601.time(includingFractionalSeconds: true)) }
}

/// The planner's settings the machine keeps (`settings/planner`), as the board has them.
enum PlannerSetting: String, CaseIterable {
    case rollover, rollToTop, rollRecurring, rollLimitDays, workdayMinutes, snapMinutes, dayStartsAt, dayEndsAt, rituals, planningAt, shutdownAt

    func read(_ value: WireValue?, into s: inout BoardSettings) {
        switch self {
        case .rollover: if let v = value?.bool { s.rollover = v }
        case .rollToTop: if let v = value?.bool { s.rollToTop = v }
        case .rollRecurring: if let v = value?.bool { s.rollRecurring = v }
        case .rollLimitDays: if let v = value?.int { s.rollLimitDays = v }
        case .workdayMinutes: if let v = value?.int { s.workdayMinutes = v }
        case .snapMinutes: if let v = value?.int { s.snapMinutes = v }
        case .dayStartsAt: if let v = value?.int { s.dayStartsAt = v }
        case .dayEndsAt: if let v = value?.int { s.dayEndsAt = v }
        case .rituals: if let v = value?.bool { s.rituals = v }
        case .planningAt: if let v = value?.int { s.planningAt = v }
        case .shutdownAt: if let v = value?.int { s.shutdownAt = v }
        }
    }

    func value(_ s: BoardSettings) -> WireValue {
        switch self {
        case .rollover: .bool(s.rollover)
        case .rollToTop: .bool(s.rollToTop)
        case .rollRecurring: .bool(s.rollRecurring)
        case .rollLimitDays: .int(s.rollLimitDays)
        case .workdayMinutes: .int(s.workdayMinutes)
        case .snapMinutes: .int(s.snapMinutes)
        case .dayStartsAt: .int(s.dayStartsAt)
        case .dayEndsAt: .int(s.dayEndsAt)
        case .rituals: .bool(s.rituals)
        case .planningAt: .int(s.planningAt)
        case .shutdownAt: .int(s.shutdownAt)
        }
    }
}
