import Foundation
import LunaCore

/// What the choices' readiness is decided from, gathered by the caller:
/// what the CLIs said of their sign-in (`AssistantSignIn`, asked, never
/// polled), which · API keys are in the Keychain (`HarnessSetup`'s flags,
/// never the secret), FoundationModels' answer, and whether this build can
/// start a CLI at all.
struct HarnessFacts: Equatable, Sendable {
    var signIn: [AssistantProvider: AssistantSignIn.Status] = [:]
    var keys: Set<AssistantProvider> = []
    var apple: AppleAvailability = .available
    var runsCLIs: Bool = HarnessFacts.directBuild
    /// A subscription at its plan's usage limit, until when, as its CLI last
    /// said (`HarnessSetup.noteLimit`, Claude's measured windows): its
    /// choice can't start a run before then.
    var limited: [AssistantProvider: Date] = [:]
    /// The `billing.api` flag (Labs): off, the · API choices are offered
    /// nowhere and can't run, as if they had no key.
    var apiBilling: Bool = true

    /// The App Store build's sandbox can't start other programs.
    nonisolated static var directBuild: Bool {
        #if APPSTORE
        false
        #else
        true
        #endif
    }
}

/// One row of an engine menu (Start, a recipe, a project, a ticket, the
/// composer), as `HarnessApple.dc.html` panel 1 draws it: every choice in
/// order, a divider between engines; a ready one can be picked, a · API one
/// not set up offers "Add a key…", the rest say why they can't run.
struct HarnessMenuItem: Identifiable, Equatable, Sendable {
    enum Action: Equatable, Sendable {
        case pick
        /// Opens the Add key sheet for this choice.
        case addKey
        /// Shown, greyed, with `detail` saying why.
        case unavailable
    }

    let choice: HarnessChoice
    /// After the name: "subscription", "per token · $12 of $40", "Add a key…",
    /// Apple's line, or why it can't run.
    let detail: String
    let action: Action
    /// The first row of a new engine: a divider goes above it.
    let startsEngine: Bool

    var id: String { choice.rawValue }
    var lighter: Bool { choice.isLighter }
}

/// Which choice a run gets: the one wanted when it is ready, else the
/// fallback when that is, with the reason the ticket says.
struct HarnessPick: Equatable, Sendable {
    let wanted: HarnessChoice
    /// What runs; nil when neither the wanted choice nor the fallback can.
    let choice: HarnessChoice?
    /// Why `wanted` couldn't run, when it couldn't.
    let why: HarnessReadiness?

    var switched: Bool { choice != nil && choice != wanted }
}

/// The five choices worked out from the settings and the facts: what each
/// is, whether it's ready, the menus' rows, the default and the fallback,
/// each key's spend this month, and which choice a recipe, a project or a
/// ticket runs on. Pure: PR 2's menus and runs and PR 3's Apple runner read
/// it; Settings → Sessions → Start on this Mac draws it.
struct HarnessChoices: Sendable {
    var settings: HarnessSettings
    var facts: HarnessFacts
    var spend: HarnessSpend = HarnessSpend()
    var now: Date = Date()
    var calendar: Calendar = .current

    /// Apple's line in the menu.
    nonisolated static let appleMenuLine = "On this Mac, free. For small edits and summaries."

    /// The choices offered: the · API ones only with `billing.api` on.
    var all: [HarnessChoice] { HarnessChoice.allCases.filter(offers) }

    /// Whether a choice is offered at all: in the menus, on the pane's cards.
    func offers(_ choice: HarnessChoice) -> Bool { facts.apiBilling || !choice.usesKey }

    // MARK: - Readiness

    func readiness(_ choice: HarnessChoice) -> HarnessReadiness {
        guard let provider = choice.provider else {
            if case .unavailable(let why) = facts.apple { return .appleUnavailable(why) }
            return .ready
        }
        guard offers(choice) else { return .off }
        guard facts.runsCLIs else { return .directBuildOnly }
        let cli = facts.signIn[provider] ?? .unknown
        if cli == .notInstalled { return .notInstalled }
        switch choice.payment {
        case .perToken:
            guard facts.keys.contains(provider) else { return .notSetUp }
            if spend.rests(provider, limit: settings.limit(for: provider), at: now, calendar: calendar) {
                return .resting(until: HarnessSpend.nextMonth(after: now, calendar: calendar))
            }
            return .ready
        case .subscription, .free:
            switch cli {
            case .signedIn:
                if let until = facts.limited[provider], until > now { return .limited(until: until) }
                return .ready
            case .unknown: return .checking
            case .signedOut: return .signedOut
            case .notInstalled: return .notInstalled
            }
        }
    }

    func isReady(_ choice: HarnessChoice) -> Bool { readiness(choice).isReady }

    /// Every ready choice, in the menus' order.
    var ready: [HarnessChoice] { all.filter(isReady) }

    /// The pane's header: "4 of 5 ready."
    var readyLine: String { "\(ready.count) of \(all.count) ready." }

    // MARK: - Spend

    /// This month's spend of a · API choice's key; nil for the others.
    func spent(_ choice: HarnessChoice) -> Double? {
        guard choice.usesKey, let p = choice.provider else { return nil }
        return spend.spent(p, at: now, calendar: calendar)
    }

    func limit(_ choice: HarnessChoice) -> Double? {
        guard choice.usesKey, let p = choice.provider else { return nil }
        return settings.limit(for: p)
    }

    /// "$12 of $40".
    func spendLine(_ choice: HarnessChoice) -> String? {
        guard let spent = spent(choice), let limit = limit(choice) else { return nil }
        return "\(Self.dollars(spent)) of \(Self.dollars(limit))"
    }

    /// "$40", "$12.50", "$0".
    nonisolated static func dollars(_ usd: Double) -> String {
        let cents = (usd * 100).rounded()
        if cents.truncatingRemainder(dividingBy: 100) == 0 { return "$\(Int(cents / 100))" }
        return String(format: "$%.2f", cents / 100)
    }

    // MARK: - Menus

    /// The engine menu's rows, all five: a menu shows what is picked now
    /// even when it can't run, so nothing is hidden.
    func menu() -> [HarnessMenuItem] {
        var previous: HarnessEngine?
        return all.map { c in
            defer { previous = c.engine }
            let r = readiness(c)
            let starts = previous != nil && previous != c.engine
            switch r {
            case .ready:
                let detail: String = switch c.payment {
                case .subscription: c.payment.word
                case .perToken: [c.payment.word, spendLine(c)].compactMap { $0 }.joined(separator: " · ")
                case .free: Self.appleMenuLine
                }
                return HarnessMenuItem(choice: c, detail: detail, action: .pick, startsEngine: starts)
            case .notSetUp:
                return HarnessMenuItem(choice: c, detail: "Add a key…", action: .addKey, startsEngine: starts)
            default:
                return HarnessMenuItem(choice: c, detail: r.pill(calendar: calendar), action: .unavailable, startsEngine: starts)
            }
        }
    }

    // MARK: - Defaults

    /// What Start runs on until a project or a ticket picks another.
    var startOn: HarnessChoice { settings.startOn }

    /// Where Start moves when the choice it wanted can't run; never the choice itself.
    var fallback: HarnessChoice? { settings.fallback == settings.startOn ? nil : settings.fallback }

    /// Apple Intelligence is the default: the pane warns, and offers Bigger tickets and Say it on the ticket.
    var appleIsDefault: Bool { startOn == .apple }

    /// The run's choice: `wanted` when ready, else the fallback when ready
    /// and not `wanted`, else none, with why `wanted` couldn't.
    func pick(_ wanted: HarnessChoice) -> HarnessPick {
        let r = readiness(wanted)
        if r.isReady { return HarnessPick(wanted: wanted, choice: wanted, why: nil) }
        if let f = fallback, f != wanted, isReady(f) { return HarnessPick(wanted: wanted, choice: f, why: r) }
        return HarnessPick(wanted: wanted, choice: nil, why: r)
    }

    // MARK: - Recipes, projects, tickets

    /// A recipe's engine: the one picked for it on this Mac, else the
    /// default when the default runs the recipe's CLI (or is Apple, which
    /// runs any ticket), else the recipe's CLI paid the way the default is
    /// (a Codex recipe under "Claude Code · API" runs on Codex · API).
    func recipeChoice(_ recipe: HarnessRecipe) -> HarnessChoice {
        if let picked = settings.recipeEngines[recipe.id] { return picked }
        let family = HarnessEngine(recipe.agent.kind)
        if startOn.engine == family || startOn.engine == .apple { return startOn }
        return HarnessChoice(agent: recipe.agent.kind).paying(startOn.payment)
    }

    /// What a ticket runs on: its own pick, else its project's, else its recipe's.
    func choice(task: BoardTask?, project: BoardProject?, recipe: HarnessRecipe) -> HarnessChoice {
        task?.engine ?? project?.engine ?? recipeChoice(recipe)
    }
}
