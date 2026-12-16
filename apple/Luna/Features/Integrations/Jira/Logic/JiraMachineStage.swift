import Foundation

/// The machine's task states as the mapping says them, and which of them each
/// of Luna's stages stands for.
enum JiraMachineStage {
    struct Cell: Identifiable, Equatable, Sendable {
        /// The machine's state: "awaiting_approval".
        let state: String
        let name: String
        var id: String { state }
    }

    /// The study's grid, two columns read down, in the machine's columns.
    static let grid: [(Cell, Cell)] = [
        (Cell(state: "triage", name: "Triage"), Cell(state: "verifying", name: "Verify")),
        (Cell(state: "awaiting_approval", name: "Plan"), Cell(state: "evidence", name: "Evidence")),
        (Cell(state: "implementing", name: "Build"), Cell(state: "awaiting_ship", name: "Ship")),
        (Cell(state: "in_session", name: "In a session"), Cell(state: "closed", name: "Done")),
        (Cell(state: "awaiting_answers", name: "Waiting on you"), Cell(state: "escalated", name: "Stopped")),
    ]

    static let known: [Cell] = grid.flatMap { [$0.0, $0.1] }

    /// A state no cell has, in its own words: "ci_watch" is "Ci watch".
    static func name(_ state: String) -> String {
        known.first { $0.state == state }?.name ?? state.replacingOccurrences(of: "_", with: " ").sentence
    }

    /// A stage of Luna's in the machine's words: Plan, not Approved.
    static func name(of stage: JiraStage) -> String { state(stage).map(name) ?? stage.name }

    static func state(_ stage: JiraStage) -> String? {
        switch stage {
        case .intake: nil
        case .triage: "triage"
        case .approved: "awaiting_approval"
        case .build: "implementing"
        case .verify: "verifying"
        case .evidence: "evidence"
        case .ship: "awaiting_ship"
        case .done: "closed"
        case .waiting: "awaiting_answers"
        case .blocked: "escalated"
        }
    }
}
