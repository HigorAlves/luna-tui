import Foundation

/// The first-run window's steps, in order (`docs/design/onboarding/onboarding-page.html`).
enum OnboardingStep: Int, CaseIterable, Sendable {
    case welcome, personalize, agents, permissions, done

    var title: String {
        switch self {
        case .welcome:     "Welcome to Luna"
        case .personalize: "Choose your buddy"
        case .agents:      "Connect your agents"
        case .permissions: "Permissions"
        case .done:        "You're all set"
        }
    }
}

/// Where the first-run window is, and what its buttons do. Pure: the window
/// reads it and `OnboardingRecord` keeps what must outlive it.
struct OnboardingFlow: Equatable, Sendable {
    private(set) var step: OnboardingStep

    init(at step: OnboardingStep = .welcome) { self.step = step }

    var canGoBack: Bool { step != .welcome }
    var isLast: Bool { step == .done }
    /// "Skip for now" is on the first step only: past it the user is already in.
    var canSkip: Bool { step == .welcome }
    /// 1…count, for the dots under the card.
    var position: Int { step.rawValue + 1 }
    static var count: Int { OnboardingStep.allCases.count }

    mutating func next() {
        if let after = OnboardingStep(rawValue: step.rawValue + 1) { step = after }
    }

    mutating func back() {
        if let before = OnboardingStep(rawValue: step.rawValue - 1) { step = before }
    }
}

/// How the first run ended, kept per Mac in defaults.
enum OnboardingOutcome: String, Sendable {
    /// Walked to the end.
    case completed
    /// "Skip for now" on the first step.
    case skipped
    /// An install that had its settings before the flow existed: never shown.
    case existing
}

/// What is kept of the first run: how it ended, and the step it was left on
/// (so "Set up Luna…" opens there again). Closing the window before the end
/// counts as skipping: it is never put in front of the user a second time by itself.
struct OnboardingRecord {
    static let outcomeKey = "onboarding.outcome"
    static let stepKey = "onboarding.step"

    /// Nil defaults: the test host's, which must never read or write the user's.
    var defaults: UserDefaults?

    static var live: OnboardingRecord { OnboardingRecord(defaults: HookServer.isTestHost ? nil : .standard) }

    var outcome: OnboardingOutcome? {
        get { defaults?.string(forKey: Self.outcomeKey).flatMap(OnboardingOutcome.init(rawValue:)) }
        nonmutating set { defaults?.set(newValue?.rawValue, forKey: Self.outcomeKey) }
    }

    /// Where it was left; the welcome when nothing is kept or the value is stale.
    var step: OnboardingStep {
        get { (defaults?.object(forKey: Self.stepKey) as? Int).flatMap(OnboardingStep.init(rawValue:)) ?? .welcome }
        nonmutating set { defaults?.set(newValue.rawValue, forKey: Self.stepKey) }
    }

    /// Whether Luna opens the window by itself at launch: never twice, never
    /// for an install that already has settings, only with the flag on.
    nonisolated static func showsAtLaunch(outcome: OnboardingOutcome?, existingInstall: Bool, flagOn: Bool, testHost: Bool) -> Bool {
        guard flagOn, !testHost, outcome == nil else { return false }
        return !existingInstall
    }

    /// Whether `keys` (the app's saved defaults) say Luna was used before the
    /// flow existed: any setting it writes only when changed.
    nonisolated static func isExistingInstall(keys: Set<String>) -> Bool {
        !keys.isDisjoint(with: Preference.userChoices)
    }
}

extension Preference {
    /// The settings a person has made, as opposed to what Luna writes by itself
    /// (a device id): any of them present means the install is not new. Two keys of removed settings still count: an old install keeps them.
    nonisolated static var userChoices: Set<String> {
        [soundEnabled, soundVolume, autoCloseInterval, hotkeyEnabled, islandRestItem, pomodoroConfig,
         activeIntegrations, agentsFontSize, appIcon, assistantEngine, writing, actions,
         harness, focusRules].reduce(into: Set<String>(["teams", "chatRules"])) { $0.insert($1.rawValue) }
    }
}

/// The permissions the flow asks for: only what Luna uses, each from a click.
enum OnboardingPermission: CaseIterable, Sendable {
    case accessibility, calendar, microphone

    var title: String {
        switch self {
        case .accessibility: "Accessibility"
        case .calendar:      "Calendar"
        case .microphone:    "Microphone & Speech"
        }
    }

    var why: String {
        switch self {
        case .accessibility: "Snap windows, and read the one you point at."
        case .calendar:      "Your next meeting, in the notch."
        case .microphone:    "Only while you hold the talk key."
        }
    }

    var symbol: String {
        switch self {
        case .accessibility: "accessibility"
        case .calendar:      "calendar"
        case .microphone:    "mic"
        }
    }
}

/// The permissions' state as the card says it.
struct OnboardingPermissions: Equatable, Sendable {
    var granted: Set<OnboardingPermission>

    func isGranted(_ p: OnboardingPermission) -> Bool { granted.contains(p) }

    /// "1 of 3 granted", or "None granted yet" before any.
    var summary: String {
        granted.isEmpty ? "None granted yet" : "\(granted.count) of \(OnboardingPermission.allCases.count) granted"
    }

    var allGranted: Bool { granted.count == OnboardingPermission.allCases.count }
}
