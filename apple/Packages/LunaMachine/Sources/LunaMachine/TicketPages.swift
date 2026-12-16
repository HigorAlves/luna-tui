import Foundation

// What each section of a ticket's workspace says, read from the ticket and its detail. Pure; a part the
// machine didn't say is missing, never made up.

/// The plan, at its gate or after it: what Review and Plan show.
public struct PlanPage: Equatable, Sendable {
    public struct Scenario: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        /// "happy", "edge", "failure".
        public let kind: String
        public let layer: String?
        public let approach: String
        let criterion: String?
        let criterionRef: String?
    }
    public struct Criterion: Equatable, Sendable, Identifiable {
        public let id: String
        public let text: String
        public let scenarios: [Scenario]
    }
    public struct Step: Equatable, Sendable {
        public let text: String
        public let lines: Int?
        public let files: [String]
        /// Files the step creates.
        public let newFiles: [String]
        public let doneWhen: [String]
        /// The numbers of the earlier steps it needs finished first.
        public let needs: [Int]
    }
    /// How many steps can be built apart, and the most one group holds.
    public struct Groups: Equatable, Sendable { public let count: Int; public let largest: Int }
    public struct MapFile: Equatable, Sendable { public let path: String; public let role: String }
    public struct CodeMap: Equatable, Sendable {
        public let components: [String]
        public let files: [MapFile]
        public let entryPoints: [String]
        public let owners: [String]
        public let confidence: String?
        public let note: String?
        /// How many commits the graph is behind, when it is stale (0: the machine didn't say).
        public let stale: Int?
        /// Files by role, change first, then read, then test; a role with none is left out.
        public var byRole: [(role: String, paths: [String])] {
            ["change", "read", "test"].compactMap { role in
                let paths = files.filter { $0.role == role }.map(\.path)
                return paths.isEmpty ? nil : (role, paths)
            }
        }
    }
    public struct Score: Equatable, Sendable { public let label: String; public let value: String }
    /// One thing that happened to the plan: an edit, a send-back, a rejection, an approval.
    public struct HistoryEntry: Equatable, Sendable {
        /// Which plan (each re-plan is a new gate): 1, 2, ...
        public let plan: Int
        public let at: String?
        public let text: String
        public let reason: String?
    }
    public struct Check: Equatable, Sendable {
        public let name: String
        /// "proceed", "flag", "ask", "skipped".
        public let verdict: String
        public var isFlagged: Bool { ["flag", "ask"].contains(verdict) }
    }
    public struct Child: Equatable, Sendable {
        public let title: String
        public let lines: Int?
        public let criteria: [String]
        /// The repository the part goes to (`owner/name`), when the split spans repositories.
        public var repo: String? = nil
    }

    public let brief: String?
    public let criteria: [Criterion]
    /// Criteria no scenario names and nobody excused: an approval is refused over them (`u` excuses).
    public let gaps: [Criterion]
    public let steps: [Step]
    public let assumptions: [String]
    public let outOfScope: [String]
    public let rollback: String?
    public let migration: String?
    public let risk: String?
    /// "low", "medium", "high".
    public let riskLevel: String?
    public let checks: [Check]
    /// What to look at first, each said once.
    public let flags: [String]
    public let approvers: PlanApprovers
    /// "archive", "conversation", "split", "split_failed"; nil for a plan.
    public let outcome: String?
    public let reply: String?
    public let archiveReason: String?
    public let children: [Child]
    /// Files of the code map by role.
    public let files: [(path: String, role: String)]
    /// The code map whole; nil when the plan was written without one (`mapNote` says why).
    public let codeMap: CodeMap?
    public let mapNote: String?
    public let groups: Groups?
    /// "Blast radius 3", in the machine's order.
    public let riskScores: [Score]
    public let lane: String?
    public let laneNote: String?
    /// "passed", "2 findings open", "a member did not answer"; nil when the plan had no council.
    public let council: String?
    /// Every scenario the plan or the test check holds, matched to a criterion or not.
    public let scenarios: [Scenario]
    /// Oldest first, across every version of the plan.
    public let historyEntries: [HistoryEntry]
    /// Newest last: each edit and each answer.
    public let history: [String]
    public let isOpen: Bool
    /// The people's comments added since this plan was written: information only.
    public let commentsSince: Int

    public init?(_ ticket: MachineTicket, _ detail: TicketDetail?) {
        let approval = detail?.latest("awaiting_approval")
        guard let asked = approval?.requested ?? (ticket.atPlanGate ? ticket.card.requested : nil) else { return nil }
        isOpen = approval.map { $0.decision == nil } ?? ticket.atPlanGate
        brief = asked["brief"]?.text
        let outcome = asked["outcome"]?.string
        self.outcome = outcome
        let scenarios = Self.scenarios(asked, detail)
        self.scenarios = scenarios
        let rows = Self.criteriaRows(asked, ticket)
        criteria = rows.map { row in
            Criterion(id: row.id, text: row.text, scenarios: scenarios.filter { s in
                s.criterionRef.map { $0 == row.id } ?? (s.criterion.map { Self.normal($0) == Self.normal(row.text) } ?? false)
            })
        }
        let report = asked["coverageReport"]
        let excused = report?["untestable"]?.strings ?? []
        let open = isOpen && outcome == nil ? (report?["gaps"]?.strings ?? []).filter { !excused.contains($0) } : []
        let all = criteria
        gaps = open.map { id in all.first { $0.id == id } ?? Criterion(id: id, text: "", scenarios: []) }
        let planned = asked["plan"]?["steps"]?.list ?? []
        steps = (planned.isEmpty ? asked["slices"]?.list ?? [] : planned).compactMap { step in
            guard let text = step["description"]?.text ?? step["title"]?.text else { return nil }
            var files: [String] = []
            for file in (step["files"]?.strings ?? []) + (step["touchpoints"]?.strings ?? []) where !files.contains(file) { files.append(file) }
            return Step(text: text, lines: step["est_loc"]?.int, files: files, newFiles: step["new_files"]?.strings ?? [],
                        doneWhen: step["done_when"]?.strings ?? [], needs: (step["needs"]?.list ?? []).compactMap(\.int))
        }
        assumptions = asked["assumptions"]?.strings ?? []
        outOfScope = asked["plan"]?["out_of_scope"]?.strings ?? []
        rollback = asked["rollback"]?.text ?? asked["plan"]?["rollback"]?.text
        migration = asked["plan"]?["migration"]?.text ?? asked["migration"]?.text
        riskLevel = asked["risk"]?["level"]?.string
        risk = Self.riskLine(asked)
        checks = ["coverage", "plan", "risk"].compactMap { name in asked["verdicts"]?[name]?.string.map { Check(name: name, verdict: $0) } }
        approvers = PlanApprovers(asked)
        reply = asked["reply"]?.text
        archiveReason = asked["archiveReason"]?.text
        children = (asked["split"]?["children"]?.list ?? []).compactMap { child in
            child["title"]?.text.map { Child(title: $0, lines: child["est_loc"]?.int, criteria: child["criteria"]?.strings ?? [], repo: child["repo"]?.string) }
        }
        files = (asked["map"]?["files"]?.list ?? []).compactMap { file in
            if let path = file.text { return (path, "change") }
            return file["path"]?.text.map { ($0, file["role"]?.string ?? "change") }
        }
        let map = asked["map"]
        if case .object? = map {
            let stale = map?["stale"]?.bool == true
            codeMap = CodeMap(components: map?["components"]?.strings ?? [], files: files.map { MapFile(path: $0.path, role: $0.role) }, entryPoints: map?["entry_points"]?.strings ?? [],
                              owners: map?["owners"]?.strings ?? [], confidence: map?["confidence"]?.text, note: map?["note"]?.text, stale: stale ? map?["behind"]?.int ?? 0 : nil)
        } else { codeMap = nil }
        mapNote = asked["mapNote"]?.text
        if let count = asked["groups"]?["count"]?.int, count > 0 { groups = Groups(count: count, largest: asked["groups"]?["largest"]?.int ?? 0) } else { groups = nil }
        riskScores = [("Blast radius", "blast_radius"), ("Reversibility", "reversibility"), ("Data sensitivity", "data_sensitivity")].compactMap { label, key in
            asked["risk"]?["scores"]?[key]?.number.map { Score(label: label, value: $0.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US")))) }
        }
        lane = asked["lane"]?.text
        laneNote = asked["laneNote"]?.text
        council = Self.council(asked)
        flags = Self.flags(asked, rows: rows, excused: excused, checks: checks)
        historyEntries = Self.entries(detail)
        history = historyEntries.map { entry in entry.reason.map { "\(entry.text) · \($0)" } ?? entry.text }
        commentsSince = detail?.plan?.commentsSince ?? 0
    }

    public static func == (a: PlanPage, b: PlanPage) -> Bool {
        (a.brief, a.criteria, a.gaps, a.steps, a.risk, a.outcome) == (b.brief, b.criteria, b.gaps, b.steps, b.risk, b.outcome)
            && (a.flags, a.history, a.isOpen, a.assumptions, a.checks, a.children) == (b.flags, b.history, b.isOpen, b.assumptions, b.checks, b.children)
            && a.files.elementsEqual(b.files) { $0 == $1 }
            && (a.codeMap, a.mapNote, a.groups, a.riskScores, a.lane, a.council) == (b.codeMap, b.mapNote, b.groups, b.riskScores, b.lane, b.council)
            && (a.scenarios, a.historyEntries) == (b.scenarios, b.historyEntries)
    }

    /// Whether the plan or its test check holds cases: the Tests tab's rule, before any verdict exists.
    public static func hasCases(_ detail: TicketDetail?) -> Bool {
        !(detail?.latest("awaiting_test_check")?.requested["cases"]?.list ?? []).isEmpty || !(detail?.latest("awaiting_approval")?.requested["cases"]?.list ?? []).isEmpty
    }

    private static func council(_ asked: WireValue) -> String? {
        guard let turns = asked["council"]?["transcript"]?.list, !turns.isEmpty else { return nil }
        if asked["council"]?["passed"]?.bool == true { return "passed" }
        if turns.contains(where: { $0["summary"]?.string?.hasPrefix("did not answer") == true }) { return "a member did not answer" }
        let open = ["security", "second"].compactMap { member in turns.last { $0["member"]?.string == member } }.reduce(0) { $0 + ($1["findings"]?.list.count ?? 0) }
        return "\(open) finding\(open == 1 ? "" : "s") open"
    }

    private static func criteriaRows(_ asked: WireValue, _ ticket: MachineTicket) -> [(id: String, text: String)] {
        let planned = (asked["plan"]?["acceptance_criteria"]?.list ?? []).compactMap { c in c["id"]?.text.flatMap { id in c["text"]?.text.map { (id, $0) } } }
        if !planned.isEmpty { return planned }
        let listed = asked["criteria"]?.strings ?? []
        return (listed.isEmpty ? ticket.criteria : listed).enumerated().map { ("C\($0.offset + 1)", $0.element) }
    }

    static func scenarios(_ asked: WireValue, _ detail: TicketDetail?) -> [Scenario] {
        let gate = detail?.latest("awaiting_test_check")?.requested["cases"]?.list ?? []
        return (gate.isEmpty ? asked["cases"]?.list ?? [] : gate).enumerated().compactMap { i, c in
            guard let title = c["title"]?.text else { return nil }
            return Scenario(id: c["id"]?.text ?? "S\(i + 1)", title: title, kind: c["type"]?.text ?? "happy", layer: c["layer"]?.text,
                            approach: c["approach"]?.text ?? c["test"]?.text ?? "", criterion: c["criterion"]?.text, criterionRef: c["criterion_ref"]?.text)
        }
    }

    private static func normal(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }

    private static func riskLine(_ asked: WireValue) -> String? {
        guard let level = asked["risk"]?["level"]?.string else { return nil }
        let scores = [("blast", "blast_radius"), ("reversibility", "reversibility"), ("data", "data_sensitivity")].compactMap { label, key in
            asked["risk"]?["scores"]?[key]?.number.map { "\(label) \($0.formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))))" }
        }
        return scores.isEmpty ? level : "\(level) · \(scores.joined(separator: " · "))"
    }

    private static func flags(_ asked: WireValue, rows: [(id: String, text: String)], excused: [String], checks: [Check]) -> [String] {
        var out: [String] = (asked["planIssues"]?.strings ?? []).map { "Plan: \($0)" }
        let text = { (id: String) in rows.first { $0.id == id }.map { "\(id): \($0.text)" } ?? id }
        out += (asked["coverageReport"]?["gaps"]?.strings ?? []).filter { !excused.contains($0) }.map { "No scenario for \(text($0))" }
        out += excused.map { "Excused as untestable: \(text($0))" }
        if let raised = asked["riskRaised"]?.text { out.append("Risk raised: \(raised)") }
        if let set = asked["overrides"]?["risk"]?["level"]?.string {
            out.append(asked["overrides"]?["risk"]?["applied"]?.bool == true ? "You set the risk to \(set)" : "You set the risk to \(set); the Harness's own still counts")
        }
        if asked["map"]?["stale"]?.bool == true { out.append("The code map is \(asked["map"]?["behind"]?.int.map(String.init) ?? "many") commits behind") }
        for flag in asked["flagged"]?.strings ?? [] {
            if let field = flag.split(separator: ".", maxSplits: 1).last, flag.hasPrefix("triage.") { out.append("Triage wasn't sure of the \(field)") }
            else if flag.hasPrefix("council.") { out.append("The council has findings open (\(flag.dropFirst("council.".count)))") }
            // A check's own name says nothing a check's line doesn't.
            else if !["coverage", "plan", "risk", "map stale"].contains(flag) { out.append(flag) }
        }
        for check in checks where check.isFlagged && !out.contains(where: { $0.lowercased().hasPrefix(check.name) || (check.name == "coverage" && $0.hasPrefix("No scenario")) }) {
            out.append(check.verdict == "ask" ? "The \(check.name) check is unsure" : "The \(check.name) check flagged it")
        }
        var seen = Set<String>()
        return out.filter { seen.insert(normal($0)).inserted }
    }

    private static func entries(_ detail: TicketDetail?) -> [HistoryEntry] {
        (detail?.approvals ?? []).filter { $0.kind == "awaiting_approval" }.enumerated().flatMap { index, approval -> [HistoryEntry] in
            let edits = (approval.requested["revisions"]?.list ?? []).map { revision -> HistoryEntry in
                var fields: [String] = []
                if case .object(let after)? = revision["after"] { fields = after.keys.sorted() }
                return HistoryEntry(plan: index + 1, at: revision["at"]?.string, text: "\(fields.isEmpty ? "plan" : fields.joined(separator: ", ")) edited", reason: nil)
            }
            let answer = approval.decision.map { decision in
                HistoryEntry(plan: index + 1, at: approval.decidedAt, text: decision.replacingOccurrences(of: "_", with: " "), reason: approval.reason)
            }
            return edits + [answer].compactMap { $0 }
        }
    }
}

/// A gate's question: what it asks, and what can be picked.
public struct QuestionPage: Equatable, Sendable {
    public struct Question: Equatable, Sendable, Identifiable {
        public let id: String
        public let text: String
        public let recommended: String?
    }
    public struct Candidate: Equatable, Sendable, Identifiable {
        public let id: String
        public let slot: Int
        public let title: String
        public let why: String?
    }
    public struct Change: Equatable, Sendable { public let pack: String; public let what: String; public let why: String? }

    public let title: String
    public let questions: [Question]
    public let settled: [(question: String, answer: String)]
    public let candidates: [Candidate]
    /// What Intake's gate misses, in words.
    public let missing: [String]
    public let config: String?
    public let changes: [Change]
    public let rules: [String]
    public let notes: [String]
    public let error: String?
    public let note: String?
    /// The base image a setup names: approving the setup doesn't approve it.
    public let baseImage: String?

    public init(_ ticket: MachineTicket, _ detail: TicketDetail? = nil) {
        let asked = ticket.card.requested ?? detail?.open?.requested ?? [:]
        title = TicketWords.question(ticket, detail) ?? TicketWords.state(ticket.state)
        questions = Self.questions(asked)
        settled = (asked["settledByCouncil"]?.list ?? []).compactMap { s in s["question"]?.text.flatMap { q in s["answer"]?.text.map { (q, $0) } } }
        candidates = (asked["candidates"]?.list ?? []).enumerated().compactMap { i, c in
            c["id"]?.text.map { Candidate(id: $0, slot: c["slot"]?.int ?? i + 1, title: c["title"]?.text ?? String($0.prefix(8)), why: c["why"]?.text ?? c["score"]?.number.map { "\(Int(($0 * 100).rounded())) % alike" }) }
        }
        missing = (asked["missing"]?.strings ?? []).map {
            switch $0 {
            case "repository": "which repository it is for"
            case "reporter": "a way to reach the reporter"
            case "text": "more detail on what is wrong"
            default: "more context"
            }
        }
        config = asked["config"]?.text
        changes = (asked["changes"]?.list ?? []).map { c in
            let moved = ["engine", "effort"].compactMap { key in c[key]?["from"]?.string.flatMap { from in c[key]?["to"]?.string.map { "\(key) \(from) → \($0)" } } }
            return Change(pack: c["pack"]?.string ?? "?", what: moved.joined(separator: " · "), why: c["why"]?.text)
        }
        rules = (asked["rules"]?.list ?? []).compactMap { $0.text ?? $0["rule"]?.text ?? $0["text"]?.text }
        notes = asked["notes"]?.strings ?? []
        error = asked["error"]?.text
        note = asked["note"]?.text
        baseImage = asked["sandboxBase"]?.text
    }

    static func questions(_ asked: WireValue) -> [Question] {
        (asked["questions"]?.list ?? []).enumerated().compactMap { i, q in
            (q["question"]?.text ?? q.text).map { Question(id: "\(i)", text: $0, recommended: q["recommended"]?.text) }
        }
    }

    public static func == (a: QuestionPage, b: QuestionPage) -> Bool {
        (a.title, a.questions, a.candidates, a.missing, a.config) == (b.title, b.questions, b.candidates, b.missing, b.config)
            && (a.changes, a.rules, a.notes, a.error, a.note) == (b.changes, b.rules, b.notes, b.error, b.note)
            && a.settled.elementsEqual(b.settled) { $0 == $1 }
    }
}

/// Why it stopped, and what it said.
public struct StoppedPage: Equatable, Sendable {
    public let head: String
    public let sentence: String?
    /// "82 % sure · judged by the escalation check".
    public let how: String?
    /// The code a person may correct; nil when none was decided.
    public let reason: String?
    public let summary: String?
    public let questions: [QuestionPage.Question]
    /// The last lines of the failing output, and how many came before them.
    public let output: [String]
    public let earlier: Int
    public let resumesAt: String?
    /// Whether the machine would answer it by itself, and whether it was told to wait.
    public let auto: Bool
    public let held: Bool

    public static let shown = 20

    public init(_ ticket: MachineTicket, _ detail: TicketDetail? = nil) {
        let asked = (ticket.state == "escalated" ? ticket.card.requested : nil) ?? detail?.approvals.last { $0.kind == "escalated" && $0.decision == nil }?.requested ?? [:]
        let decided = asked["escalationDecision"]
        reason = decided?["reason"]?.string
        let said = ticket.reason.flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
        let state = TicketWords.state(ticket.state).prefix(1).uppercased() + TicketWords.state(ticket.state).dropFirst()
        if let reason { head = "\(state) · \(TicketWords.escalation(reason))"; sentence = said }
        else { head = said.map { "\(state) · \($0)" } ?? state; sentence = nil }
        var how: [String] = []
        if let sure = decided?["confidence"]?.number { how.append("\(Int((sure * 100).rounded())) % sure") }
        switch decided?["source"]?.string {
        case "fact": how.append("settled by a fact")
        case "decision": how.append("judged by the escalation check")
        case "agent": how.append("from the agent's own word")
        default: break
        }
        self.how = how.isEmpty ? nil : how.joined(separator: " · ")
        summary = asked["summary"]?.text
        questions = QuestionPage.questions(asked)
        let lines = (asked["outputTail"]?.text ?? "").split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let kept = lines == [""] ? [] : lines
        output = Array(kept.suffix(Self.shown))
        earlier = max(0, kept.count - Self.shown)
        resumesAt = ticket.card.resumeTo.map(TicketWords.state)
        let auto = asked["auto"]
        if case .object? = auto { self.auto = true } else { self.auto = false }
        held = auto?["held"]?.bool ?? false
    }
}

/// What a stage does now.
public struct NowPage: Equatable, Sendable {
    public struct Meter: Equatable, Sendable { public let label: String; public let used: Double; public let max: Double; public let text: String }
    public let title: String
    public let engine: String?
    public let startedAt: String?
    public let scenarios: [TicketProgress.Scenario]
    public let meters: [Meter]
    public let spentUsd: Double?
    /// The session that holds it, in its words.
    public let session: TicketSession?
    public let waitsForSlot: Bool

    public init(_ ticket: MachineTicket, _ detail: TicketDetail? = nil) {
        title = TicketWords.state(ticket.state)
        engine = detail?.running?.engine
        startedAt = detail?.running?.startedAt
        scenarios = detail?.progress?.scenarios ?? []
        session = ticket.session
        spentUsd = detail?.spentUsd ?? ticket.spentUsd ?? ticket.session?.costUsd
        waitsForSlot = ticket.queued
        var meters: [Meter] = []
        if let budget = detail?.progress?.budget, let limits = budget.limits {
            func add(_ label: String, _ used: Double?, _ max: Double?, _ unit: String) {
                guard let used, let max, max > 0 else { return }
                meters.append(Meter(label: label, used: used, max: max, text: "\(Self.short(used)) of \(Self.short(max))\(unit)"))
            }
            add("Iterations", budget.iterations, limits.max_iterations, "")
            add("Tokens", budget.tokens, limits.max_tokens, "")
            add("Time", budget.minutes, limits.max_minutes, " min")
        }
        self.meters = meters
    }

    static func short(_ n: Double) -> String {
        switch n {
        case 1_000_000...: "\((n / 1_000_000).formatted(.number.precision(.fractionLength(0...1)).locale(Locale(identifier: "en_US"))))M"
        case 10_000...: "\(Int((n / 1000).rounded()))K"
        default: "\(Int(n.rounded()))"
        }
    }
}

/// What it came to: what changed, what review found, the pull request.
public struct ResultPage: Equatable, Sendable {
    public struct Finding: Equatable, Sendable, Identifiable {
        public let id: String
        public let level: String
        public let title: String
        public let place: String?
        public let criterion: String?
        public let unsure: Bool
        public let body: String?
    }
    public let releaseQuestion: String?
    public let isHighRisk: Bool
    public let checklist: [TicketShip.Item]
    public let what: String?
    public let why: String?
    /// Open ones, blockers first.
    public let findings: [Finding]
    /// The ones that ended: who waived or dismissed them.
    public let settled: [(title: String, how: String)]
    public let review: ReviewDraft?
    public let pr: TicketShip.PR?
    public let isReady: Bool

    public static let levels = ["blocker", "should_fix", "nit"]
    public static func label(_ level: String) -> String { level == "should_fix" ? "Fix" : level == "blocker" ? "Blocker" : "Nit" }

    public init(_ ticket: MachineTicket, _ detail: TicketDetail? = nil) {
        let asked = ticket.card.requested ?? detail?.open?.requested ?? [:]
        let release = asked["gate"]?.string == "ship_approval"
        releaseQuestion = release ? asked["question"]?.text ?? "Safe to release now?" : nil
        isHighRisk = asked["risk"]?.string == "high" || asked["evidence"]?["risk"]?.string == "high" || ticket.card.evidence?.risk == "high"
        let own = release ? (asked["checklist"]?.list ?? []).compactMap { try? $0.decoded(as: TicketShip.Item.self) } : []
        checklist = own.isEmpty ? detail?.ship?.checklist ?? [] : own
        let summary = [detail?.latest("awaiting_ship")?.requested["pack"], asked["pack"], asked["evidence"]].compactMap { $0?["diffSummary"] }.first
        what = summary?["what"]?.text ?? ticket.card.evidence?.summary
        why = summary?["why"]?.text
        let all = detail?.reports?.verify?.findings ?? []
        findings = Self.levels.flatMap { level in
            all.filter { $0.resolution == nil && Self.level($0.severity) == level }.enumerated().map { i, f in
                Finding(id: f.id.isEmpty ? "\(level)-\(i)" : f.id, level: level, title: f.title, place: f.path.isEmpty ? nil : "\(f.path):\(f.line)", criterion: f.criterion, unsure: f.unsure, body: f.body)
            }
        }
        settled = all.compactMap { f in f.resolution.map { (f.title, [$0.status, $0.by].compactMap { $0 }.joined(separator: " by ")) } }
        review = ticket.route == "review" && ticket.state == "awaiting_ship" ? ticket.gate?.review : nil
        pr = detail?.ship?.pr
        isReady = detail?.ship?.ready ?? false
    }

    private static func level(_ severity: String) -> String {
        switch severity {
        case "blocker", "critical", "high": "blocker"
        case "should_fix", "major", "medium": "should_fix"
        default: "nit"
        }
    }

    public static func == (a: ResultPage, b: ResultPage) -> Bool {
        (a.releaseQuestion, a.isHighRisk, a.checklist, a.what, a.why) == (b.releaseQuestion, b.isHighRisk, b.checklist, b.what, b.why)
            && (a.findings, a.review, a.pr, a.isReady) == (b.findings, b.review, b.pr, b.isReady) && a.settled.elementsEqual(b.settled) { $0 == $1 }
    }
}

/// The design block: each frame beside its build, and the differences.
public struct DesignPage: Equatable, Sendable {
    public struct Finding: Equatable, Sendable, Identifiable {
        public let id: String
        public let severity: String
        public let title: String
        public let expected: String?
        public let actual: String?
        /// "waived by ana", once it is let through.
        public let settled: String?
    }
    public struct Frame: Equatable, Sendable, Identifiable {
        public let id: String
        public let title: String
        public let verdict: String
        public let pair: String?
        public let findings: [Finding]
    }
    public let frames: [Frame]
    /// Findings of no frame.
    public let other: [Finding]
    /// Its gate is open: findings can be waived.
    public let isOpen: Bool

    public init?(_ detail: TicketDetail) {
        let gate = detail.approvals.last { $0.kind == "awaiting_design" }
        let design: WireValue? = gate?.requested["design"] ?? detail.reports?.verify?.design
        guard let design, case .object = design else { return nil }
        isOpen = gate.map { $0.decision == nil } ?? false
        let all = (design["findings"]?.list ?? []).enumerated().map { i, f -> (WireValue, Finding) in
            let d = f["design"]
            let end = f["resolution"].flatMap { r in r["status"]?.string.map { [$0, r["by"]?.string].compactMap { $0 }.joined(separator: " by ") } }
            return (d ?? .null, Finding(id: f["id"]?.string ?? "\(i)", severity: f["severity"]?.string ?? "nit", title: f["title"]?.text ?? "A difference",
                                        expected: d?["expected"]?.text, actual: d?["actual"]?.text, settled: end))
        }
        var placed = Set<Int>()
        frames = (design["parity"]?["frames"]?.list ?? []).enumerated().map { i, frame in
            let mine = all.indices.filter { n in
                let d = all[n].0
                return !placed.contains(n) && d["frame"] != nil && d["frame"] == frame["frame"] && d["node"] == frame["node"]
                    && (d["viewport"] == nil || d["viewport"] == frame["viewport"]) && (d["state"] == nil || d["state"] == frame["state"])
            }
            placed.formUnion(mine)
            let verdict = frame["status"]?.string == "compared"
                ? frame["diffRatio"]?.number.map { "compared · \(($0 * 100).formatted(.number.precision(.fractionLength(1)).locale(Locale(identifier: "en_US")))) % differs" } ?? "compared"
                : frame["reason"]?.text.map { "not compared: \($0)" } ?? "not compared"
            let title = [frame["scenario"]?.text, frame["viewport"]?.text, frame["state"]?.text, frame["name"]?.text].compactMap { $0 }.joined(separator: " · ")
            return Frame(id: "\(i)", title: title.isEmpty ? "A frame" : title, verdict: verdict, pair: frame["pair"]?.text, findings: mine.map { all[$0].1 })
        }
        other = all.indices.filter { !placed.contains($0) }.map { all[$0].1 }
    }
}

/// The engines a ticket's packs run on (`GET /packs`, `GET /engines`).
public struct TicketPack: Decodable, Equatable, Sendable, Identifiable {
    public struct Engines: Decodable, Equatable, Sendable { public let `default`: String?; public let allowed: [String] }
    public let id: String
    public let kind: String?
    public let engines: Engines?
    public let states: [String]

    enum CodingKeys: String, CodingKey { case id, kind, engines, states }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        kind = c.lenient(.kind)
        engines = c.lenient(.engines)
        states = c.list(.states)
    }
}

public struct TicketEngine: Decodable, Equatable, Sendable, Identifiable {
    public let id: String
    public let auth: String?
    public let available: Bool
    public let reason: String?

    enum CodingKeys: String, CodingKey { case id, auth, available, reason }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        auth = c.lenient(.auth)
        available = c.lenient(.available) ?? false
        reason = c.lenient(.reason)
    }
}

public struct EnginesPage: Equatable, Sendable {
    /// Whether one of them can be picked still.
    public static func canPick(_ rows: [Row]) -> Bool { rows.contains { !$0.isFixed } }
    public struct Choice: Equatable, Sendable, Identifiable {
        public let id: String
        /// Who pays: "subscription", "chatgpt", "api-key".
        public let auth: String?
        /// Why it can't run; nil when it can.
        public let off: String?
    }
    public struct Row: Equatable, Sendable, Identifiable {
        public var id: String { pack }
        public let pack: String
        public let engine: String?
        /// Picked on this ticket; else the repository's, or the pack's.
        public let isPicked: Bool
        public let choices: [Choice]
        /// The stage started: its engine can't change.
        public let isFixed: Bool
    }
    public let rows: [Row]

    /// Only the packs a ticket's stages run.
    public init(_ ticket: MachineTicket, _ detail: TicketDetail?, packs: [TicketPack], engines: [TicketEngine]) {
        let started = Set((detail?.runs ?? []).map(\.stage))
        rows = packs.filter { !$0.states.isEmpty && ($0.engines?.allowed.isEmpty == false) }.map { pack in
            let picked = ticket.card.engines[pack.id]
            return Row(pack: pack.id, engine: picked ?? pack.engines?.default, isPicked: picked != nil, choices: (pack.engines?.allowed ?? []).map { id in
                let engine = engines.first { $0.id == id }
                return Choice(id: id, auth: engine?.auth, off: engine.map { $0.available ? nil : $0.reason ?? "not available" } ?? "not on this Harness")
            }, isFixed: pack.states.contains { started.contains($0) })
        }
    }
}

extension MachineClient {
    public func packs() async throws -> [TicketPack] { (try await send("GET", MachinePath("packs")) as Lossy<TicketPack>).elements }
    public func engines() async throws -> [TicketEngine] { (try await send("GET", MachinePath("engines")) as Lossy<TicketEngine>).elements }
}

// MARK: - References

/// What a ticket points to: a page on the web, or another ticket of the machine's.
public struct TicketReference: Equatable, Sendable, Identifiable {
    public let label: String
    public let title: String
    /// http or https; nothing else is a page.
    public var url: URL?
    /// The machine's ticket, when this Mac holds it.
    public var ticket: String?
    public var id: String { "\(label)|\(url?.absoluteString ?? ticket ?? title)" }

    public init(label: String, title: String, url: URL? = nil, ticket: String? = nil) {
        self.label = label
        self.title = title
        self.url = url
        self.ticket = ticket
    }

    /// Each once: where it came from first, its own links, then the tickets it is tied to. `name` says a ticket's here; nil: it isn't.
    public static func all(_ ticket: MachineTicket, _ detail: TicketDetail?, name: (String) -> String?) -> [TicketReference] {
        let card = ticket.card
        var out: [TicketReference] = [], pages: Set<String> = [], ids: Set<String> = []
        func page(_ label: String, _ text: String?, _ title: String? = nil) {
            guard let text, let url = URL(string: text), ["https", "http"].contains(url.scheme?.lowercased() ?? ""), let host = url.host(), pages.insert(url.absoluteString).inserted else { return }
            out.append(TicketReference(label: label, title: title ?? host + (url.path() == "/" ? "" : url.path()), url: url))
        }
        func other(_ label: String, _ id: String) {
            guard ids.insert("\(label)|\(id)").inserted else { return }
            let named = name(id)
            out.append(TicketReference(label: label, title: named ?? String(id.prefix(8)), ticket: named == nil ? nil : id))
        }
        let source = card.sourceDetail
        page("Issue", source?["url"]?.string ?? source?["permalink"]?.string)
        if let jira = card.jira { page("Jira", jira.url ?? jira.site.map { "https://\($0)/browse/\(jira.key)" }, jira.key) }
        if let pr = detail?.ship?.pr { page("Pull request", pr.url, "#\(pr.number)") }
        for (label, text) in card.links.sorted(by: { $0.key < $1.key }) { page(label, text) }
        if let id = card.mergedInto { other("Merged into", id) }
        if let id = card.splitFrom { other("Split from", id) }
        for id in card.dependsOn { other("Waits for", id) }
        for id in card.related { other("Related", id) }
        for id in card.merged { other("Merged here", id) }
        for id in card.splitInto { other("Split into", id) }
        return out
    }
}
