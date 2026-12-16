import Foundation

/// What a prompt was opened on, as it was then: what is sent, and what its
/// `stillValid` is asked about. A surface with a target of its own declares
/// one; these are the ones several share. Each carries the stamp the machine
/// refuses a stale decision by (a ticket's seq, a gate's id, a pull request's
/// head), so what is answered is what was read.
protocol KeyTarget: Hashable, Sendable {
    /// As a person reads it: "LUNA-14", in the words that say it moved on.
    var name: String { get }
    /// Several of them: "tickets", "pull requests".
    static var many: String { get }
}

extension KeyTarget {
    static func named(_ targets: [Self]) -> String {
        targets.count == 1 ? targets[0].name : "\(targets.count) \(many)"
    }
}

struct TicketTarget: KeyTarget {
    let id: String
    let name: String
    let seq: Int
    static let many = "tickets"
}

/// A decision on a ticket's gate: approve, send back, reject.
struct GateTarget: KeyTarget {
    let ticket: TicketTarget
    let gate: String
    let kind: String
    var name: String { ticket.name }
    static let many = "tickets"
}

/// A stage running on a ticket: abort.
struct RunTarget: KeyTarget {
    let ticket: TicketTarget
    let run: String
    let stage: String
    var name: String { ticket.name }
    static let many = "runs"
}

struct EscalationTarget: KeyTarget {
    let ticket: TicketTarget
    let escalation: String
    var name: String { ticket.name }
    static let many = "escalations"
}

struct PullTarget: KeyTarget {
    let repo: String
    let number: Int
    /// The head it was read at: a push since then is another merge.
    let head: String
    var name: String { "\(repo) #\(number)" }
    static let many = "pull requests"
}
