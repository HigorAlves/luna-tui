#if !APPSTORE
import Foundation
import LunaMachine

/// Pure: what the Running view draws of the tickets a stage runs on now.
enum RunningBoard {
    /// Where Build is: the plan's slices committed, of its steps, and the slice it is on.
    struct Phase: Equatable {
        let n, of: Int
        let name: String
    }

    /// What a Ship watch waits for.
    struct Wait: Equatable {
        let ready: Bool
        let why: String
    }

    struct Row: Identifiable, Equatable {
        let id: String
        let key: String?
        let title: String
        let project: String?
        let column: MachineColumn
        /// When the running stage started; nil from a Harness that doesn't say.
        let since: Date?
        let activity: String?
        let activityAt: Date?
        let phase: Phase?
        let spentUsd: Double?
        let ceilingUsd: Double?
        let wait: Wait?
    }

    static func row(_ t: MachineTicket) -> Row {
        Row(id: t.id, key: t.identifier, title: OpsText.line(t.title), project: t.projectRef?.name, column: t.column,
            since: t.runningSince.flatMap(MachineTime.date), activity: t.activity?.label, activityAt: t.activity.flatMap { MachineTime.date($0.at) },
            phase: t.buildPhase.map { Phase(n: $0.n, of: $0.of, name: $0.name) }, spentUsd: t.spentUsd, ceilingUsd: t.ceilingUsd,
            wait: t.shipWait.map { Wait(ready: $0.ready, why: $0.why) })
    }

    /// The longest running first; one without a start after, by title.
    static func ordered(_ rows: [Row], matching query: String) -> [Row] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return rows
            .filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) || $0.key?.localizedCaseInsensitiveContains(q) == true }
            .sorted { a, b in
                switch (a.since, b.since) {
                case let (x?, y?): (x, a.title) < (y, b.title)
                case (.some, nil): true
                case (nil, .some): false
                case (nil, nil): (a.title, a.id) < (b.title, b.id)
                }
            }
    }

    // MARK: The timeline

    struct Bar: Identifiable, Equatable {
        let id: String
        let label: String
        let start: Date
        let end: Date
        let stage: String
    }

    /// One bar a ticket, from its stage's start to now; a ticket without a start can't be placed.
    static func bars(_ rows: [Row], now: Date) -> [Bar] {
        rows.compactMap { row in
            row.since.map { Bar(id: row.id, label: row.key ?? row.title, start: min($0, now), end: now, stage: row.column.rawValue) }
        }
    }

    // MARK: Steps

    /// The stages a running ticket goes through, as the board names them.
    static let steps: [MachineColumn] = [.plan, .build, .verify, .evidence, .ship]

    static func step(_ column: MachineColumn) -> Int? { steps.firstIndex(of: column) }

    // MARK: Words

    /// What it spent, as a share of its ceiling; nil without one.
    static func spend(_ row: Row) -> Double? {
        guard let ceiling = row.ceilingUsd, ceiling > 0 else { return nil }
        return min(1, max(0, (row.spentUsd ?? 0) / ceiling))
    }

    /// "12 m"; nil without a start.
    static func elapsed(_ since: Date?, now: Date) -> String? {
        since.map { OpsNumbers.duration(max(0, now.timeIntervalSince($0)) * 1000) }
    }
}
#endif
