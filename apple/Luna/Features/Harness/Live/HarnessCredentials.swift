import Foundation
import LunaCore
import CryptoKit
import LunaRuntime

/// Who pays for a CLI run Luna starts (`HarnessChoice.billing`).
enum AgentBilling: Equatable, Sendable {
    /// The CLI's own sign-in: no key from Luna, none inherited from its environment.
    case subscription
    /// The provider's key from the Keychain, handed to its own CLI for this run.
    case apiKey(AssistantProvider)

    var provider: AssistantProvider? {
        if case .apiKey(let p) = self { return p }
        return nil
    }
}

/// How a · API choice's key reaches its CLI, and how every other run is
/// kept off any key (verified 2026-11-02, docs/notch/AGENTS.md):
///
/// - Claude Code reads `ANTHROPIC_API_KEY` from its environment, and in `-p`
///   mode always uses it over the subscription sign-in
///   (code.claude.com/docs/en/authentication, "Authentication precedence").
///   Only cloud-provider switches and `ANTHROPIC_AUTH_TOKEN` rank above it,
///   so an API run takes those away.
/// - Codex's app-server takes no fixed key variable (`CODEX_API_KEY` is for
///   `exec`); its documented way is a model provider whose `env_key` names
///   the variable (learn.chatgpt.com/docs/config-file/config-reference), set
///   with `-c` (`codex app-server --help`) for this process only. The argv
///   names the variable, never its value; `~/.codex/auth.json` and
///   `codex login` are never touched, so the user's sign-in stays theirs.
///
/// The key is in the child's environment and nowhere else: never argv, a
/// file, a log line or a warm spare's match key (`fingerprint` is a digest).
/// A subscription run gets every billing variable taken away, so a key the
/// user exported in a shell Luna inherited can't silently bill them.
enum HarnessCredentials {
    /// Variables a CLI would bill to over its sign-in.
    nonisolated static let billingVariables = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "OPENAI_API_KEY", "CODEX_API_KEY"]
    /// Claude Code's switches that outrank `ANTHROPIC_API_KEY` (Bedrock, Vertex, Foundry).
    nonisolated static let claudeProviderSwitches = ["CLAUDE_CODE_USE_BEDROCK", "CLAUDE_CODE_USE_VERTEX", "CLAUDE_CODE_USE_FOUNDRY"]
    nonisolated static let claudeKeyVariable = "ANTHROPIC_API_KEY"
    /// The variable Codex · API's provider names in `env_key`.
    nonisolated static let codexKeyVariable = "OPENAI_API_KEY"
    /// Codex · API's provider id: `openai` is reserved and can't be overridden.
    nonisolated static let codexProvider = "luna_openai"

    /// What a run puts on top of Luna's environment (`LineProcess.environment`:
    /// an empty value takes a variable away). A subscription run: every
    /// billing variable away. An API run: its own provider's key, the rest away.
    nonisolated static func overrides(kind: AgentKind, billing: AgentBilling, key: String?) -> [String: String] {
        var env: [String: String] = [:]
        for name in billingVariables { env[name] = "" }
        guard case .apiKey(let provider) = billing, let key, !key.isEmpty else { return env }
        switch (kind, provider) {
        case (.claudeCode, .claude):
            for name in claudeProviderSwitches { env[name] = "" }
            env[claudeKeyVariable] = key
        case (.codex, .codex):
            env[codexKeyVariable] = key
        default:
            break   // A key never reaches the other provider's CLI.
        }
        return env
    }

    /// Codex · API's `-c` flags: its provider, naming the variable only.
    nonisolated static func codexArguments(_ billing: AgentBilling) -> [String] {
        guard billing == .apiKey(.codex) else { return [] }
        return ["-c", "model_provider=\"\(codexProvider)\"",
                "-c", "model_providers.\(codexProvider)={name=\"OpenAI API key (Luna)\", base_url=\"https://api.openai.com/v1\", "
                    + "env_key=\"\(codexKeyVariable)\", wire_api=\"responses\"}"]
    }

    /// What a warm spare is matched on for the billing: the choice, and for a
    /// key a digest of it, so a spare started on a key the user has since
    /// replaced, or on the subscription, is never adopted. Never the key.
    nonisolated static func fingerprint(_ billing: AgentBilling, key: String?) -> String {
        guard case .apiKey(let p) = billing else { return "subscription" }
        let digest = SHA256.hash(data: Data((key ?? "").utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "api-\(p.rawValue)-\(digest)"
    }

    /// The child's environment with the key's value masked, for anything
    /// that keeps or compares it (a spare's match key).
    /// `digesting` names more values kept only as a digest: a session's secrets.
    nonisolated static func redacted(_ env: [String: String], digesting: Set<String> = []) -> [String: String] {
        var out = env
        for name in digesting {
            guard let value = out[name], !value.isEmpty else { continue }
            out[name] = SHA256.hash(data: Data(value.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        }
        for name in billingVariables where !(out[name] ?? "").isEmpty { out[name] = "•" }
        return out
    }

    /// Reads a · API choice's key for one spawn. Throws, saying why, when
    /// the key rests at its monthly limit or isn't set up.
    typealias KeyLookup = @Sendable (AssistantProvider) async throws -> String

    /// The live lookup: `HarnessSetup` decides, the Keychain holds.
    /// A static value with no instance to hand it a setup: the one `.shared` left here, read on the main actor.
    static let live: KeyLookup = { provider in
        try await MainActor.run { try HarnessSetup.shared.keyForRun(provider) }
    }

    /// Refuses every key: a transport made without a lookup.
    static let none: KeyLookup = { provider in throw KeyRefused(message: "\(HarnessChoice(agent: provider == .codex ? .codex : .claudeCode).paying(.perToken).name) isn't set up.") }

    struct KeyRefused: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }
}
