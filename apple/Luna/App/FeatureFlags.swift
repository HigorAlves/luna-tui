import Foundation
import Observation

/// Work that is built and shipped but not shown yet. Off, Luna acts as if the
/// feature were never set up: its entry points are hidden and nothing is read
/// or sent for it. A feature ships by setting `defaultOn` to true in one
/// beta; a later change deletes its case, and the compiler finds every check.
enum FeatureFlag: String, CaseIterable, Identifiable, Sendable {
    case onboarding
    case sessionsPro = "sessionTools"
    case integrationsTeams = "integrations.teams"
    case integrationsVercel = "integrations.vercel"
    case billingAPI = "billing.api"

    var id: String { rawValue }

    /// The Labs pane's sections, in order; a dotted key's prefix is its group.
    enum Group: String, CaseIterable, Sendable {
        case app, integrations, billing

        var title: String {
            switch self {
            case .app:          "App"
            case .integrations: "Integrations"
            case .billing:      "Billing"
            }
        }

        var flags: [FeatureFlag] { FeatureFlag.allCases.filter { $0.group == self } }
    }

    var group: Group {
        switch self {
        case .onboarding, .sessionsPro: .app
        case .integrationsTeams, .integrationsVercel: .integrations
        case .billingAPI: .billing
        }
    }

    var title: String {
        switch self {
        case .onboarding:        "Onboarding"
        case .sessionsPro:       "Session tools"
        case .integrationsTeams: "Microsoft Teams"
        case .integrationsVercel: "Vercel"
        case .billingAPI:        "API billing"
        }
    }

    /// What the flag shows when on, said under its switch.
    var summary: String {
        switch self {
        case .onboarding:
            "The first-run window: buddy, agents and permissions, opened once at first launch and from Set up Luna…."
        case .sessionsPro:
            "The session's tools: the ticket pinned with its phases, criteria and clocks, the away summary, the plan strip, subagents, processes, rewind, fork, the queue, images, voice, snippets and compare; "
                + "find, copy, the prompt rail, thinking and markers; ↑ recall, Sent messages, the key check and model favourites; "
                + "Previous sessions, search every session, sessions from Claude Code and Codex, Needs you and shelves; "
                + "a run's own worktree, Codex in a terminal, the terminal view, OpenCode and one home for skills; "
                + "questions with the agent's pick, diffs in approvals, side questions, links, tables, diagrams and read aloud; "
                + "steps and keys the agent asks for, quiet sessions, armed sends, schedules, autopilot and boosts; "
                + "coordinators with their threads, and Live pages."
        case .integrationsTeams:
            "Settings → Microsoft Teams and the Inbox's Teams tab."
        case .integrationsVercel:
            "Settings → Vercel, its deploys in Up next and the island's quick settings, and the chat's answers about them."
        case .billingAPI:
            "Claude Code · API and Codex · API: the engines paid with your own key."
        }
    }

    /// Whether the feature shows when the user never touched its switch.
    var defaultOn: Bool {
        switch self {
        case .onboarding, .sessionsPro, .integrationsTeams, .integrationsVercel, .billingAPI:
            false
        }
    }
}

/// The flags as this Mac has them: the user's overrides over each flag's
/// default, and whether Labs, the pane that switches them, was unlocked
/// (ten taps on About's logo). Kept per Mac in defaults; never in the test
/// host's (`defaults` nil there), where every flag is on so the suites and
/// snapshots see every feature. Read inside a view's body so a switch redraws.
@MainActor
@Observable
final class FeatureFlags {
    static let shared = HookServer.isTestHost
        ? FeatureFlags(defaults: nil, allOn: true)
        : FeatureFlags(defaults: .standard)

    static let overridesKey = Preference.featureFlags.rawValue
    static let labsKey = Preference.labsUnlocked.rawValue

    /// Only flags the user set away from their default, by key.
    private(set) var overrides: [String: Bool]
    private(set) var labsUnlocked: Bool

    @ObservationIgnored private let defaults: UserDefaults?
    /// The test host's: every flag on unless a test turns one off.
    @ObservationIgnored private let allOn: Bool
    /// Engines that start or stop with a flag (a loop, a socket), told on each change.
    @ObservationIgnored private var listeners: [(flag: FeatureFlag, heard: @MainActor (Bool) -> Void)] = []

    init(defaults: UserDefaults?, allOn: Bool = false) {
        self.defaults = defaults
        self.allOn = allOn
        let saved = defaults?.data(forKey: Self.overridesKey)
            .flatMap { try? JSONDecoder().decode([String: Bool].self, from: $0) } ?? [:]
        // A flag a later build removed is dropped as read.
        overrides = saved.filter { FeatureFlag(rawValue: $0.key) != nil }
        labsUnlocked = defaults?.bool(forKey: Self.labsKey) ?? false
    }

    /// The flag's switch: what the app reads, and what Labs draws.
    func isOn(_ flag: FeatureFlag) -> Bool {
        overrides[flag.rawValue] ?? baseline(flag)
    }

    /// What it is until the user, or a test, sets it.
    private func baseline(_ flag: FeatureFlag) -> Bool { allOn || flag.defaultOn }

    /// Set back to its default, a flag keeps no override, so a later build
    /// changing the default reaches it.
    func set(_ flag: FeatureFlag, on: Bool) {
        changing { $0[flag.rawValue] = on == baseline(flag) ? nil : on }
    }

    /// Tells `heard` the flag's value each time it changes; for engines whose
    /// loops start and stop with it. Views read `isOn` in their body instead.
    func onChange(of flag: FeatureFlag, _ heard: @escaping @MainActor (Bool) -> Void) {
        listeners.append((flag, heard))
    }

    /// How many flags differ from their default.
    var changedCount: Int { overrides.count }

    func reset() {
        changing { $0 = [:] }
    }

    private func changing(_ edit: (inout [String: Bool]) -> Void) {
        let before = Dictionary(uniqueKeysWithValues: FeatureFlag.allCases.map { ($0, isOn($0)) })
        edit(&overrides)
        saveOverrides()
        for listener in listeners where before[listener.flag] != isOn(listener.flag) {
            listener.heard(isOn(listener.flag))
        }
    }

    func unlockLabs() {
        labsUnlocked = true
        defaults?.set(true, forKey: Self.labsKey)
    }

    /// Hides the pane; the flags keep what they were set to.
    func hideLabs() {
        labsUnlocked = false
        defaults?.removeObject(forKey: Self.labsKey)
    }

    private func saveOverrides() {
        guard let defaults else { return }
        if overrides.isEmpty {
            defaults.removeObject(forKey: Self.overridesKey)
        } else if let data = try? JSONEncoder().encode(overrides) {
            defaults.set(data, forKey: Self.overridesKey)
        }
    }
}

/// Counts taps on About's logo: ten, each within `window` of the last,
/// unlock Labs; the last three say how many are left.
struct LabsUnlock: Equatable, Sendable {
    static let taps = 10
    /// Taps left from which the count is said.
    static let saidFrom = 3
    /// The longest pause between two taps before the count starts over.
    static let window: TimeInterval = 1.5

    enum Outcome: Equatable, Sendable {
        case counting
        case remaining(Int)
        case unlocked
    }

    private(set) var count = 0
    private var last: Date?

    mutating func tap(at now: Date) -> Outcome {
        if let last, now.timeIntervalSince(last) > Self.window { count = 0 }
        count += 1
        last = now
        let left = Self.taps - count
        if left <= 0 {
            count = 0
            last = nil
            return .unlocked
        }
        return left <= Self.saidFrom ? .remaining(left) : .counting
    }
}
