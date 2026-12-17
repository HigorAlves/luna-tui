import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Which engine answers the notch's chat. Auto prefers Apple whenever Apple
/// Intelligence is there; Private Cloud only takes what doesn't fit on the
/// Mac; Claude, which costs the user money, never answers unasked.
struct AssistantRouterTests {

    private func route(_ preference: AssistantPreference = .auto,
                       apple: AppleAvailability = .available,
                       privateCloud: PrivateCloudState = .available(quotaReached: false, resetDate: nil),
                       privateCloudOn: Bool = true,
                       ready: Set<AssistantProvider> = [],
                       accounts: AssistantAccounts = AssistantAccounts(),
                       fitsOnDevice: Bool = true) -> AssistantRoute {
        AssistantRouter.route(preference: preference, apple: apple, privateCloud: privateCloud,
                              privateCloudOn: privateCloudOn, ready: ready, accounts: accounts, fitsOnDevice: fitsOnDevice)
    }

    // MARK: - Auto

    @Test func autoAnswersOnTheMac() {
        #expect(route() == .engine(.onDevice, notice: nil))
    }

    @Test func autoPrefersAppleOverAClaudeKey() {
        #expect(route(ready: [.claude]) == .engine(.onDevice, notice: nil))
    }

    @Test func whatDoesNotFitGoesToPrivateCloud() {
        #expect(route(fitsOnDevice: false) == .engine(.privateCloud, notice: nil))
    }

    @Test func privateCloudOffKeepsItOnTheMac() {
        #expect(route(privateCloudOn: false, fitsOnDevice: false) == .engine(.onDevice, notice: nil))
    }

    /// macOS 26 has no Private Cloud: long text stays on the Mac, in chunks.
    @Test func noPrivateCloudOnThisSystemKeepsItOnTheMac() {
        #expect(route(privateCloud: .unsupported, fitsOnDevice: false) == .engine(.onDevice, notice: nil))
    }

    @Test func aSpentQuotaFallsBackToTheMacAndSaysSo() {
        let reset = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(route(privateCloud: .available(quotaReached: true, resetDate: reset), fitsOnDevice: false)
                == .engine(.onDevice, notice: .privateCloudQuota(resetDate: reset)))
    }

    @Test func withoutAppleAClaudeKeyAnswers() {
        #expect(route(apple: .unavailable(.appleIntelligenceNotEnabled), ready: [.claude]) == .engine(.claude, notice: nil))
    }

    @Test func withoutAppleOrAKeyNothingAnswers() {
        #expect(route(apple: .unavailable(.appleIntelligenceNotEnabled))
                == .unavailable(.apple(.appleIntelligenceNotEnabled)))
    }

    // MARK: - On this Mac only

    @Test func onThisMacOnlyNeverLeavesTheMac() {
        #expect(route(.onDevice, ready: [.claude], fitsOnDevice: false) == .engine(.onDevice, notice: nil))
        #expect(route(.onDevice, apple: .unavailable(.modelNotReady), ready: [.claude])
                == .unavailable(.apple(.modelNotReady)))
    }

    // MARK: - Claude

    @Test func claudeChosenAnswersWithAKey() {
        #expect(route(.claude, ready: [.claude]) == .engine(.claude, notice: nil))
    }

    @Test func claudeChosenWithoutAKeyAsksForOne() {
        #expect(route(.claude) == .unavailable(.notReady(.claude, .apiKey)))
    }

    @Test func claudeOnASubscriptionAsksToSignIn() {
        let accounts = AssistantAccounts(claude: .subscription)
        #expect(route(.claude, accounts: accounts) == .unavailable(.notReady(.claude, .subscription)))
    }

    // MARK: - Codex

    @Test func codexChosenAnswersWhenReady() {
        #expect(route(.codex, ready: [.codex]) == .engine(.codex, notice: nil))
        #expect(route(.codex, ready: [.claude]) == .unavailable(.notReady(.codex, .subscription)),
                "Claude being ready does not answer for Codex")
    }

    @Test func autoPrefersAppleOverCodex() {
        #expect(route(ready: [.codex]) == .engine(.onDevice, notice: nil))
    }

    @Test func withoutAppleClaudeAnswersBeforeCodex() {
        let off = AppleAvailability.unavailable(.appleIntelligenceNotEnabled)
        #expect(route(apple: off, ready: [.claude, .codex]) == .engine(.claude, notice: nil))
        #expect(route(apple: off, ready: [.codex]) == .engine(.codex, notice: nil))
    }

    @Test func onlyClaudeAndCodexLeaveTheMacUnasked() {
        #expect(!AssistantEngine.codex.isApple && !AssistantEngine.claude.isApple)
        #expect(AssistantProvider.codex.engine == .codex && AssistantProvider(engine: .codex) == .codex)
        #expect(AssistantProvider(engine: .onDevice) == nil)
    }

    // MARK: - Why nothing answers

    @Test func everyReasonSaysWhatToDo() {
        let reasons: [AssistantUnavailable] = [.apple(.deviceNotEligible), .apple(.appleIntelligenceNotEnabled),
                                               .apple(.modelNotReady), .notReady(.claude, .apiKey),
                                               .notReady(.claude, .subscription), .notReady(.codex, .apiKey),
                                               .notReady(.codex, .subscription)]
        for reason in reasons { #expect(!reason.message.isEmpty && !reason.short.isEmpty) }
        #expect(AssistantUnavailable.apple(.appleIntelligenceNotEnabled).action == .openSystemSettings)
        #expect(AssistantUnavailable.apple(.modelNotReady).action == .wait)
        #expect(AssistantUnavailable.apple(.deviceNotEligible).action == .openAssistantSettings)
        #expect(AssistantUnavailable.notReady(.codex, .subscription).action == .openAssistantSettings)
    }

    // MARK: - The user's choice

    @Test func autoIsTheDefaultAndPrivateCloudIsOn() {
        #expect(AssistantPreference.default == .auto)
        #expect(AssistantPreference.load(from: UserDefaults(suiteName: "AssistantRouterTests.\(UUID())")!) == .auto)
        #expect(AssistantPreference.allCases == [.auto, .onDevice, .claude, .codex])
    }
}

/// The choice is kept under the keys every later build reads.
struct AssistantPreferenceTests {
    @Test func aSavedChoiceIsRead() {
        let defaults = UserDefaults(suiteName: "AssistantPreferenceTests.\(UUID())")!
        defaults.set("onDevice", forKey: "assistantEngine")
        #expect(AssistantPreference.load(from: defaults) == .onDevice)
        defaults.set("gone", forKey: "assistantEngine")
        #expect(AssistantPreference.load(from: defaults) == .auto)
    }

    @Test func claudeKeepsItsKeyAndCodexItsSubscriptionUntilChanged() {
        let defaults = UserDefaults(suiteName: "AssistantPreferenceTests.\(UUID())")!
        #expect(AssistantAccounts.load(from: defaults) == AssistantAccounts(claude: .apiKey, codex: .subscription))
        let changed = AssistantAccounts(claude: .subscription, codex: .apiKey)
        defaults.set(try? JSONEncoder().encode(changed), forKey: "assistantAccounts")
        #expect(AssistantAccounts.load(from: defaults) == changed)
        #expect(changed[.claude] == .subscription && changed[.codex] == .apiKey)
    }

    @MainActor @Test func privateCloudIsOnUntilTurnedOff() {
        #expect(Preference.privateCloud.rawValue == "privateCloud")
        #expect(IslandState.shared.usePrivateCloud == (Preference.privateCloud.read(Bool.self) ?? true))
    }
}
