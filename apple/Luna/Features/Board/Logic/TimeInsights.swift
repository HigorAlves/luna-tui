import Foundation

/// Where the time went, from the board: finished tasks in a range, their
/// estimates against their actual time by label, how old Intake is, and the
/// CSV a user can take away. Pure, so the Usage card is tested without it.
struct TimeInsights: Equatable, Sendable {
    struct LabelTime: Equatable, Sendable, Identifiable {
        var id: String { label }
        let label: String
        let estimated: Int
        let actual: Int
    }

    let done: [BoardTask]
    let byLabel: [LabelTime]
    /// Actual over estimated, for tasks with both: 1.19 = 19 % over.
    let accuracy: Double?
    let intakeAverageDays: Double?
    let intakeOldest: BoardTask?
    let planned: Int
    let rolled: Int

    init(board: Board, today: String, days: Int, now: Date = Date(), calendar: Calendar = .current) {
        let from = BoardLogic.day(today, plus: -(max(1, days) - 1), calendar: calendar)
        done = board.tasks.filter { t in
            guard let c = t.completedAt else { return false }
            let d = BoardLogic.dayKey(c, calendar: calendar)
            return d >= from && d <= today
        }.sorted { ($0.completedAt ?? .distantPast) > ($1.completedAt ?? .distantPast) }
        var sums: [String: (Int, Int)] = [:]
        for t in done {
            let key = t.labels.first ?? "No label"
            sums[key, default: (0, 0)].0 += t.estimateMinutes ?? 0
            sums[key, default: (0, 0)].1 += t.actualSeconds / 60
        }
        byLabel = sums.map { LabelTime(label: $0.key, estimated: $0.value.0, actual: $0.value.1) }
            .filter { $0.estimated + $0.actual > 0 }
            .sorted { ($0.actual, $0.label) > ($1.actual, $1.label) }
        let both = done.filter { ($0.estimateMinutes ?? 0) > 0 && $0.actualSeconds > 0 }
        let est = both.reduce(0) { $0 + ($1.estimateMinutes ?? 0) }, act = both.reduce(0) { $0 + $1.actualSeconds / 60 }
        accuracy = est > 0 ? Double(act) / Double(est) : nil
        let intake = board.tasks.filter { !$0.isDone && BoardLogic.stage(of: $0) == .intake }
        let ages = intake.map { now.timeIntervalSince($0.createdAt) / 86400 }
        intakeAverageDays = ages.isEmpty ? nil : ages.reduce(0, +) / Double(ages.count)
        intakeOldest = intake.min { $0.createdAt < $1.createdAt }
        let inRange = board.tasks.filter { t in t.day.map { $0 >= from && $0 <= today } ?? false }
        planned = inRange.count
        rolled = inRange.filter { $0.rolledCount > 0 }.count
    }

    /// "Estimates ran 19 % short", "Estimates were right", or nil.
    var accuracyLine: String? {
        guard let a = accuracy else { return nil }
        let p = Int(((a - 1) * 100).rounded())
        if abs(p) < 5 { return "Your estimates were about right" }
        return p > 0 ? "Work ran \(p)% over its estimates" : "Work took \(-p)% less than estimated"
    }

    /// title, project, labels, day, estimate, actual, completed — one row per finished task.
    func csv(board: Board) -> String {
        func field(_ s: String) -> String { s.contains(where: { $0 == "," || $0 == "\"" || $0 == "\n" }) ? "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : s }
        let f = ISO8601DateFormatter()
        var rows = ["title,project,labels,day,estimate_minutes,actual_minutes,completed"]
        for t in done {
            rows.append([field(t.title), field(board.project(t.projectId)?.name ?? ""), field(t.labels.joined(separator: "; ")), t.day ?? "",
                         t.estimateMinutes.map(String.init) ?? "", String(t.actualSeconds / 60), t.completedAt.map(f.string(from:)) ?? ""]
                .joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }
}
