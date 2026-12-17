import Foundation
import LunaCore

/// Who answers off the Mac when the user lets them: Claude, or Codex.
enum AssistantProvider: String, CaseIterable, Codable, Sendable {
    case claude, codex

    init?(engine: AssistantEngine) {
        switch engine {
        case .claude: self = .claude
        case .codex: self = .codex
        case .onDevice, .privateCloud: return nil
        }
    }

    var engine: AssistantEngine { self == .claude ? .claude : .codex }
    var preference: AssistantPreference { self == .claude ? .claude : .codex }
    var displayName: String { engine.displayName }
    /// The command-line tool whose sign-in a subscription rides.
    var cliName: String { self == .claude ? "Claude Code" : "Codex" }
    /// The Keychain item holding the user's API key.
    var keyItem: String { self == .claude ? "anthropic-api-key" : "openai-api-key" }
    /// Whose key it is.
    var keyVendor: String { self == .claude ? "Anthropic" : "OpenAI" }

    /// The provider whose sign-in and key a CLI rides; nil for Apple's
    /// runner, which rides neither.
    static func of(_ kind: AgentKind) -> AssistantProvider? {
        switch kind {
        case .claudeCode: .claude
        case .codex: .codex
        case .apple, .opencode: nil
        }
    }
}

/// How a provider is paid for: the user's own API key, or the subscription
/// its command-line tool is signed in to.
enum AssistantAccess: String, CaseIterable, Codable, Sendable {
    case apiKey, subscription

    var displayName: String { self == .apiKey ? "API key" : "Subscription" }
}

/// Each provider's access (Settings → Assistant). Claude keeps the key it
/// always used; Codex starts on the subscription its CLI is signed in to.
struct AssistantAccounts: Codable, Equatable, Sendable {
    var claude: AssistantAccess = .apiKey
    var codex: AssistantAccess = .subscription
    /// The OpenAI model Codex answers with on an API key.
    var openAIModel = AssistantAccounts.defaultOpenAIModel

    static let defaultOpenAIModel = "gpt-5"

    init(claude: AssistantAccess = .apiKey, codex: AssistantAccess = .subscription) {
        self.claude = claude
        self.codex = codex
    }

    /// A field a later build adds is read with its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        claude = try c.decodeIfPresent(AssistantAccess.self, forKey: .claude) ?? .apiKey
        codex = try c.decodeIfPresent(AssistantAccess.self, forKey: .codex) ?? .subscription
        openAIModel = try c.decodeIfPresent(String.self, forKey: .openAIModel) ?? Self.defaultOpenAIModel
    }

    subscript(provider: AssistantProvider) -> AssistantAccess {
        get { provider == .claude ? claude : codex }
        set { if provider == .claude { claude = newValue } else { codex = newValue } }
    }

    static func load(from defaults: UserDefaults = .standard) -> AssistantAccounts {
        Preference.assistantAccounts.read(json: AssistantAccounts.self, from: defaults) ?? AssistantAccounts()
    }
}
