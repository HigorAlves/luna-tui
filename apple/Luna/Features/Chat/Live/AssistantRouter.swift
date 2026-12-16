import Foundation
import FoundationModels

// MARK: - The user's choice

/// Which engine the notch's chat may use (Settings → Assistant).
enum AssistantPreference: String, CaseIterable, Codable, Sendable {
    /// Apple when Apple Intelligence is there, Claude only when it is not.
    case auto
    /// Apple's on-device model, nothing else.
    case onDevice
    /// Claude, on the user's own key or Claude Code's sign-in.
    case claude
    /// Codex, on the user's own OpenAI key or Codex's sign-in.
    case codex

    static let `default` = AssistantPreference.auto

    var displayName: String {
        switch self {
        case .auto:     "Auto"
        case .onDevice: "On this Mac only"
        case .claude:   "Claude"
        case .codex:    "Codex"
        }
    }

    static func load(from defaults: UserDefaults = .standard) -> AssistantPreference {
        Preference.assistantEngine.read(String.self, from: defaults).flatMap(AssistantPreference.init(rawValue:)) ?? .default
    }
}

// MARK: - What there is

/// Why Apple's on-device model cannot answer: `SystemLanguageModel`'s reasons.
enum AppleUnavailable: Equatable, Sendable {
    case deviceNotEligible, appleIntelligenceNotEnabled, modelNotReady
}

enum AppleAvailability: Equatable, Sendable {
    case available
    case unavailable(AppleUnavailable)

    /// The system's answer, in Luna's terms.
    init(_ availability: SystemLanguageModel.Availability) {
        switch availability {
        case .available: self = .available
        case .unavailable(.deviceNotEligible): self = .unavailable(.deviceNotEligible)
        case .unavailable(.appleIntelligenceNotEnabled): self = .unavailable(.appleIntelligenceNotEnabled)
        case .unavailable(.modelNotReady): self = .unavailable(.modelNotReady)
        // A reason a later system adds: the model is not there, for now.
        case .unavailable: self = .unavailable(.modelNotReady)
        }
    }
}

/// Apple's Private Cloud Compute: macOS 27 only, and a quota.
enum PrivateCloudState: Equatable, Sendable {
    /// This system has none (macOS 26).
    case unsupported
    /// The system has it but cannot use it now, or Luna is not approved for it.
    case unavailable
    case available(quotaReached: Bool, resetDate: Date?)
}

// MARK: - The answer

/// Who answers a message. Every reply names it.
enum AssistantEngine: String, Codable, Sendable {
    case onDevice, privateCloud, claude, codex

    var displayName: String {
        switch self {
        case .onDevice:     "On this Mac"
        case .privateCloud: "Apple Private Cloud"
        case .claude:       "Claude"
        case .codex:        "Codex"
        }
    }

    var symbol: String {
        switch self {
        case .onDevice:     "cpu"
        case .privateCloud: "cloud"
        case .claude:       "sparkle"
        case .codex:        "chevron.left.forwardslash.chevron.right"
        }
    }

    var isApple: Bool { self == .onDevice || self == .privateCloud }
}

/// A line the chat adds when the route is not the one the user would expect.
enum AssistantNotice: Equatable, Sendable {
    case privateCloudQuota(resetDate: Date?)

    var message: String {
        switch self {
        case .privateCloudQuota(let reset):
            let until = reset.map { " until \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
            return "Private Cloud is used up\(until): answering on this Mac."
        }
    }
}

/// Why nothing answers, and the one thing the user can do about it.
enum AssistantUnavailable: Equatable, Sendable {
    case apple(AppleUnavailable)
    /// The provider chosen has no key, or its CLI is not signed in.
    case notReady(AssistantProvider, AssistantAccess)

    enum Action: Equatable, Sendable {
        /// System Settings → Apple Intelligence & Siri.
        case openSystemSettings
        /// The model is downloading: nothing to do but wait.
        case wait
        /// Settings → Assistant, to add a key, sign in, or choose another engine.
        case openAssistantSettings
    }

    var message: String {
        switch self {
        case .apple(.deviceNotEligible): "This Mac can't run Apple Intelligence. Set up Claude or Codex to chat."
        case .apple(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence to chat."
        case .apple(.modelNotReady): "Apple Intelligence is still getting ready."
        case .notReady(let provider, .apiKey): "\(provider.displayName) needs an \(provider.keyVendor) API key."
        case .notReady(let provider, .subscription):
            #if APPSTORE
            "\(provider.displayName) on your subscription needs Luna's direct build."
            #else
            "Sign in to \(provider.cliName) to chat on your subscription."
            #endif
        }
    }

    /// A few words, for Quick settings' Chat row.
    var short: String {
        switch self {
        case .apple(.deviceNotEligible): "no Apple Intelligence"
        case .apple(.appleIntelligenceNotEnabled): "Apple Intelligence off"
        case .apple(.modelNotReady): "model getting ready"
        case .notReady(let provider, .apiKey): provider == .claude ? "no Claude key" : "no OpenAI key"
        case .notReady(let provider, .subscription): "\(provider.cliName) signed out"
        }
    }

    var action: Action {
        switch self {
        case .apple(.appleIntelligenceNotEnabled): .openSystemSettings
        case .apple(.modelNotReady): .wait
        case .apple(.deviceNotEligible), .notReady: .openAssistantSettings
        }
    }
}

enum AssistantRoute: Equatable, Sendable {
    case engine(AssistantEngine, notice: AssistantNotice?)
    case unavailable(AssistantUnavailable)

    var engine: AssistantEngine? {
        if case .engine(let engine, _) = self { engine } else { nil }
    }
}

// MARK: - The decision

/// Which engine answers. Auto prefers Apple whenever Apple is there; Private
/// Cloud only takes what does not fit on the Mac; Claude and Codex, which
/// cost the user money, answer only when chosen or when Apple cannot —
/// Claude first. `ready` is who has a key or a signed-in CLI, by the access
/// `accounts` names.
enum AssistantRouter {
    static func route(preference: AssistantPreference, apple: AppleAvailability, privateCloud: PrivateCloudState,
                      privateCloudOn: Bool, ready: Set<AssistantProvider>, accounts: AssistantAccounts = AssistantAccounts(),
                      fitsOnDevice: Bool) -> AssistantRoute {
        switch preference {
        case .claude, .codex:
            let provider: AssistantProvider = preference == .claude ? .claude : .codex
            return ready.contains(provider) ? .engine(provider.engine, notice: nil)
                                            : .unavailable(.notReady(provider, accounts[provider]))
        case .onDevice:
            if case .unavailable(let reason) = apple { return .unavailable(.apple(reason)) }
            return .engine(.onDevice, notice: nil)
        case .auto:
            if case .unavailable(let reason) = apple {
                let fallback = AssistantProvider.allCases.first(where: ready.contains)
                return fallback.map { .engine($0.engine, notice: nil) } ?? .unavailable(.apple(reason))
            }
            guard !fitsOnDevice, privateCloudOn, case .available(let spent, let reset) = privateCloud else {
                return .engine(.onDevice, notice: nil)
            }
            return spent ? .engine(.onDevice, notice: .privateCloudQuota(resetDate: reset)) : .engine(.privateCloud, notice: nil)
        }
    }
}
