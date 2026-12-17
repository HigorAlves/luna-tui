import Foundation
import LunaCore

/// What runs a ticket: Claude Code or Codex, the CLIs Luna starts in the
/// project's folder, or Apple's model on this Mac (`HarnessSettings.dc.html`'s
/// three cards).
enum HarnessEngine: String, Codable, CaseIterable, Sendable {
    case claude, codex, apple

    /// The card's title.
    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex:  "Codex"
        case .apple:  "Apple Intelligence"
        }
    }

    /// Under the card's title.
    var cardLine: String {
        switch self {
        case .claude: "Claude Code, started in the project's folder"
        case .codex:  "Codex, started in the project's folder"
        case .apple:  "Apple's model, on this Mac"
        }
    }

    /// The CLI that runs it; Apple Intelligence has none (`AppleAgentTransport` is Luna's own runner).
    var agentKind: AgentKind? {
        switch self {
        case .claude: .claudeCode
        case .codex:  .codex
        case .apple:  nil
        }
    }

    /// Whose sign-in and key it uses, as the Assistant names them.
    var provider: AssistantProvider? {
        switch self {
        case .claude: .claude
        case .codex:  .codex
        case .apple:  nil
        }
    }

    /// Its choices, in the order the card and the menus list them.
    var choices: [HarnessChoice] { HarnessChoice.allCases.filter { $0.engine == self } }

    /// The study's tile colour: a brand-ish mark, the same for every buddy.
    var markHex: String {
        switch self {
        case .claude: "#C4673F"
        case .codex:  "#1D1D22"
        case .apple:  "#6E5BD6"
        }
    }

    /// The glyph on its tile (an SF Symbol).
    var symbol: String {
        switch self {
        case .claude: "asterisk"
        case .codex:  "terminal"
        case .apple:  "apple.intelligence"
        }
    }

    /// The engine's own logo in the assets (the composer's too, `AgentKind.logo`);
    /// nil for Apple, which has none and draws its symbol on its tile.
    var logo: String? {
        switch self {
        case .claude: AgentKind.claudeCode.logo
        case .codex:  AgentKind.codex.logo
        case .apple:  nil
        }
    }

    /// OpenCode is no engine choice: a recipe never names it, and asked, the nearest family is Claude's.
    init(_ kind: AgentKind) {
        switch kind {
        case .claudeCode, .opencode: self = .claude
        case .codex: self = .codex
        case .apple: self = .apple
        }
    }
}

/// How a choice is paid for.
enum HarnessPayment: String, Codable, Sendable {
    /// The plan the CLI is signed in to: stops at the plan's usage limits.
    case subscription
    /// The user's API key, handed to the CLI: billed per token, rests at its monthly limit.
    case perToken
    /// Apple Intelligence, on this Mac.
    case free

    /// As the engine menu says it, after the name.
    var word: String {
        switch self {
        case .subscription: "subscription"
        case .perToken:     "per token"
        case .free:         "free"
        }
    }
}

/// One of the five engine choices wherever an engine is picked (Start, a
/// recipe, a project, a ticket, the composer): each ready one is its own row,
/// subscription and API side by side. Its raw value is what tickets, projects
/// and settings keep; `lenient(_:)` reads older and looser spellings.
enum HarnessChoice: String, Codable, CaseIterable, Identifiable, Sendable {
    case claudeCode = "claude-code"
    case claudeCodeAPI = "claude-code-api"
    case codex
    case codexAPI = "codex-api"
    case apple

    var id: String { rawValue }

    var engine: HarnessEngine {
        switch self {
        case .claudeCode, .claudeCodeAPI: .claude
        case .codex, .codexAPI:           .codex
        case .apple:                      .apple
        }
    }

    var payment: HarnessPayment {
        switch self {
        case .claudeCode, .codex:       .subscription
        case .claudeCodeAPI, .codexAPI: .perToken
        case .apple:                    .free
        }
    }

    /// Its name, exactly as every menu shows it.
    var name: String {
        switch self {
        case .claudeCode:    "Claude Code"
        case .claudeCodeAPI: "Claude Code · API"
        case .codex:         "Codex"
        case .codexAPI:      "Codex · API"
        case .apple:         "Apple Intelligence"
        }
    }

    /// Its row's name on its engine's card: Apple's single row is "On this Mac".
    var rowName: String { self == .apple ? "On this Mac" : name }

    /// Its row's grey line on the card.
    var line: String {
        switch self {
        case .claudeCode:    "Your Claude subscription, signed in through Claude Code · stops at your plan's usage limits"
        case .claudeCodeAPI: "Your Anthropic API key, handed to Claude Code · billed per token"
        case .codex:         "Your ChatGPT subscription, signed in through Codex · stops at your plan's usage limits"
        case .codexAPI:      "Your OpenAI API key, handed to Codex · billed per token"
        case .apple:         "Free, private, no sign-in · nothing leaves the Mac"
        }
    }

    /// A · API choice: its key is in the Keychain, shared with the Assistant's.
    var usesKey: Bool { payment == .perToken }

    /// Whose sign-in (a subscription) or key (· API) it rides; nil for Apple.
    var provider: AssistantProvider? { engine.provider }

    /// The CLI that runs it; nil for Apple Intelligence.
    var agentKind: AgentKind? { engine.agentKind }

    /// Who pays for a run on it, as its CLI is started (`HarnessCredentials`):
    /// a · API choice hands its own provider's key to its own CLI; every
    /// other run is the CLI's sign-in, with no key from Luna's environment.
    var billing: AgentBilling {
        if usesKey, let provider { return .apiKey(provider) }
        return .subscription
    }

    /// Apple's smaller model: tagged "Lighter model" wherever it is offered.
    var isLighter: Bool { self == .apple }

    /// The same engine, paid the other way: Claude Code ↔ Claude Code · API.
    /// Apple has no other.
    func paying(_ payment: HarnessPayment) -> HarnessChoice {
        switch (engine, payment) {
        case (.claude, .perToken): .claudeCodeAPI
        case (.claude, _):         .claudeCode
        case (.codex, .perToken):  .codexAPI
        case (.codex, _):          .codex
        case (.apple, _):          .apple
        }
    }

    /// The subscription choice of a CLI: what an old ticket's `agent` meant.
    /// OpenCode is no engine choice (no board runs, no keys: `AgentKind.opencode`); the menus
    /// never ask for it, and its transport takes only its own sign-in, so nothing is billed by this.
    init(agent: AgentKind) {
        switch agent {
        case .claudeCode, .opencode: self = .claudeCode
        case .codex: self = .codex
        case .apple: self = .apple
        }
    }

    /// Reads any spelling an older Luna, a recipe or a hand-edited file may
    /// have used ("claudeCode", "claude", "anthropic", "openai",
    /// "on-device"…); nil for one it can't place.
    static func lenient(_ raw: String?) -> HarnessChoice? {
        guard let raw else { return nil }
        if let exact = HarnessChoice(rawValue: raw) { return exact }
        let squashed = raw.lowercased().filter { $0.isLetter || $0.isNumber }
        switch squashed {
        case "claudecode", "claude", "claudecodesubscription", "claudesubscription": return .claudeCode
        case "claudecodeapi", "claudeapi", "anthropic", "anthropicapi", "claudecodekey": return .claudeCodeAPI
        case "codex", "codexsubscription", "chatgpt": return .codex
        case "codexapi", "openai", "openaiapi", "codexkey": return .codexAPI
        case "apple", "appleintelligence", "ondevice", "onthismac", "foundationmodels": return .apple
        default: return nil
        }
    }

    /// Decoded leniently: an old or loose spelling still names a choice.
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        guard let choice = HarnessChoice.lenient(raw) else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "No engine choice is called \(raw)."))
        }
        self = choice
    }
}

extension KeyedDecodingContainer {
    /// A choice, or nil when it is missing or names none Luna knows: one
    /// value never loses the record around it.
    func choice(forKey key: Key) -> HarnessChoice? {
        (try? decodeIfPresent(String.self, forKey: key)).flatMap(HarnessChoice.lenient)
    }
}

/// Whether a choice can run now, and what its pill says when it can't.
enum HarnessReadiness: Equatable, Sendable {
    case ready
    /// A · API choice with no key in the Keychain.
    case notSetUp
    /// The CLI's sign-in hasn't been asked yet.
    case checking
    case signedOut
    /// The CLI isn't on this Mac.
    case notInstalled
    /// A · API key at its monthly limit, resting until the month turns.
    case resting(until: Date)
    /// A subscription at its plan's usage limit, as its CLI last said
    /// (Claude's `rate_limit_event`, Codex's `usageLimitExceeded`), until then.
    case limited(until: Date)
    /// The App Store build can't start Claude Code or Codex.
    case directBuildOnly
    /// FoundationModels' answer for Apple Intelligence.
    case appleUnavailable(AppleUnavailable)
    /// A · API choice while the `billing.api` flag is off.
    case off

    var isReady: Bool { self == .ready }

    /// The row's pill.
    func pill(calendar: Calendar = .current) -> String {
        switch self {
        case .ready:            "Ready"
        case .notSetUp:         "Not set up"
        case .checking:         "Checking…"
        case .signedOut:        "Signed out"
        case .notInstalled:     "Not installed"
        case .resting(let d):   "Rests until \(HarnessReadiness.day(d, calendar: calendar))"
        case .limited(let d):   "Limit until \(HarnessReadiness.time(d, calendar: calendar))"
        case .directBuildOnly:  "Direct build only"
        case .off:              "Not available"
        case .appleUnavailable(let why):
            switch why {
            case .deviceNotEligible:           "Not available on this Mac"
            case .appleIntelligenceNotEnabled: "Turned off"
            case .modelNotReady:               "Getting ready"
            }
        }
    }

    /// "14:00".
    nonisolated static func time(_ date: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        return f.string(from: date)
    }

    /// "Dec 1".
    nonisolated static func day(_ date: Date, calendar: Calendar) -> String {
        let f = DateFormatter()
        f.calendar = calendar
        f.timeZone = calendar.timeZone
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "MMM d"
        return f.string(from: date)
    }
}
