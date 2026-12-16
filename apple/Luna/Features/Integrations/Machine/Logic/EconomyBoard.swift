#if !APPSTORE
import Foundation
import LunaMachine

/// Pure: what the Economy's charts and cards draw, and what each of its parts is for (the ⓘ's words, from luna-tui's
/// architecture, "Token economy").
enum EconomyBoard {
    // MARK: What each part is for

    static let factsInfo = "A fact is one line about how this repository works, learned from its own runs, such as a command spelling that works here. A candidate becomes active after 3 runs confirm it, and the next runs get the active facts in their prompt. A contradiction costs 5 points, and a fact retires below zero. Drop a wrong fact with d."
    static let toolsInfo = "The Harness counts the tools a pack loads in this repository and never uses: web, agent and the optional Luna tools. After 10 runs on 2 cards, or 5 cards, with no use, it proposes to leave the tool out. Approve (a) to mask it from the pack's next runs. Restore (r) keeps it for good. One use protects a tool for good."
    static let guardInfo = "The loop guard watches each run for a loop on one failure. When a stretch of calls looks stuck, a judge decides. The first stuck verdict sends the run one redirect note. The next one stops the run, and the ticket escalates. The guard acts only once its pack has an envelope."
    static let envelopeInfo = "A pack's envelope is the 90th percentile of the tool calls in its passing runs in this repository, times 1.25. The loop guard needs it before it acts: until 5 runs passed, it only records."
    static let costInfo = "Effective tokens price each kind of token as it is billed: fresh input 1, cache reads 0.1, cache writes 1.25 or 2, output 5. Stages are the work. Overhead is the economy's own runs: the loop judge, the redirect writer and the fact proposer."
    static let boreOutInfo = "How often each fact held in a run that used what it is about (confirmed), and how often a run showed it wrong (contradicted). The facts that runs tested most come first."

    // MARK: Pills

    /// Facts by state, the tools left out and proposed, and what the loop guard did: one pill each that isn't zero.
    static func pills(_ e: Economy) -> [FloorCharts.Pill] {
        let states = Dictionary(grouping: e.facts, by: \.state).mapValues(\.count)
        let facts = ["active", "candidate", "promoted", "retired", "dropped"].compactMap { state in
            states[state].map { FloorCharts.Pill(label: "\(state) facts", value: "\($0)") }
        }
        let masked = e.tools.values.reduce(0) { $0 + $1.mask.count }, proposed = e.tools.values.reduce(0) { $0 + $1.proposal.count }
        let actions = Dictionary(grouping: e.guardEvents) { $0.action.lowercased() }.mapValues(\.count)
        return facts + [
            masked > 0 ? FloorCharts.Pill(label: "tools left out", value: "\(masked)") : nil,
            proposed > 0 ? FloorCharts.Pill(label: "tools proposed", value: "\(proposed)", waits: true) : nil,
            actions["redirect"].map { FloorCharts.Pill(label: "redirects", value: "\($0)") },
            actions["stop"].map { FloorCharts.Pill(label: "runs stopped", value: "\($0)") },
        ].compactMap { $0 }
    }

    // MARK: How facts bore out

    struct FactBar: Identifiable, Equatable {
        let id: String
        let text: String
        let state: String
        let confirmed, contradicted: Int
    }

    /// The facts runs tested most, at most `limit`; a fact no run tested has nothing to show.
    static func boreOut(_ e: Economy, limit: Int = 8) -> [FactBar] {
        e.facts.filter { $0.confirmations + $0.contradictions > 0 }
            .sorted { ($1.confirmations + $1.contradictions, $0.text) < ($0.confirmations + $0.contradictions, $1.text) }
            .prefix(limit)
            .map { FactBar(id: $0.id, text: OpsText.line($0.text, max: 90), state: $0.state, confirmed: $0.confirmations, contradicted: $0.contradictions) }
    }

    // MARK: The loop guard

    /// What the guard can do, from the least to the most.
    static let actions = ["gate", "judge", "redirect", "stop"]

    struct GuardMark: Identifiable, Equatable {
        let id: String
        let action: String
        let date: Date
        let pack: String
        let calls: Int
        let cause: String?
    }

    /// Each dated event as a mark on its action's lane.
    static func guardMarks(_ e: Economy) -> [GuardMark] {
        e.guardEvents.enumerated().compactMap { i, g in
            MachineTime.date(g.at).map { GuardMark(id: "\(g.runId)#\(i)", action: g.action.lowercased(), date: $0, pack: FloorCharts.stageName(g.pack), calls: g.calls, cause: g.cause ?? g.failure) }
        }
    }

    // MARK: Envelopes

    struct EnvelopeBar: Identifiable, Equatable {
        let pack: String
        let label: String
        /// The envelope in calls; nil while it learns.
        let calls: Double?
        let samples: Int
        var id: String { pack }
        /// Passing runs so far, of the ones it needs.
        func learned(of needed: Int) -> Double { needed > 0 ? min(1, Double(samples) / Double(needed)) : 1 }
    }

    /// Each pack's envelope; the learned ones first, the biggest first.
    static func envelopes(_ e: Economy) -> [EnvelopeBar] {
        e.envelopes.map { EnvelopeBar(pack: $0.key, label: FloorCharts.stageName($0.key), calls: $0.value.envelope, samples: $0.value.samples) }
            .sorted { ($0.calls == nil ? 1 : 0, -($0.calls ?? 0), $0.pack) < ($1.calls == nil ? 1 : 0, -($1.calls ?? 0), $1.pack) }
    }

    /// The runs a pack needs before its envelope is set: the Harness's default.
    static let envelopeMinSamples = 5

    // MARK: Tools

    struct PackTools: Identifiable, Equatable {
        let pack: String
        let label: String
        let masked: [String]
        let proposed: [Economy.Tools.Proposal]
        var id: String { pack }
    }

    /// Each pack with a tool left out or proposed, the ones waiting on you first.
    static func tools(_ e: Economy) -> [PackTools] {
        e.tools.compactMap { pack, t in
            t.mask.isEmpty && t.proposal.isEmpty ? nil : PackTools(pack: pack, label: FloorCharts.stageName(pack), masked: t.mask.map { OpsText.line($0) }, proposed: t.proposal)
        }
        .sorted { ($0.proposed.isEmpty ? 1 : 0, $0.pack) < ($1.proposed.isEmpty ? 1 : 0, $1.pack) }
    }
}
#endif
