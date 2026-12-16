import Foundation
import LunaMachine

/// The Luna machine's items as the notch's queue takes them. Pure. A ticket's gate is never answered from the notch:
/// its card opens the ticket; a pull request keeps its agents; a Slack P0 is
/// a message like any other. The island's keys are what they are.
extension InboxQueue {
    /// An item with what Luna knows of what it is about.
    struct MachineCard: Equatable {
        var item: MachineInbox.Item
        var ticket: Ticket? = nil
        /// The ticket's state, as the machine names it.
        var state: String? = nil
        var pr: GitHubPullRequest? = nil
    }

    nonisolated static func machineEntry(_ card: MachineCard, git: Bool, ready: Set<String>) -> Entry {
        let item = card.item
        var e = Entry(id: "machine-\(item.key)", kind: machineKind(item, state: card.state, pr: card.pr), since: item.since ?? .distantPast, ticket: card.ticket, pr: card.pr, git: git)
        e.agentReady = git && card.pr.map { ready.contains($0.id) } ?? false
        e.machine = item
        return e
    }

    nonisolated static func machineKind(_ item: MachineInbox.Item, state: String?, pr: GitHubPullRequest?) -> Kind {
        switch item.kind {
        case .ticket:
            switch item.split {
            case .approve: return state == "awaiting_ship" ? .ship : .plan
            case .failed: return .failed
            case .stale: return .stale
            default: return .waiting
            }
        case .pr:
            switch pr?.machine?.split ?? split(saying: item.why) {
            case .reviewRequested: return .review
            case .ciFailed: return .checks
            default: return .pull
            }
        case .slack: return .message
        case .ticketDraft, .complianceDraft, .base, .budget, .jira, .mcp, .unknown: return .machine
        }
    }

    /// A pull request Luna didn't read, by the machine's words for it.
    private nonisolated static func split(saying why: String) -> GitSplit? {
        switch why {
        case "Review requested": .reviewRequested
        case "CI failed": .ciFailed
        default: nil
        }
    }

    /// "SETUP", "DESIGN", "DRAFT": the machine's gates have names of their own.
    nonisolated static func machineLabel(_ item: MachineInbox.Item, _ kind: Kind) -> String {
        let word = switch item.kind {
        case .ticketDraft, .complianceDraft: "DRAFT"
        case .base: "BASE IMAGE"
        case .budget: "BUDGET"
        case .jira: "JIRA"
        case .mcp: "SIGN IN"
        case .ticket where kind == .plan: "APPROVE"
        case .ticket where kind == .waiting: "YOUR ANSWER"
        case .ticket, .pr, .slack, .unknown: kind.label
        }
        return item.overdue ? word + " · OVERDUE" : word
    }

    /// "LUNA-48 · luna-notch · 3 h", "acme/app#7 · 3 h".
    nonisolated static func machineMeta(_ e: Entry, now: Date) -> String {
        [e.ticket?.display, e.ticket?.project, e.machine?.priority.flatMap(InboxSay.priority)?.label, e.since == .distantPast ? nil : age(e.since, now: now)]
            .compactMap { $0?.isEmpty == false ? $0 : nil }.joined(separator: " · ")
    }

    nonisolated static func machineButtons(_ e: Entry, _ item: MachineInbox.Item) -> [Button] {
        var out: [Button] = []
        if e.agentReady, e.kind == .review || e.kind == .checks {
            out.append(Button(action: e.kind == .review ? .reviewWithAgent : .fixWithAgent, title: e.kind == .review ? "Review it (agent)" : "Fix it (agent)", style: .primary, key: "↩"))
        }
        let first = out.isEmpty
        out.append(Button(action: .openMachine, title: openTitle(e, item), style: first ? .primary : .secondary, key: first ? "↩" : nil, opensWindow: item.kind != .pr || e.git))
        out.append(Button(action: .snooze, title: "Snooze 1 h", key: "S"))
        return out
    }

    private nonisolated static func openTitle(_ e: Entry, _ item: MachineInbox.Item) -> String {
        switch item.kind {
        case .pr: e.git ? "Open in Git" : "Open on GitHub"
        case .ticket, .budget, .jira: "Open ticket"
        case .ticketDraft, .complianceDraft: "Open the draft"
        case .base: "Open Repos"
        case .mcp: "Open Settings"
        case .slack, .unknown: "Open"
        }
    }

    /// What the card says under its title: what it waits for, and why its first action is off.
    nonisolated static func machineNotes(_ item: MachineInbox.Item) -> [String] {
        var out = item.why.isEmpty ? [] : [item.why]
        if let off = machineOff(item) { out.append(off) }
        return out
    }

    /// The machine's reason against what the item asks of you first.
    nonisolated static func machineOff(_ item: MachineInbox.Item) -> String? {
        let first = item.action("approve") ?? item.action("answer")
        guard item.split == .approve || item.split == .machine, let first, !first.allowed else { return nil }
        return first.reason
    }
}
