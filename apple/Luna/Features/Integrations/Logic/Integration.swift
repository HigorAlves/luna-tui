import Foundation
import LunaCore
import SwiftUI
import BuddyEngine

/// The single source of truth for an integration's identity.
///
/// This replaced ~30 raw string literals spread across six places: each poller's
/// `KeychainStore.get`, the write side in `SettingsView`, the `isConfigured`
/// switch in `IslandViewContent`, `ClaudeService.allKeys`, and the two lists in
/// `AgentTask` that had to agree with each other by hand. A typo in any of them silently disabled an
/// integration with no compile error.
///
/// Claude Code is deliberately *not* a case: it is always active, is configured
/// through `~/.claude/settings.json` rather than the Keychain, and is excluded
/// from the toggle list. It stays a special case in `AgentTask`.
enum Integration: String, CaseIterable, Sendable {
    case vercel, github

    /// The pill id used throughout `IslandState.tasks`.
    var agentId: String { "integration_\(rawValue)" }

    /// Vercel's Keychain item. **Explicit, not derived**: renaming it orphans the item (CLAUDE.md), so the string is frozen.
    static let vercelTokenItem = "vercel-token"

    /// The Keychain item holding this integration's token; nil for GitHub, which is the Luna machine's:
    /// Luna holds no GitHub token, and the item an earlier build kept ("github-token") is no longer read.
    var keychainKey: String? {
        switch self {
        case .vercel: Self.vercelTokenItem
        case .github: nil
        }
    }

    var displayName: String {
        switch self {
        case .vercel: "Vercel"
        case .github: "GitHub"
        }
    }

    /// The island pill's colour, as the hex string `AgentTask` expects. Not the
    /// brand's own: four of those are black or white, which vanish on the
    /// black island or all look alike, and the pill colour is how you tell them apart.
    var pillColorHex: String {
        switch self {
        case .vercel: "#7C5CFF"
        case .github: BotState.error.hex
        }
    }

    // MARK: - Brand (Settings)

    /// The brand's own colour, from thesvg.org's registry: the tile behind its
    /// mark in the Settings sidebar.
    var brandColorHex: String {
        switch self {
        case .vercel: "#000000"
        case .github: "#181717"
        }
    }

    /// The logo in Assets.xcassets/Integrations, from thesvg.org: black on a
    /// light window and white on a dark one, or in its own colours when it has them.
    var logoAsset: String { "Logo-\(rawValue)" }

    /// The service's own dashboard, for "open in …" links.
    var dashboardURL: URL {
        switch self {
        case .vercel: URL(string: "https://vercel.com/dashboard")!
        case .github: URL(string: "https://github.com")!
        }
    }

    /// The bare mark as a template image, tinted to sit on its brand-colour tile.
    var glyphAsset: String { "Glyph-\(rawValue)" }

    /// The Labs flag that shows it; nil for one always shown (GitHub).
    var flag: FeatureFlag? {
        switch self {
        case .vercel: .integrationsVercel
        case .github: nil
        }
    }

    /// Looks an integration up by its pill id.
    static func forAgentId(_ id: String) -> Integration? {
        allCases.first { $0.agentId == id }
    }

    /// Keychain items that are not an island integration's credential but still
    /// belong to the app's secret set: Anthropic's and OpenAI's keys (the Assistant's
    /// and the · API harness choices', one each), and
    /// Teams' two (the access and refresh tokens of your Microsoft sign-in).
    static let auxiliaryKeychainKeys = ["anthropic-api-key", "openai-api-key",
                                        TeamsSettings.accessTokenItem, TeamsSettings.refreshTokenItem]

    /// Every Keychain item the app owns.
    static var allKeychainKeys: [String] {
        allCases.compactMap(\.keychainKey) + auxiliaryKeychainKeys
    }

    // MARK: - Retired integrations

    /// n8n and Cal.com, then Resend, Stripe and Notion, were removed. Their
    /// secrets stay in users' Keychains until this cleanup deletes them;
    /// nothing reads them any more.
    static let retiredKeychainKeys = ["n8n-api-key", "n8n-url", "calcom-api-key",
                                      "resend-api-key", "resend-from", "stripe-api-key", "notion-api-key"]
    static let retiredAgentIds: Set<String> = ["integration_n8n", "integration_calcom",
                                               "integration_resend", "integration_stripe", "integration_notion"]
    /// A new key each time integrations are retired: an install that ran the
    /// last cleanup must run this one. Rerunning an old one deletes nothing new.
    static let retiredCleanupKey = "retiredIntegrationsRemoved.2"

    /// Once per install: deletes the retired integrations' secrets and
    /// settings, and drops their pills from the saved selection.
    static func removeRetired(defaults: UserDefaults = .standard,
                              deleteKeychainItem: (String) -> Void = { Keychain.remove($0) }) {
        guard !defaults.bool(forKey: retiredCleanupKey) else { return }
        retiredKeychainKeys.forEach(deleteKeychainItem)
        defaults.removeObject(forKey: "n8nWorkflowFilter")
        if let data = defaults.data(forKey: "activeIntegrations"),
           let ids = try? JSONDecoder().decode([String].self, from: data) {
            let kept = ids.filter { !retiredAgentIds.contains($0) }
            defaults.set(try? JSONEncoder().encode(kept), forKey: "activeIntegrations")
        }
        defaults.set(true, forKey: retiredCleanupKey)
    }
}

/// Claude Code's look in Settings. It is not an `Integration` (see above), but
/// it has a pill of its own.
enum IntegrationBrand {
    /// Clawd, Claude Code's mark, from thesvg.org.
    static let claudeCodeLogo = "Logo-claude-code"
    static let claudeColorHex = "#D97757"
}
