import Foundation

/// What a focus is on, and who may work beside it, pure
/// (docs/design/island/island-redesign.html, "Focus" · before).
enum FocusPick {
    /// Today's planned tickets, most pressing first: the ones planned for
    /// today before the rest, then due soonest, then priority, then the
    /// stage's own order. Done ones never.
    nonisolated static func tickets(board: Board, today: String) -> [BoardTask] {
        board.tasks.filter { !$0.isDone && BoardLogic.stage(of: $0) == .plan }
            .sorted { a, b in
                let ta = isToday(a, today: today), tb = isToday(b, today: today)
                if ta != tb { return ta }
                let da = a.dueAt ?? .distantFuture, db = b.dueAt ?? .distantFuture
                if da != db { return da < db }
                if a.effectivePriority.bars != b.effectivePriority.bars { return a.effectivePriority.bars > b.effectivePriority.bars }
                return (a.order, a.number) < (b.order, b.number)
            }
    }

    /// Planned for today, or carried onto it from an earlier day.
    nonisolated static func isToday(_ t: BoardTask, today: String) -> Bool {
        guard let d = t.day else { return false }
        return d <= today
    }

    /// The ticket a focus starts on: the one chosen while it is still a
    /// candidate, else the most pressing; nil when there is none.
    nonisolated static func ticket(chosen: UUID?, board: Board, today: String) -> BoardTask? {
        let list = tickets(board: board, today: today)
        if let chosen, let t = list.first(where: { $0.id == chosen }) { return t }
        return list.first
    }

    /// Tickets an agent could take beside you: approved, another than yours,
    /// one Start can run (`canStart`: a folder on this Mac, the direct build)
    /// and with no run going. Most pressing first.
    nonisolated static func pairs(board: Board, today: String, focus: UUID?,
                                  canStart: (BoardTask) -> Bool, running: (BoardTask) -> Bool) -> [BoardTask] {
        tickets(board: board, today: today).filter { $0.id != focus && canStart($0) && !running($0) }
    }

    /// The one paired: the chosen while it can still pair, else the first.
    nonisolated static func pair(chosen: UUID?, candidates: [BoardTask]) -> BoardTask? {
        if let chosen, let t = candidates.first(where: { $0.id == chosen }) { return t }
        return candidates.first
    }
}

/// The Focus tab's words, pure.
enum FocusWords {
    /// "1st", "2nd", "3rd", "4th", "11th".
    nonisolated static func ordinal(_ n: Int) -> String {
        let tens = n % 100
        if (11...13).contains(tens) { return "\(n)th" }
        switch n % 10 {
        case 1: return "\(n)st"
        case 2: return "\(n)nd"
        case 3: return "\(n)rd"
        default: return "\(n)th"
        }
    }

    /// Where the next focus sits in the cycle: "3rd of 4".
    nonisolated static func cycle(index: Int, of total: Int) -> String {
        "\(ordinal(index + 1)) of \(max(1, total))"
    }

    /// A length as the board writes it: "25 m", "1 h", "1 h 05 m".
    nonisolated static func length(seconds: TimeInterval) -> String {
        let m = Int((seconds / 60).rounded())
        if m < 60 { return "\(m) m" }
        let h = m / 60, r = m % 60
        return r == 0 ? "\(h) h" : String(format: "%d h %02d m", h, r)
    }

    /// The running card's line under the title: "1 of 3 subtasks · 1 h 05 m on it so far".
    nonisolated static func progress(_ task: BoardTask, plus seconds: TimeInterval) -> String {
        var parts: [String] = []
        if !task.checklist.isEmpty {
            parts.append("\(task.checklist.filter(\.done).count) of \(task.checklist.count) subtasks")
        }
        let total = TimeInterval(task.actualSeconds) + max(0, seconds)
        if total >= 60 { parts.append("\(length(seconds: total)) on it so far") }
        return parts.isEmpty ? "Just started" : parts.joined(separator: " · ")
    }

    /// "LUNA-47" when the ticket has a project, else nil.
    nonisolated static func key(_ task: BoardTask, board: Board) -> String? { board.displayId(of: task) }
}
