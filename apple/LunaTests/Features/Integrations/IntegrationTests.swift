import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Guards the `Integration` enum against the drift it was created to prevent:
/// the pill list and the toggle list used to be two hand-maintained arrays that
/// had to agree, and every keychain key was a raw literal in four places.
struct IntegrationTests {

    @Test func vercelAndGitHubAreTheIntegrations() {
        #expect(Integration.allCases == [.vercel, .github])
    }

    @Test func everyIntegrationHasANonEmptyIdentity() {
        for i in Integration.allCases {
            #expect(i.displayName.isEmpty == false)
            #expect(i.brandColorHex.hasPrefix("#") && i.pillColorHex.hasPrefix("#"))
            #expect(i.agentId.hasPrefix("integration_"))
        }
    }

    @Test func keychainKeysAreFrozenAndGitHubHasNone() {
        // These exact strings are what is already stored in users' Keychains.
        // Changing one orphans the item, so they are pinned here deliberately.
        #expect(Integration.vercel.keychainKey == "vercel-token", "NOT vercel-api-key")
        #expect(Integration.github.keychainKey == nil, "GitHub is the machine's: no token of Luna's, and the old item is never read")
        #expect(Integration.allKeychainKeys.contains("vercel-token") && !Integration.allKeychainKeys.contains("github-token"))
    }

    @Test func theToggleListCannotDriftFromTheCaseList() {
        #expect(Set(AgentTask.toggleableIntegrationIds) == Set(Integration.allCases.map(\.agentId)))
    }

    @Test func claudeCodeIsNotAToggleableIntegration() {
        #expect(AgentTask.toggleableIntegrationIds.contains("integration_claude") == false)
        #expect(Integration.forAgentId("integration_claude") == nil)
    }

    @Test func lookupByAgentIdRoundTrips() {
        for i in Integration.allCases {
            #expect(Integration.forAgentId(i.agentId) == i)
        }
        #expect(Integration.forAgentId("nonsense") == nil)
    }

    @Test func allKeychainKeysCoversTheIntegrationsPlusTheAuxiliaryItems() {
        let all = Set(Integration.allKeychainKeys)
        #expect(all == ["vercel-token", "anthropic-api-key", "openai-api-key",
                        "teams-access-token", "teams-refresh-token"])
    }

    // MARK: - Retired integrations

    /// n8n and Cal.com were removed. Their secrets are still in users'
    /// Keychains; nothing reads them any more, so they go.
    @Test func retiredIntegrationsLeaveNoSecretsBehind() {
        #expect(Set(Integration.retiredKeychainKeys) == ["n8n-api-key", "n8n-url", "calcom-api-key",
                                                       "resend-api-key", "resend-from", "stripe-api-key", "notion-api-key"])
        #expect(Set(Integration.allKeychainKeys).isDisjoint(with: Integration.retiredKeychainKeys))
    }

    @Test func cleanupDeletesRetiredSecretsAndSettings() {
        let suite = "IntegrationTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.set(Data(), forKey: "n8nWorkflowFilter")
        defaults.set(try! JSONEncoder().encode(["integration_vercel", "integration_n8n", "integration_resend", "integration_stripe", "integration_notion"]),
                     forKey: "activeIntegrations")
        var deleted: [String] = []

        Integration.removeRetired(defaults: defaults) { deleted.append($0) }

        #expect(Set(deleted) == Set(Integration.retiredKeychainKeys))
        #expect(defaults.object(forKey: "n8nWorkflowFilter") == nil)
        let active = try! JSONDecoder().decode([String].self, from: defaults.data(forKey: "activeIntegrations")!)
        #expect(active == ["integration_vercel"])
        #expect(defaults.bool(forKey: Integration.retiredCleanupKey))

        deleted = []
        Integration.removeRetired(defaults: defaults) { deleted.append($0) }
        #expect(deleted.isEmpty, "runs once")
        defaults.removePersistentDomain(forName: suite)
    }
}
