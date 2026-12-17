import Foundation

/// The ticket a session runs for, as the session pins it under its header
/// (docs/notch/SESSION-ROADMAP.md §1), pure: its card, the recipe's phase from the
/// harness's reports, the criteria and subtasks as they are ticked, the
/// clocks that run (computed when drawn, never ticked), the run's budget,
/// and whether Looks right is offered. Nothing here acts: Looks right and
/// Raise budget are the board's own paths, from the user's click.
struct SessionTicket: Equatable, Sendable {
    struct Phase: Equatable, Sendable {
        var name: String
        /// 1-based, for "2 of 5".
        var number: Int
        var total: Int
    }

    struct Check: Equatable, Sendable {
        enum Kind: Equatable, Sendable { case criterion, subtask }
        var text: String
        var done: Bool
        var kind: Kind
    }

    var taskId: UUID
    var card: MentionCardModel
    var phase: Phase?
    var checks: [Check]
    var clocks: [BoardClocks.Clock]

    /// Criteria ticked, of those there are.
    var criteria: (done: Int, total: Int) {
        let c = checks.filter { $0.kind == .criterion }
        return (c.filter(\.done).count, c.count)
    }

    /// The run this session is; else the ticket's last.
    nonisolated static func run(of task: BoardTask, session: UUID) -> BoardRun? {
        task.runs.first { $0.id == session } ?? task.runs.last
    }

    nonisolated static func make(task: BoardTask, board: Board, session: UUID, now: Date) -> SessionTicket {
        let run = run(of: task, session: session)
        let phase: Phase? = run.flatMap { r in
            guard let name = r.phase, !name.isEmpty else { return nil }
            let total = max(r.totalPhases ?? 0, (r.phaseIndex ?? 0) + 1)
            return Phase(name: name, number: (r.phaseIndex ?? 0) + 1, total: total)
        }
        let checks = task.acceptance.map { Check(text: $0.text, done: $0.done, kind: .criterion) }
            + task.checklist.map { Check(text: $0.text, done: $0.done, kind: .subtask) }
        // The waiting clock only while it waits, the stage's, and the due date's; created → done is the board's.
        let clocks = BoardClocks.clocks(task, now: now).filter { c in
            switch c.kind {
            case .waiting: c.elapsed != nil
            case .stage, .due: true
            case .createdToDone: false
            }
        }
        return SessionTicket(taskId: task.id, card: MentionCardModel.ticket(task, board: board, now: now), phase: phase,
                             checks: checks, clocks: clocks)
    }
}
