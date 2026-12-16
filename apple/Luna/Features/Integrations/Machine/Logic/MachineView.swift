import Foundation

/// What the window's Machine mode shows, in the sidebar's order.
enum MachineView: String, CaseIterable, Identifiable, Sendable {
    case floor, running, backlog, tickets, compliance, economy, repos, design

    var id: String { rawValue }

    var title: String {
        switch self {
        case .floor: "Floor"
        case .running: "Running"
        case .backlog: "Backlog"
        case .tickets: "Tickets"
        case .compliance: "Compliance"
        case .economy: "Economy"
        case .repos: "Repositories"
        case .design: "Design report"
        }
    }

    var symbol: String {
        switch self {
        case .floor: "gauge.with.dots.needle.50percent"
        case .running: "play.circle"
        case .backlog: "tray.full"
        case .tickets: "ticket"
        case .compliance: "checkmark.seal"
        case .economy: "leaf"
        case .repos: "folder"
        case .design: "paintbrush.pointed"
        }
    }

    /// What the search looks for; nil where there is nothing to find.
    var find: String? {
        switch self {
        case .running: "Find a running ticket"
        case .backlog: "Find an item"
        case .tickets: "Find a ticket"
        case .compliance: "Find a draft"
        case .economy: "Find a fact or a tool"
        case .repos: "Find a repository"
        case .floor, .design: nil
        }
    }

    /// Its keys' scope, and the `:` command that opens it.
    var scope: KeyScope {
        switch self {
        case .floor: .floor
        case .running: .running
        case .backlog: .backlog
        case .tickets: .tickets
        case .compliance: .compliance
        case .economy: .economy
        case .repos: .repos
        case .design: .design
        }
    }

    /// The view before or after it, round the ends.
    func step(_ by: Int) -> MachineView {
        let all = Self.allCases
        return all[(all.firstIndex(of: self)! + by + all.count) % all.count]
    }
}
