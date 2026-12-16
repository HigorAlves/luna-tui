import Foundation
import LunaMachine

/// What you do to a ticket of the machine's, from its keys, its page's buttons
/// or the palette: what each asks first, as one prompt, and the one request it
/// is. Nothing is sent but from here, and only once what was shown still holds.
@MainActor
final class TicketVerbs {
    /// Whether what a question was opened on still holds.
    typealias Still = @MainActor (TicketTarget) -> Bool

    let source: any MachineTicketsSource
    private let store: () -> BoardStore
    /// Who you are, where a gate needs two names.
    private let approver: () -> String?
    /// This Mac's own session on a ticket; nil when none runs here.
    private let here: (UUID) -> Here?

    /// A session of this Mac that works a ticket, and how it is stopped.
    struct Here {
        let session: UUID
        let stop: @MainActor () async -> Void
    }

    /// What the machine's answer said, for a moment.
    private(set) var said: String?
    /// What you changed in the review the gate would post.
    let reviewEditor = ReviewEditor()

    init(source: any MachineTicketsSource, store: @escaping () -> BoardStore, approver: @escaping () -> String? = { NSFullUserName().isEmpty ? nil : NSFullUserName() }, here: @escaping (UUID) -> Here? = { _ in nil }) {
        self.here = here
        self.source = source
        self.store = store
        self.approver = approver
    }

    /// The verbs as the app has them: the board's own store, and this Mac's session on a ticket.
    static func live(source: any MachineTicketsSource, store: BoardStore = .shared, runs: RunController = .shared) -> TicketVerbs {
        TicketVerbs(source: source, store: { store }, here: { runs.here(on: $0) })
    }

    // MARK: - What it is about

    func ticket(_ id: UUID?) -> MachineTicket? { id.flatMap { source.tickets[MachineBoardMap.wire($0)] } }

    func name(_ ticket: MachineTicket) -> String {
        ticket.name(prefix: ticket.plan.projectId.flatMap { source.planner.projects.visible[$0]?.prefix })
    }

    func target(_ ticket: MachineTicket) -> TicketTarget { TicketTarget(id: ticket.id, name: name(ticket), seq: ticket.seq ?? 0) }

    func gate(_ ticket: MachineTicket) -> GateTarget? {
        ticket.gate?.id.map { GateTarget(ticket: target(ticket), gate: $0, kind: ticket.state) }
    }

    /// It is at the gate it was shown at.
    private func holds(_ gate: GateTarget) -> Bool { source.tickets[gate.ticket.id]?.gate?.id == gate.gate }

    /// It is where it was: its state and its gate, whatever else was typed meanwhile.
    private func still(_ shown: MachineTicket) -> Still {
        { [weak self] target in
            guard let now = self?.source.tickets[target.id] else { return false }
            return now.state == shown.state && now.gate?.id == shown.gate?.id && now.session?.sessionId == shown.session?.sessionId
        }
    }

    // MARK: - Sending

    /// One request about a ticket; a refusal is said in the machine's words.
    func send(_ call: @escaping (MachineClient) async throws -> MachineTicket) {
        Task { [weak self] in
            do { try await self?.source.act(call) } catch { self?.refuse(error) }
        }
    }

    private func refuse(_ error: any Error) {
        guard !(error is CancellationError) else { return }
        store().refuse(MachineBacking.words(error))
    }

    private func decide(_ gate: GateTarget, _ decision: TaskDecision, reason: String? = nil, untestable: [String]? = nil, applyRules: Bool? = nil, keepWhole: Bool? = nil, edits: ReviewEdits? = nil) {
        // A name goes only where the gate needs more than one.
        let needed = source.tickets[gate.ticket.id]?.card.requested.map { PlanApprovers($0).needed } ?? 1
        let body = TicketGateDecision(decision, gate: gate.gate, reason: reason, approver: needed > 1 ? approver() : nil, untestable: untestable, applyRules: applyRules, keepWhole: keepWhole, edits: edits)
        send { try await $0.decide(ticket: gate.ticket.id, body) }
    }

    // MARK: - What asks nothing

    func run(_ action: TicketGateKeys.Action, _ ticket: MachineTicket) {
        switch action {
        case .start: send { try await $0.start(ticket: ticket.id) }
        case .resume: send { try await $0.resume(ticket: ticket.id) }
        case .rewatch: send { try await $0.rewatch(ticket: ticket.id) }
        case .hold: send { try await $0.hold(ticket: ticket.id, true) }
        case .letGo: send { try await $0.hold(ticket: ticket.id, false) }
        default: break
        }
    }

    // MARK: - What asks first

    /// The question a key or a button opens; nil when there is nothing to ask about.
    func prompt(_ action: TicketGateKeys.Action, _ ticket: MachineTicket, detail: TicketDetail? = nil) -> KeyPrompt? {
        let target = target(ticket), still = still(ticket)
        switch action {
        case .dedup: return dedup(ticket)
        // A duplicate is answered, never approved.
        case .approve where ticket.asksDedup: return nil
        case .approve, .ship, .skipRules: return approval(ticket, skipsRules: action == .skipRules)
        case .retry:
            guard let gate = gate(ticket) else { return nil }
            return words(gate, "Retry \(gate.name)", verb: "Retry", hint: "Guidance for the Harness, if any", holds: holds) { [weak self] gate, text in
                self?.decide(gate, .approved, reason: text.isEmpty ? nil : text)
            }
        case .sendBack:
            guard let gate = gate(ticket) else { return nil }
            return words(gate, "Send \(gate.name) back", verb: "Send back", hint: "Why; the stage reads it", needed: "Say why it goes back", holds: holds) { [weak self] gate, text in
                self?.decide(gate, .sentBack, reason: text)
            }
        case .reject:
            guard let gate = gate(ticket) else { return nil }
            // Ends the ticket: y alone, its reason picked, never ↩.
            return KeyPrompt(gate, question: "Reject \(gate.name)?", facts: [.init(label: "Then", value: "The ticket is archived")], verb: "Reject", accepts: .yOnly, tone: .red,
                             stillValid: holds) { [weak self] gate, _ in self?.decide(gate, .rejected) }
        case .excuse:
            guard let gate = gate(ticket), let page = PlanPage(ticket, detail), !page.gaps.isEmpty else { return nil }
            return coverage(gate, page)
        case .record: return record(ticket, target, still)
        case .postQuestions:
            return KeyPrompt(target, question: "Post \(target.name)'s questions where it came from?", facts: questionFacts(ticket), verb: "Post", accepts: .yOnly, stillValid: still) { [weak self] t, _ in
                self?.send { try await $0.postQuestions(ticket: t.id) }
            }
        case .abort:
            return .destroy(target, question: "Stop what \(target.name) runs?", facts: [.init(label: "Stage", value: TicketWords.state(ticket.state))], verb: "Stop", as: nil, stillValid: still) { [weak self] t in
                self?.send { try await $0.abort(ticket: t.id) }
            }
        case .worktree: return worktree(ticket, target, still)
        case .archive: return archive(target, still)
        case .escalation:
            let options = TicketWords.correctable.map { KeyPrompt.Option(id: $0, title: TicketWords.escalation($0).sentence) }
            return KeyPrompt(target, question: "Why did \(target.name) stop?", verb: "Correct", accepts: .yOrReturn, body: .pick(.init(options: options)), stillValid: still) { [weak self] t, reply in
                guard case .pick(let reason) = reply else { return }
                self?.send { try await $0.correctEscalation(ticket: t.id, reason: reason) }
            }
        case .delete:
            return .destroy(target, question: "Delete \(target.name)?", facts: [.init(label: "Goes", value: "The ticket and its history")], verb: "Delete", as: nil, stillValid: still) { [weak self] t in self?.delete([t]) }
        case .jira:
            return words(target, "Link \(target.name) to a Jira issue", verb: "Link", hint: "PLAT-123, or its address", needed: "Type an issue's key", holds: still) { [weak self] t, text in
                guard let typed = JiraTyped(text) else { self?.store().refuse("“\(text)” isn't a Jira issue."); return }
                self?.send { try await $0.jiraLink(try await $0.jiraRef(typed), ticket: t.id) }
            }
        case .unlinkJira:
            return .destroy(target, question: "Unlink \(ticket.card.jira?.key ?? "its Jira issue") from \(target.name)?", facts: [.init(label: "The issue", value: "Stays as it is")], verb: "Unlink", as: nil, stillValid: still) { [weak self] t in
                self?.send { try await $0.jiraUnlink(ticket: t.id) }
            }
        case .repo: return repository(target, still)
        case .endSession:
            return .destroy(target, question: "End the session's hold on \(target.name)?", facts: [.init(label: "The session", value: "Isn't stopped")], verb: "End the hold", as: nil, stillValid: still) { [weak self] t in
                self?.tell { try await $0.release(ticket: t.id, .force) }
            }
        case .handOff:
            let mine = mine(ticket)
            let fact = mine == nil ? KeyPrompt.Fact(label: "Its session", value: "Isn't this Mac's, and isn't stopped") : .init(label: "Its session here", value: "Is stopped first")
            return words(target, "Hand \(target.name) to the Harness", verb: "Hand over", hint: "What its first stage should know, if any", facts: [fact], holds: still) { [weak self] t, note in
                self?.send {
                    // Never two on it: this Mac's is stopped before the pipeline is asked to go on.
                    if let mine { await mine.stop() }
                    return try await $0.handOff(ticket: t.id, TicketHandoff(by: mine.map { .session(MachineBoardMap.wire($0.session)) } ?? .force, note: note.isEmpty ? nil : note))
                }
            }
        case .raise: return raise(ticket, target)
        case .start, .openGate, .answer, .resume, .rewatch, .openExcuse, .hold, .letGo, .pull, .run, .startHere: return nil
        }
    }

    /// A gate's yes, saying what it does: a merge, a post and a close by y alone.
    func approval(_ ticket: MachineTicket, skipsRules: Bool = false) -> KeyPrompt? {
        guard let gate = gate(ticket), let question = TicketWords.question(ticket) else { return nil }
        let action = ticket.action("approve")
        var facts: [KeyPrompt.Fact] = [.init(label: "Ticket", value: gate.name)]
        if let sentence = action?.confirm { facts.append(.init(label: "Then", value: sentence)) }
        if skipsRules { facts.append(.init(label: "Rules", value: "Aren't written")) }
        let review = TicketWords.postsReview(ticket)
        var edit: ReviewEdit?
        if let draft = ticket.gate?.review, review {
            // What can't be read whole is never approved from here.
            guard draft.unreadable.isEmpty else {
                return KeyPrompt(gate, question: "This review can't be read whole here", facts: [.init(label: "Missing", value: draft.unreadable.joined(separator: ", "))], verb: "Close", accepts: .yOrReturn, stillValid: { _ in true }) { _, _ in }
            }
            // What is shown here is the review as the page shows it, with what you changed, whole.
            reviewEditor.reconcile(draft)
            edit = reviewEditor.current(for: draft)
            facts += ReviewWords.confirmFacts(edit!)
        }
        let ends = action?.confirm != nil || ticket.state == "awaiting_ship"
        return KeyPrompt(gate, question: question, facts: facts, verb: review ? "Post" : "Approve", accepts: ends ? .yOnly : .yOrReturn, stillValid: holds) { [weak self] gate, _ in
            self?.decide(gate, .approved, applyRules: skipsRules ? false : nil, edits: edit?.edits)
        }
    }

    /// The plan's criteria no scenario names: which to excuse, then the approval.
    func coverage(_ gate: GateTarget, _ page: PlanPage) -> KeyPrompt {
        KeyPrompt(gate, question: "Excuse criteria as untestable and approve \(gate.name)?", facts: [.init(label: "The rest", value: "Need a scenario: the Harness refuses an approval without one")], verb: "Approve",
                  accepts: .yOnly, body: .rows(.init(rows: page.gaps.map { .init(id: $0.id, title: $0.text.isEmpty ? $0.id : $0.text, detail: $0.id) }, needed: "Tick the criteria to excuse, or send the plan back")),
                  stillValid: holds) { [weak self] gate, reply in
            let excused = reply.ticked
            guard !excused.isEmpty else { return }
            self?.decide(gate, .approved, untestable: excused)
        }
    }

    private func record(_ ticket: MachineTicket, _ target: TicketTarget, _ still: @escaping Still) -> KeyPrompt? {
        guard let record = ticket.card.record else { return nil }
        let now: [TicketRecordField: String?] = [.kind: record.kind, .typeOfWork: record.typeOfWork, .size: record.size, .riskPrelim: record.riskPrelim, .priority: record.priority]
        let titles: [TicketRecordField: String] = [.kind: "Kind", .typeOfWork: "Type of work", .size: "Size", .riskPrelim: "Risk", .priority: "Priority"]
        let rows = TicketRecordField.allCases.map { field -> KeyPrompt.Row in
            let value = now[field] ?? nil
            // What the machine wrote that isn't one of these stays first, as it is.
            let values = (value.map { field.values.contains($0) ? [] : [$0] } ?? ["Not set"]) + field.values
            return KeyPrompt.Row(id: field.rawValue, title: titles[field] ?? field.rawValue, values: values.map { .init(id: $0, title: $0) }, chosen: value.flatMap(values.firstIndex(of:)) ?? 0)
        }
        return KeyPrompt(target, question: "Correct \(target.name)'s triage record", verb: "Correct", accepts: .yOrReturn, body: .rows(.init(rows: rows)), stillValid: still) { [weak self] t, reply in
            guard case .rows(let picked) = reply else { return }
            var changes: [TicketRecordField: String] = [:]
            for field in TicketRecordField.allCases {
                guard let value = picked[field.rawValue], field.values.contains(value), value != now[field] ?? nil else { continue }
                changes[field] = value
            }
            guard !changes.isEmpty else { return }
            self?.send { try await $0.editRecord(ticket: t.id, changes) }
        }
    }

    private func questionFacts(_ ticket: MachineTicket) -> [KeyPrompt.Fact] {
        QuestionPage(ticket).questions.enumerated().map { .init(label: "\($0.offset + 1)", value: $0.element.text) }
    }

    private func worktree(_ ticket: MachineTicket, _ target: TicketTarget, _ still: @escaping Still) -> KeyPrompt {
        .destroy(target, question: "Remove \(target.name)'s worktree?", facts: [.init(label: "Branch", value: ticket.card.branch.map { "\($0) stays" } ?? "Stays")], verb: "Remove", as: nil, stillValid: still) { [weak self] t in
            Task { [weak self] in
                guard let self else { return }
                do { try await source.act { try await $0.removeWorktree(ticket: t.id) } } catch let error as MachineError where error.code == "unpushed_commits" {
                    // Commits that were never pushed: said, and asked again.
                    store().ask(BoardAsk(title: "Drop the commits too?", message: error.message, verb: "Remove and drop them", destructive: true) { [weak self] _ in
                        self?.send { try await $0.removeWorktree(ticket: t.id, discard: true) }
                    })
                } catch { refuse(error) }
            }
        }
    }

    static let archiveReasons: [(id: String, title: String)] = [
        ("duplicate", "Duplicate of another ticket"), ("rejected", "Decided against"), ("not_for_agent", "Not for an agent"), ("no_answer", "Nobody answered in time"),
        ("sla_expired", "Waited too long"), ("pr_closed", "Its pull request was closed"),
    ]

    private func archive(_ target: TicketTarget, _ still: @escaping Still) -> KeyPrompt {
        KeyPrompt(target, question: "Archive \(target.name) because", verb: "Archive", accepts: .yOrReturn,
                  body: .pick(.init(options: Self.archiveReasons.map { .init(id: $0.id, title: $0.title) })), stillValid: still) { [weak self] t, reply in
            guard case .pick(let reason) = reply else { return }
            self?.send { try await $0.archive(ticket: t.id, reason: reason) }
        }
    }

    private func repository(_ target: TicketTarget, _ still: @escaping Still) -> KeyPrompt {
        let known = Set(source.planner.projects.visible.values.compactMap(\.repo) + source.tickets.values.compactMap(\.repo)).sorted()
        return KeyPrompt(target, question: "\(target.name)'s repository", verb: "Set", accepts: .yOrReturn,
                         body: .pick(.init(options: known.map { .init(id: $0, title: $0) }, search: .filter("Find a repository"), status: known.isEmpty ? "None is known yet: give a project one." : nil)), stillValid: still) { [weak self] t, reply in
            guard case .pick(let repo) = reply else { return }
            self?.edit(t, ["repo": .string(repo)])
        }
    }

    private func raise(_ ticket: MachineTicket, _ target: TicketTarget) -> KeyPrompt? {
        guard let hold = ticket.hold, hold.scope != .repo, hold.scope != .unknown else { return nil }
        let id: String
        switch hold.scope {
        case .ticket: id = ticket.id
        case .project: guard let project = ticket.plan.projectId else { return nil }; id = project
        case .day, .repo, .unknown: id = "today"
        }
        let spent = hold.spentUsd ?? 0, limit = max(hold.limitUsd ?? 0, spent)
        let money = { (n: Double) in "$" + String(format: "%.2f", n) }
        let steps = [limit * 1.25, limit * 1.5, limit * 2].map { max(($0 * 100).rounded() / 100, spent + 0.01) }
        let gate = ticket.gate?.id
        return KeyPrompt(target, question: "Raise \(hold.scope == .ticket ? "\(target.name)'s budget" : hold.scope == .project ? "its project's budget" : "the day's budget") to",
                         facts: [.init(label: "Spent", value: "\(money(spent)) of \(money(hold.limitUsd ?? 0))")], verb: "Raise", accepts: .yOrReturn,
                         body: .pick(.init(options: steps.map { .init(id: "\($0)", title: money($0)) }, cursor: 1)), stillValid: { [weak self] t in self?.source.tickets[t.id]?.hold != nil }) { [weak self] t, reply in
            guard case .pick(let to) = reply, let limit = Double(to) else { return }
            Task { [weak self] in
                guard let self else { return }
                do {
                    let raised = try await source.ask { try await $0.raiseBudget(hold.scope, id, MachineBudgetRaise(limitUsd: limit, gate: hold.scope == .ticket ? gate : nil)) }
                    if let task = raised?.task { try await source.act { _ in task } }
                } catch { refuse(error) }
            }
        }
    }

    /// Ends a ticket as another's duplicate: y alone.
    func duplicate(_ ticket: MachineTicket, of other: MachineTicket) -> KeyPrompt {
        let target = target(ticket), still = still(ticket), into = other.id
        return .destroy(target, question: "Close \(target.name) as a duplicate of \(name(other))?", facts: [.init(label: "Its report", value: "Goes to “\(other.title)”")], verb: "Close it", as: nil, stillValid: still) { [weak self] t in
            self?.send { try await $0.merge(ticket: t.id, into: into) }
        }
    }

    func undoDuplicate(_ ticket: MachineTicket) -> KeyPrompt {
        let target = target(ticket)
        return KeyPrompt(target, question: "Bring \(target.name) back as its own ticket?", verb: "Bring back", accepts: .yOrReturn, stillValid: { [weak self] in self?.source.tickets[$0.id]?.card.mergedInto != nil }) { [weak self] t, _ in
            self?.send { try await $0.unmerge(ticket: t.id) }
        }
    }

    /// A split's ticket kept whole: recorded as your answer.
    func keepWhole(_ ticket: MachineTicket) -> KeyPrompt? {
        guard let gate = gate(ticket), ["split", "split_failed"].contains(ticket.card.requested?["outcome"]?.string ?? "") else { return nil }
        return KeyPrompt(gate, question: "Keep \(gate.name) whole?", facts: [.init(label: "Recorded", value: "As your answer: the size limit is lifted for it")], verb: "Keep whole", accepts: .yOnly, stillValid: holds) { [weak self] gate, _ in
            self?.decide(gate, .approved, keepWhole: true)
        }
    }

    /// Intake's duplicate question, by the slot it lists each under.
    func dedup(_ ticket: MachineTicket) -> KeyPrompt? {
        guard let gate = gate(ticket) else { return nil }
        let candidates = QuestionPage(ticket).candidates
        let options = candidates.map { KeyPrompt.Option(id: $0.id, title: "Duplicate of \($0.title)", detail: $0.why, key: $0.slot <= 9 ? Character("\($0.slot)") : nil) }
            + [KeyPrompt.Option(id: "related", title: "Related, not the same", key: "r"), KeyPrompt.Option(id: "neither", title: "Neither", key: "n")]
        return KeyPrompt(gate, question: "Is \(gate.name) a duplicate?", verb: "Answer", accepts: .yOnly, body: .pick(.init(options: options)), stillValid: holds) { [weak self] gate, reply in
            guard case .pick(let id) = reply else { return }
            let choice: TicketDedupChoice = id == "neither" ? .neither : id == "related" ? .related(to: candidates.map(\.id)) : .duplicate(of: id)
            self?.send { try await $0.answerDedup(ticket: gate.ticket.id, choice) }
        }
    }

    /// Triage's questions, answered in one go from the ticket's page.
    func answer(_ ticket: MachineTicket, _ answers: [String: String]) {
        let kept = answers.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.value.isEmpty }
        guard !kept.isEmpty else { store().refuse("Answer at least one question."); return }
        send { try await $0.answer(ticket: ticket.id, kept) }
    }

    // MARK: - Findings, evidence, engines

    func dismiss(_ ticket: MachineTicket, _ finding: ResultPage.Finding) -> KeyPrompt {
        let target = target(ticket)
        return words(target, "Dismiss “\(finding.title)”", verb: "Dismiss", hint: "Why, if you want to say", holds: still(ticket)) { [weak self] t, reason in
            self?.send { try await $0.dismissFinding(ticket: t.id, finding.id, reason: reason.isEmpty ? nil : reason) }
        }
    }

    func waive(_ ticket: MachineTicket, _ finding: DesignPage.Finding, _ kind: TicketWaiver.Kind) -> KeyPrompt {
        let target = target(ticket)
        return words(target, kind == .accepted ? "Accept “\(finding.title)” as it is" : "“\(finding.title)” isn't a difference", verb: kind == .accepted ? "Accept" : "Waive", hint: "Why; it is kept with your name", needed: "Say why", holds: still(ticket)) { [weak self] t, reason in
            let waiver = TicketWaiver(kind, reason: reason)
            guard waiver.isWhole else { self?.store().refuse("A reason is 3 to 500 characters."); return }
            self?.send { try await $0.waiveDesignFinding(ticket: t.id, finding.id, waiver) }
        }
    }

    func addFinding(_ ticket: MachineTicket, _ finding: TicketNewFinding) {
        let key = UUID().uuidString.lowercased()
        send { try await $0.addFinding(ticket: ticket.id, finding, key: key) }
    }

    func rate(_ ticket: MachineTicket, useful: Bool, note: String? = nil) { send { try await $0.rateEvidence(ticket: ticket.id, useful: useful, note: note) } }

    func notUseful(_ ticket: MachineTicket) -> KeyPrompt {
        words(target(ticket), "What was the evidence missing?", verb: "Send", hint: "A word, if you want to say", holds: { _ in true }) { [weak self] _, note in
            self?.rate(ticket, useful: false, note: note.isEmpty ? nil : String(note.prefix(500)))
        }
    }

    func engine(_ ticket: MachineTicket, _ row: EnginesPage.Row) -> KeyPrompt {
        let target = target(ticket)
        let options = [KeyPrompt.Option(id: "", title: "The repository's, or the stage's own")] + row.choices.map { .init(id: $0.id, title: $0.id, detail: $0.auth, off: $0.off) }
        return KeyPrompt(target, question: "\(row.pack.replacingOccurrences(of: "_", with: " ").sentence) runs on", verb: "Set", accepts: .yOrReturn,
                         body: .pick(.init(options: options, cursor: row.isPicked ? options.firstIndex { $0.id == row.engine } ?? 0 : 0)), stillValid: { _ in true }) { [weak self] t, reply in
            guard case .pick(let id) = reply else { return }
            self?.send { try await $0.setEngine(ticket: t.id, pack: row.pack, id.isEmpty ? nil : id) }
        }
    }

    // MARK: - Several at once

    /// What marks can do together; nil when a key isn't for several.
    func prompt(_ action: TicketGateKeys.Action, marked: [MachineTicket]) -> KeyPrompt? {
        let targets = marked.map(target), shown = Dictionary(marked.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let still: Still = { [weak self] t in self?.source.tickets[t.id]?.state == shown[t.id]?.state }
        let facts = marked.prefix(8).map { KeyPrompt.Fact(label: name($0), value: $0.title) } + (marked.count > 8 ? [.init(label: "", value: "and \(marked.count - 8) more")] : [])
        let n = "\(targets.count) tickets"
        switch action {
        case .delete: return .destroyAll(targets, question: "Delete \(n)?", facts: facts, verb: "Delete \(targets.count)", as: nil, stillValid: still) { [weak self] in self?.delete($0) }
        case .abort: return .destroyAll(targets, question: "Stop what \(n) run?", facts: facts, verb: "Stop \(targets.count)", as: nil, stillValid: still) { [weak self] held in self?.each(held, "stopped") { try await $0.abort(ticket: $1) } }
        case .worktree: return .destroyAll(targets, question: "Remove \(n)' worktrees?", facts: facts, verb: "Remove \(targets.count)", as: nil, stillValid: still) { [weak self] held in self?.each(held, "removed") { try await $0.removeWorktree(ticket: $1) } }
        case .start:
            return KeyPrompt(each: targets, question: "Start \(n)?", facts: facts, verb: "Start \(targets.count)", stillValid: still) { [weak self] held, _ in self?.each(held, "started") { try await $0.start(ticket: $1) } }
        default: return nil
        }
    }

    /// One after another; each refusal is said with its ticket's name.
    private func each(_ targets: [TicketTarget], _ done: String, _ call: @escaping (MachineClient, String) async throws -> MachineTicket) {
        Task { [weak self] in
            guard let self else { return }
            var refused: [String] = []
            for t in targets {
                do { try await source.act { try await call($0, t.id) } } catch is CancellationError { return } catch { refused.append("\(t.name): \(MachineBacking.words(error))") }
            }
            if !refused.isEmpty { store().refuse("\(targets.count - refused.count) of \(targets.count) \(done). " + refused.joined(separator: " ")) }
        }
    }

    private func delete(_ targets: [TicketTarget]) {
        Task { [weak self] in
            guard let self else { return }
            var refused: [String] = []
            for t in targets {
                do {
                    _ = try await source.ask { try await $0.deleteTicket(t.id) }
                    source.remove(ticket: t.id)
                } catch is CancellationError { return } catch { refused.append("\(t.name): \(MachineBacking.words(error))") }
            }
            if !refused.isEmpty { store().refuse(refused.joined(separator: " ")) }
        }
    }

    // MARK: - Pieces

    private func tell(_ call: @escaping (MachineClient) async throws -> Void) {
        Task { [weak self] in
            do { _ = try await self?.source.ask(call) } catch { self?.refuse(error) }
        }
    }

    private func edit(_ target: TicketTarget, _ changes: TicketEdit.Changes) {
        guard let seq = source.version(of: target.id) else { return }
        Task { [weak self] in
            do { _ = try await self?.source.send(.init(ticket: target.id, changes: changes, seq: seq)) } catch { self?.refuse(error) }
        }
    }

    /// This Mac's session, while it is the one that holds the ticket.
    private func mine(_ ticket: MachineTicket) -> Here? {
        guard let id = UUID(uuidString: ticket.id), let here = here(id), ticket.session?.sessionId.lowercased() == MachineBoardMap.wire(here.session) else { return nil }
        return here
    }

    private func words<T: KeyTarget>(_ target: T, _ question: String, verb: String, hint: String, needed: String? = nil, facts: [KeyPrompt.Fact] = [], holds: @escaping @MainActor (T) -> Bool, _ answer: @escaping @MainActor (T, String) -> Void) -> KeyPrompt {
        KeyPrompt(target, question: question, facts: facts, verb: verb, accepts: .yOrReturn, body: .text(.init(hint: hint, needed: needed)), stillValid: holds) { t, reply in
            guard case .text(let text) = reply else { return }
            answer(t, text)
        }
    }
}
