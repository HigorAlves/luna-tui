import Foundation

/// What Start does with a ticket, decided before anything runs.
enum HarnessStartDecision: Equatable, Sendable {
    /// It runs on `choice`. `switched` is the ticket's line when that isn't
    /// the choice it wanted: "Switched to Codex: Claude Code reached its
    /// usage limit until 14:00".
    case run(HarnessChoice, switched: String?)
    /// Nothing runs, and the ticket says why. `offer` is a choice the user
    /// may press instead ("Run on Claude Code"): offered, never taken for them.
    case wait(String, offer: HarnessChoice?)
}

/// Start's choice of engine, pure: the one the ticket wants when it can
/// run, else the fallback the user set (`HarnessSettings.fallback`) when that
/// can, else nothing and why. A choice that rests, is at its usage limit, is
/// signed out or has no key never runs; Luna never moves a ticket to a
/// · API choice the user didn't set as its pick, the default or the fallback.
enum HarnessStart {
    /// Whether Start may try it: ready, or a subscription whose sign-in
    /// hasn't been asked yet (the CLI itself says when it is signed out).
    nonisolated static func runnable(_ choice: HarnessChoice, _ choices: HarnessChoices) -> Bool {
        let r = choices.readiness(choice)
        return r.isReady || (r == .checking && choice.payment == .subscription)
    }

    nonisolated static func decide(_ wanted: HarnessChoice, choices: HarnessChoices) -> HarnessStartDecision {
        if runnable(wanted, choices) { return .run(wanted, switched: nil) }
        let why = reason(wanted, choices.readiness(wanted), choices)
        if let f = choices.fallback, f != wanted, runnable(f, choices) {
            return .run(f, switched: "Switched to \(f.name): \(why)")
        }
        let tail: String
        if let f = choices.fallback, f != wanted {
            tail = ". Its fallback, \(f.name), can't run either: \(reason(f, choices.readiness(f), choices))."
        } else {
            tail = ". Set a fallback in Settings → Sessions → Start on this Mac, or pick another engine for this ticket."
        }
        return .wait(why + tail, offer: offer(instead: wanted, choices))
    }

    /// A choice to offer in place of one that can't run: its own
    /// subscription, else the other CLI's. Never a · API choice, never Apple.
    nonisolated static func offer(instead wanted: HarnessChoice, _ choices: HarnessChoices) -> HarnessChoice? {
        let candidates = [wanted.paying(.subscription)] + HarnessChoice.allCases.filter { $0.payment == .subscription }
        return candidates.first { $0 != wanted && $0.payment == .subscription && runnable($0, choices) }
    }

    /// Why a choice can't run, in the ticket's words.
    nonisolated static func reason(_ choice: HarnessChoice, _ readiness: HarnessReadiness, _ choices: HarnessChoices) -> String {
        let cal = choices.calendar
        switch readiness {
        case .ready: return "\(choice.name) is ready"
        case .notSetUp: return "\(choice.name) has no key. Add one in Settings → Sessions → Start on this Mac"
        case .checking: return "\(choice.name)'s sign-in hasn't been checked yet"
        case .signedOut: return "\(choice.name) is signed out"
        case .notInstalled: return "\(choice.name) isn't installed on this Mac"
        case .resting(let until):
            let spend = choices.spendLine(choice).map { " (\($0))" } ?? ""
            return "\(choice.name) is resting until \(HarnessReadiness.day(until, calendar: cal))\(spend)"
        case .limited(let until):
            return "\(choice.engine.agentKind?.displayName ?? choice.name) reached its usage limit until \(HarnessReadiness.time(until, calendar: cal))"
        case .directBuildOnly: return "\(choice.name) needs Luna's direct build"
        case .off: return "\(choice.name) isn't available"
        case .appleUnavailable: return "Apple Intelligence can't run on this Mac now (\(readiness.pill(calendar: cal)))"
        }
    }

    /// A · API run's next turn, refused while its key rests or `billing.api`
    /// is off: the line said instead of sending ("Codex · API is resting
    /// until Dec 1 ($40 of $40)").
    nonisolated static func restingLine(_ choice: HarnessChoice, _ choices: HarnessChoices) -> String? {
        guard choice.usesKey else { return nil }
        switch choices.readiness(choice) {
        case .resting, .off: return reason(choice, choices.readiness(choice), choices)
        default: return nil
        }
    }
}

/// The question at Start ("This ticket may be too much for Apple
/// Intelligence"): asked once the choice is known, before anything runs or
/// waits its turn. `RunController` asks `.apple` (`AppleTicketSize.swift`);
/// `allowAll` lets every Start through.
struct HarnessStartGate: Sendable {
    struct Input: Sendable {
        let task: BoardTask
        let recipe: HarnessRecipe
        let choice: HarnessChoice
        let settings: HarnessSettings
    }

    /// What the gate says to a Start.
    enum Verdict: Equatable, Sendable {
        case allow
        /// Held for the user's answer: the Start waits, `RunController.gateQuestion`
        /// shows it, and the answer is a new Start from the user's click
        /// (`RunController.start(_:on:confirmed:)`).
        case ask(Question)
    }

    struct Question: Equatable, Sendable {
        var title: String
        /// "6 subtasks and 4 acceptance criteria".
        var reasons: [String]
        /// "Start on Apple anyway".
        var anyway: HarnessChoice
        /// "Run on Claude Code".
        var offer: HarnessChoice?
    }

    var check: @Sendable (Input) -> Verdict

    static let allowAll = HarnessStartGate { _ in .allow }
}

/// What a turn on a · API key cost, for its month (`HarnessSetup.addSpend`).
enum HarnessSpendMeter {
    /// What the CLI reported (Claude Code's `total_cost_usd`), else the
    /// turn's tokens at Luna's estimated rates (`UsageTracker.rates`: Codex
    /// reports tokens only, `thread/tokenUsage/updated`), else nil.
    nonisolated static func cost(_ summary: TurnSummary, kind: AgentKind, model: String?) -> Double? {
        if let usd = summary.costUSD, usd.isFinite, usd > 0 { return usd }
        guard let tokens = summary.tokens, tokens.total > 0 else { return nil }
        let name = model.flatMap { $0.isEmpty || $0 == "default" ? nil : $0 } ?? (kind == .codex ? "gpt" : "claude-sonnet")
        return UsageTracker.cost(tokens, rate: UsageTracker.rate(forModel: name))
    }
}
