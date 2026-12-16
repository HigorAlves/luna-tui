import Foundation
import LunaMachine

/// One part of a ticket the Harness split (one part per repository, or one per piece), as the parent's page lists it.
struct TicketPart: Equatable, Identifiable {
    struct PR: Equatable {
        let number: Int
        let url: URL
    }

    let id: String
    /// The part's number: the machine's `splitPart`, else its place in the split.
    let n: Int
    /// The repository's last name ("app" for github.com/orchid/app); nil when this Mac doesn't hold the part.
    let repo: String?
    let title: String
    /// The board's words for where it is.
    let state: String
    let pr: PR?
    /// The numbers of the other parts it waits for.
    let waitsFor: [Int]
    /// Whether this Mac holds the part's ticket.
    let known: Bool

    var prLine: String { pr.map { "#\($0.number)" } ?? "No PR yet" }
    var waitsLine: String? { waitsFor.isEmpty ? nil : "Waits for part " + waitsFor.map(String.init).joined(separator: ", ") }

    /// Opens the part's ticket (nothing when this Mac doesn't hold it).
    var reference: TicketReference { TicketReference(label: "Part \(n)", title: title, ticket: known ? id : nil) }
    /// Opens the part's pull request in the browser.
    var prReference: TicketReference? { pr.map { TicketReference(label: "Part \(n)", title: "#\($0.number)", url: $0.url) } }
}

/// The parts of a split ticket, pure: in part order, each with its repository, its state, its PR and what it waits for.
enum TicketParts {
    static func rows(_ parent: MachineTicket, tickets: [String: MachineTicket], prs: [String: TicketPart.PR]) -> [TicketPart] {
        let ids = parent.card.splitInto
        let numbers = Dictionary(ids.enumerated().map { i, id in (id, tickets[id]?.card.splitPart?.n ?? i + 1) }) { first, _ in first }
        return ids.map { id in
            let n = numbers[id] ?? 0
            guard let child = tickets[id] else {
                return TicketPart(id: id, n: n, repo: nil, title: "Not on this Mac", state: "Unknown", pr: prs[id], waitsFor: [], known: false)
            }
            let waits = (child.dependsOn + child.card.dependsOn).compactMap { numbers[$0] }
            return TicketPart(id: id, n: n, repo: repoName(child.repo), title: child.title, state: stateWord(child), pr: prs[id],
                              waitsFor: Array(Set(waits)).sorted(), known: true)
        }
        .sorted { $0.n < $1.n }
    }

    /// "app" for "github.com/orchid/app"; nil for none.
    static func repoName(_ repo: String?) -> String? {
        guard let last = repo?.split(separator: "/").last, !last.isEmpty else { return nil }
        return String(last)
    }

    /// The board's column, or Archived for an archived part.
    static func stateWord(_ ticket: MachineTicket) -> String {
        if ticket.state == "archived" { return "Archived" }
        return ticket.column == .unknown ? ticket.state.replacingOccurrences(of: "_", with: " ").capitalized : ticket.column.rawValue
    }
}
