#if !APPSTORE
import Foundation
import LunaMachine

/// Pure: what the Floor's scoreboard draws: time to a pull request by size against its target, each stage's pass
/// rate, where the time is lost and why, and the helper calls. Minutes are what the Harness sent, read as a person says them.
enum FloorScoreboard {
    /// The share of a stage's runs that should pass.
    static let passTarget = 0.7

    // MARK: Words

    /// "28 min", "1 h 59 min", "7 h 55 min"; "–" when there is none.
    static func minutes(_ value: Double?) -> String {
        guard let value, value.isFinite, value >= 0 else { return OpsNumbers.none }
        let whole = Int(value.rounded()), h = whole / 60, m = whole % 60
        return h == 0 ? "\(m) min" : m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    /// Time spent: "19.2 h" from an hour on, else "45 min".
    static func spent(_ value: Double) -> String {
        guard value >= 60 else { return minutes(value) }
        let text = String(format: "%.1f", value / 60)
        return (text.hasSuffix(".0") ? String(text.dropLast(2)) : text) + " h"
    }

    /// The Floor's own name for a machine state.
    static func stageLabel(_ state: String) -> String { FloorCharts.stageName(state) }

    static func causeLabel(_ cause: String) -> String {
        switch cause {
        case "sweep": "Regression sweep"
        case "scope": "Scope check"
        case "uncommitted": "Files left uncommitted"
        case "check_command": "A check failed"
        case "git": "Git"
        case "max_turns": "Ran out of turns"
        case "schema": "Answer off the schema"
        case "model_call": "The model call failed"
        case "review_findings": "The review found problems"
        case "aborted": "Stopped by a restart"
        case "escalated": "Sent to a person"
        case "other": "Other"
        default: OpsText.words(cause)
        }
    }

    private static func plural(_ n: Int, _ noun: String) -> String { OpsText.count(n, noun) }

    // MARK: Time to a pull request

    enum TargetState: Equatable {
        case met, over
        /// The size has no target, or no time to hold against it.
        case noTarget
    }

    /// The size's median machine time against its target: the number the tile shows is the one judged.
    static func state(median: Double?, target: Double?) -> TargetState {
        guard let median, let target else { return .noTarget }
        return median <= target ? .met : .over
    }

    struct SizeTile: Identifiable, Equatable {
        let size: String
        let value: String
        let detail: String
        let state: TargetState
        /// The state in words, so colour never carries it alone.
        let stateWord: String?
        /// What VoiceOver reads.
        let label: String
        var id: String { size }
    }

    private static let sizeOrder = ["XS", "S", "M", "L", "XL"]

    /// One tile for each size that has tasks: the known sizes in order, an unknown one by name, the tasks with no size last.
    static func sizeTiles(_ board: OpsScoreboard) -> [SizeTile] {
        board.timeToPr.bySize.filter { $0.tasks > 0 }
            .sorted { a, b in
                func key(_ s: String?) -> (Int, String) { s.map { (sizeOrder.firstIndex(of: $0) ?? sizeOrder.count, $0) } ?? (.max, "") }
                return key(a.size) < key(b.size)
            }
            .map { s in
                let state = state(median: s.machineMinutes.median, target: s.targetMinutes)
                let word: String? = switch state { case .met: "Within target"; case .over: "Over target"; case .noTarget: nil }
                let tickets = plural(s.tasks, "ticket")
                let target = s.targetMinutes.map { "target \(minutes($0))" } ?? "no target"
                let met = s.targetMinutes != nil ? s.metTarget.map { "\($0) of \(s.tasks) met" } : nil
                let median = s.machineMinutes.median.map { "median \(minutes($0)) of machine time" } ?? "no median yet"
                let said = s.targetMinutes != nil ? s.metTarget.map { "\($0) of \(plural(s.tasks, "ticket")) met it" } : nil
                let name = s.size ?? "No size"
                return SizeTile(
                    size: name, value: minutes(s.machineMinutes.median),
                    detail: [target, met ?? (s.targetMinutes == nil ? tickets : nil)].compactMap { $0 }.joined(separator: " · "),
                    state: state, stateWord: word,
                    label: (s.size.map { "Size \($0): " } ?? "No size: ") + ([median, target, said ?? (s.targetMinutes == nil ? tickets : nil)].compactMap { $0 }.joined(separator: ", ")) + "." + (word.map { " \($0)." } ?? ""))
            }
    }

    /// The tickets that have no pull request yet; nil when none.
    static func openLine(_ open: Int) -> String? {
        open > 0 ? "\(open) \(open == 1 ? "ticket has" : "tickets have") no pull request yet" : nil
    }

    // MARK: Pass rate

    enum Band: Equatable {
        case reached, short
        /// Nothing passed, failed or stopped.
        case unknown
    }

    static func band(_ rate: Double?) -> Band {
        guard let rate, rate.isFinite else { return .unknown }
        return Int((rate * 100).rounded()) >= Int(passTarget * 100) ? .reached : .short
    }

    struct StageRow: Identifiable, Equatable {
        let stage: String
        let label: String
        let runs: Int
        let rate: Double?
        let rateText: String
        let band: Band
        /// Median runs for each ticket.
        let runsPerTask: String
        /// Time in runs that did not pass.
        let lost: String
        let sentence: String
        var id: String { stage }
    }

    /// Each stage, the most time lost in runs that did not pass first.
    static func stageRows(_ board: OpsScoreboard) -> [StageRow] {
        board.passRate.sorted { ($1.notPassedMinutes, $1.runs, $0.stage) < ($0.notPassedMinutes, $0.runs, $1.stage) }
            .map { s in
                let label = stageLabel(s.stage), band = band(s.passRate), lost = spent(s.notPassedMinutes)
                let verdict: String = switch band {
                case .reached: "\(OpsNumbers.percent(s.passRate)) of \(plural(s.runs, "run")) passed, at or above the \(OpsNumbers.percent(passTarget)) target"
                case .short: "\(OpsNumbers.percent(s.passRate)) of \(plural(s.runs, "run")) passed, below the \(OpsNumbers.percent(passTarget)) target"
                case .unknown: "no run passed, failed or stopped yet"
                }
                let median = s.medianRunsPerTask.map { "Median \(OpsNumbers.count($0)) \($0 == 1 ? "run" : "runs") a ticket. " } ?? ""
                return StageRow(stage: s.stage, label: label, runs: s.runs, rate: s.passRate, rateText: OpsNumbers.percent(s.passRate), band: band,
                                runsPerTask: OpsNumbers.count(s.medianRunsPerTask), lost: lost,
                                sentence: "\(label): \(verdict). \(median)\(lost) in runs that did not pass.")
            }
    }

    // MARK: Where the time is lost

    struct CauseRow: Identifiable, Equatable {
        let cause: String
        let label: String
        let count: Int
        let minutes: String
        /// Of the stage's lost time, 0...1.
        let share: Double
        let sentence: String
        var id: String { cause }
    }

    struct LostStage: Identifiable, Equatable {
        let stage: String
        let label: String
        let lost: String
        let causes: [CauseRow]
        /// The causes left out, as "2 more causes · 13 min".
        let more: String?
        var id: String { stage }
    }

    /// The stages that lost the most time and name a cause, each with its causes by minutes lost.
    static func lostStages(_ board: OpsScoreboard, stages: Int = 3, causes limit: Int = 5) -> [LostStage] {
        stageRows(board).compactMap { row -> LostStage? in
            guard let stage = board.passRate.first(where: { $0.stage == row.stage }), stage.notPassedMinutes > 0,
                  let causes = board.failures.first(where: { $0.stage == row.stage })?.causes, !causes.isEmpty else { return nil }
            let ranked = causes.sorted { ($1.minutes, $1.count, $0.cause) < ($0.minutes, $0.count, $1.cause) }
            let total = ranked.reduce(0) { $0 + $1.minutes }
            let shown = ranked.prefix(limit).map { c in
                let share = total > 0 ? c.minutes / total : 0
                return CauseRow(cause: c.cause, label: causeLabel(c.cause), count: c.count, minutes: minutes(c.minutes), share: share,
                                sentence: "\(causeLabel(c.cause)): \(plural(c.count, "run")), \(minutes(c.minutes)) lost, \(OpsNumbers.percent(share)) of \(row.label)'s lost time.")
            }
            let rest = ranked.dropFirst(limit)
            let more = rest.isEmpty ? nil : "\(rest.count) more \(rest.count == 1 ? "cause" : "causes") · \(minutes(rest.reduce(0) { $0 + $1.minutes }))"
            return LostStage(stage: row.stage, label: row.label, lost: row.lost, causes: Array(shown), more: more)
        }
        .prefix(stages).map { $0 }
    }

    // MARK: Helpers

    struct HelperRow: Identifiable, Equatable {
        let label: String
        let calls, failed, cost: String
        let sentence: String
        var id: String { label }
    }

    /// The helper calls of each stage family, the most costly first; none when the Harness names none.
    static func helperRows(_ board: OpsScoreboard) -> [HelperRow] {
        board.helpers.sorted { ($1.costUsd, $0.client ?? "") < ($0.costUsd, $1.client ?? "") }.map { h in
            let label = h.client.map(stageLabel) ?? "Other", calls = plural(h.calls, "call"), cost = OpsNumbers.dollars(h.costUsd)
            return HelperRow(label: label, calls: calls, failed: "\(h.failed) failed", cost: cost, sentence: "\(label): \(calls), \(h.failed) failed, \(cost).")
        }
    }

    // MARK: The section

    enum Showing: Equatable {
        /// The range wasn't read.
        case hidden
        /// An older Harness sends no scoreboard.
        case older
        /// No run in the range.
        case empty
        case board
    }

    static func showing(_ m: OpsMetrics?) -> Showing {
        guard let m else { return .hidden }
        guard let board = m.scoreboard else { return .older }
        return board.isEmpty ? .empty : .board
    }
}
#endif
