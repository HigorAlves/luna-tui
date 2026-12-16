import Foundation

/// The tabs of a ticket's full page: Detail, then the design's five, in its order, then what the machine has beyond them, only for
/// a ticket that has it. `1`–`9` jump to the ones present. luna-tui's sections (`apps/board/src/detail.rs`) are the extras:
/// Review stands in for Plan at the plan's gate, and Design, Stopped, Result and Question are there only for a ticket they
/// describe. Pure.
public enum TicketSection: String, CaseIterable, Sendable, Identifiable {
    case detail, activity, runs, diff, timeline
    case review, plan, tests, pr, engines, evidence, result, question, stopped, design
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .detail: "Detail"
        case .activity: "Activity"
        case .runs: "Runs"
        case .diff: "Changes"
        case .timeline: "Timeline"
        case .review: "Review"
        case .plan: "Plan"
        case .tests: "Tests"
        case .pr: "PR"
        case .engines: "Engines"
        case .evidence: "Evidence"
        case .result: "Result"
        case .question: "Question"
        case .stopped: "Stopped"
        case .design: "Design"
        }
    }

    /// The design's own tabs (its comments are at the foot of Detail).
    public static let design5: [TicketSection] = [.activity, .runs, .diff, .timeline]

    /// Where the page opens: on what the person came for.
    public static func opening(_ ticket: MachineTicket) -> TicketSection {
        switch ticket.state {
        case "awaiting_approval": .review
        case "awaiting_test_check": .tests
        case "awaiting_design": .design
        case _ where ticket.isStopped: .stopped
        case _ where ticket.asksQuestion: .question
        case _ where ticket.isResult: .result
        default: .detail
        }
    }

    /// The tabs: the five, then the extras the ticket has. Without the detail, the ones its state alone decides.
    public static func rail(_ ticket: MachineTicket, _ detail: TicketDetail?, hasDiff: Bool = false) -> [TicketSection] {
        let detail = detail.flatMap { $0.task.id == ticket.id ? $0 : nil }
        let design = ticket.state == "awaiting_design" || detail.flatMap(DesignPage.init) != nil
        return [.detail] + design5 + [TicketSection.review, .plan, .tests, .pr, .engines, .evidence, .result, .question, .stopped, .design].filter { section in
            switch section {
            case .review: ticket.atPlanGate
            case .plan: !ticket.atPlanGate && (detail?.plan != nil || detail?.latest("awaiting_approval") != nil)
            case .tests: detail.map { !($0.tests?.cases.isEmpty ?? true) || (!ticket.atPlanGate && PlanPage.hasCases($0)) } ?? false
            case .pr: detail.map { $0.pr != nil || $0.ship?.pr != nil } ?? false || ticket.session?.pr != nil
            case .engines: detail.map { !$0.engines.isEmpty } ?? false
            case .evidence: detail.map { !$0.artifacts.isEmpty } ?? false || ticket.card.evidence != nil
            case .result: ticket.isResult
            case .question: ticket.asksQuestion
            case .stopped: ticket.isStopped
            case .design: design
            default: false
            }
        }
    }

    /// `1`–`9` on the tabs.
    public static func digit(_ n: Int, in rail: [TicketSection]) -> TicketSection? { (1...9).contains(n) && n <= rail.count ? rail[n - 1] : nil }

    public func step(_ by: Int, in rail: [TicketSection]) -> TicketSection {
        guard !rail.isEmpty else { return self }
        guard let at = rail.firstIndex(of: self) else { return rail[0] }
        return rail[((at + by) % rail.count + rail.count) % rail.count]
    }
}

extension MachineTicket {
    public var atPlanGate: Bool { state == "awaiting_approval" }
    /// It ended without shipping, or waits for a usage window.
    public var isStopped: Bool { ["escalated", "failed", "aborted", "paused_rate_limit"].contains(state) }
    public var isEnded: Bool { ["closed", "archived"].contains(state) }
    /// At or past shipping. `ci_watch` is not: the checks are still watched.
    public var isResult: Bool { ["awaiting_ship", "shipping", "pr_watch", "reviewing_memory", "closed", "archived", "done"].contains(state) }
    /// Its gate asks something the plan's and the tests' don't: answers, a setup, Intake's.
    public var asksQuestion: Bool { ["awaiting_setup", "awaiting_answers"].contains(state) || (state == "draft" && waitingOnYou) }
    /// Intake asks whether it is a duplicate.
    public var asksDedup: Bool { state == "awaiting_setup" && card.requested?["kind"]?.string == "dedup" }
    /// A stage, or a session, works on it.
    public var isUnderWay: Bool {
        (running || queued || state == "ci_watch" || state == "in_session") && !atPlanGate && !isStopped && !isResult && !asksQuestion
    }
    /// "LUNA-14", or the short id of one with no project.
    public func name(prefix: String?) -> String {
        if let prefix, let number { return "\(prefix)-\(number)" }
        return String(id.prefix(8))
    }
}

/// The machine's words for a gate and for why a ticket stopped, as a person reads them.
public enum TicketWords {
    /// The ticket's open gate posts a review on a pull request (a review task at Ship, with its review read from the gate).
    public static func postsReview(_ ticket: MachineTicket) -> Bool {
        ticket.route == "review" && ticket.state == "awaiting_ship" && ticket.gate?.review != nil
    }

    /// What the open gate asks; nil when none waits on you.
    public static func question(_ ticket: MachineTicket, _ detail: TicketDetail? = nil) -> String? {
        if ["awaiting_ship", "reviewing_memory"].contains(ticket.state), !ticket.waitingOnYou { return nil }
        let asked = ticket.card.requested ?? detail?.open?.requested ?? [:]
        switch ticket.state {
        case "awaiting_approval": return plan(asked)
        case "awaiting_test_check": return "Approve the tests?"
        case "awaiting_design":
            let counts = ["blocker", "should_fix", "nit"].compactMap { asked["design"]?["parity"]?["counts"]?[$0]?.int }.reduce(0, +)
            return counts > 0 ? "Sign off the design? · \(counts) open" : "Sign off the design?"
        case "awaiting_setup":
            switch asked["kind"]?.string {
            case "dedup": return "Is this a duplicate?"
            case "context": return "Give the ticket what it misses"
            default: return "Approve the setup?"
            }
        case "awaiting_answers":
            let n = QuestionPage.questions(asked).count
            return n > 0 ? "Answer \(n) question\(n == 1 ? "" : "s")" : "Answer the questions"
        case "awaiting_ship" where postsReview(ticket): return "Post this review?"
        case "awaiting_ship" where ticket.route == "review": return "Post the verdict?"
        case "awaiting_ship" where asked["gate"]?.string == "ship_approval": return asked["risk"]?.string == "high" ? "Approve the release? · high risk" : "Approve the release?"
        case "awaiting_ship": return "Ship this pull request?"
        case "reviewing_memory": return "Apply the memory rules?"
        default: return nil
        }
    }

    private static func plan(_ asked: WireValue) -> String {
        switch asked["outcome"]?.string {
        case "archive": return "Archive this ticket?"
        case "conversation": return "Post the reply and close the ticket?"
        case "split_failed": return "The split failed: keep it whole, send back or reject?"
        case "split":
            let n = asked["split"]?["children"]?.list.count ?? 0
            let what = asked["split"]?["via"]?.string == "tickets" ? "ticket" : "card"
            return "Approve the split (\(n) \(what)\(n == 1 ? "" : "s"))?"
        default: break
        }
        let page = PlanApprovers(asked)
        return page.needed > 1 ? "Approve the plan? · \(page.names.count + 1) of \(page.needed) approvers" : "Approve the plan?"
    }

    /// An escalation's reason: the machine's code never reaches the screen.
    public static func escalation(_ reason: String) -> String {
        switch reason {
        case "plan_wrong": "the plan is wrong"
        case "env_broken": "the environment is broken"
        case "flaky_tests": "the tests are flaky"
        case "too_complex": "too complex for this engine"
        case "undeclared_scope": "it changed files outside its scope"
        case "head_moved": "the branch moved under it"
        case "design_budget": "the design budget is spent"
        case "budget", "over_budget": "its budget is spent"
        case "merge_conflict": "the work doesn't merge"
        case "other": "it needs a person"
        default: reason.replacingOccurrences(of: "_", with: " ")
        }
    }

    /// The reasons a person may correct an escalation to.
    public static let correctable = ["plan_wrong", "env_broken", "flaky_tests", "too_complex", "undeclared_scope", "other"]

    /// A ship checklist's item as a person reads it.
    public static func checklist(_ id: String) -> String {
        let words = id.replacingOccurrences(of: "_", with: " ")
        if ["ci", "pr"].contains(words) { return words.uppercased() }
        return words.prefix(1).uppercased() + words.dropFirst()
    }

    /// A state as a person reads it.
    public static func state(_ state: String) -> String {
        switch state {
        case "draft": "not started"
        case "setup": "reading the repository"
        case "triage": "triaging"
        case "test_design": "designing the tests"
        case "implementing": "building"
        case "verifying": "verifying"
        case "e2e": "running it in a browser"
        case "delivering": "opening the pull request"
        case "ci_watch": "watching the checks"
        case "evidence": "collecting evidence"
        case "shipping": "shipping"
        case "pr_watch": "watching the pull request"
        case "reviewing": "reviewing"
        case "addressing": "addressing the threads"
        case "in_session": "in a session"
        case "escalated": "stopped"
        case "paused_rate_limit": "paused for the usage window"
        case "closed": "closed"
        case "archived": "archived"
        default: state.replacingOccurrences(of: "_", with: " ")
        }
    }
}

/// Who a plan needs, and who said yes.
public struct PlanApprovers: Equatable, Sendable {
    public let needed: Int
    public let names: [String]
    /// The rule in the gate's words.
    public let rule: String?

    public init(_ asked: WireValue) {
        needed = asked["approvalRule"]?["needed"]?.int ?? (asked["risk"]?["level"]?.string == "high" ? 2 : 1)
        names = asked["approvers"]?.strings ?? []
        rule = asked["approvalRule"]?["text"]?.text
    }
}
