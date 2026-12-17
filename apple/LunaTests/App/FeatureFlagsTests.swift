import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// The flags themselves: their keys, and every one shipping off. The machine, its areas and the board have none:
/// the machine connection runs when a machine is set up.
struct FeatureFlagTests {
    @Test func theFlagsAreTheFiveWeShipOff() {
        #expect(FeatureFlag.allCases.map(\.rawValue) == [
            "onboarding", "sessionTools",
            "integrations.teams", "integrations.vercel",
            "billing.api",
        ])
    }

    @Test func everyFlagShipsOff() {
        #expect(FeatureFlag.allCases.allSatisfy { !$0.defaultOn })
    }

    /// The Labs pane draws one section per group, in this order.
    @Test func theGroupsFollowTheKeysPrefixes() {
        #expect(FeatureFlag.Group.allCases == [.app, .integrations, .billing])
        #expect(FeatureFlag.Group.integrations.flags == [.integrationsTeams, .integrationsVercel])
        #expect(FeatureFlag.Group.billing.flags == [.billingAPI])
        #expect(FeatureFlag.Group.app.flags == [.onboarding, .sessionsPro])
        for flag in FeatureFlag.allCases where flag.rawValue.contains(".") {
            #expect(flag.rawValue.hasPrefix(flag.group.rawValue + "."))
        }
    }

    @Test func everyFlagSaysWhatItHides() {
        for flag in FeatureFlag.allCases {
            #expect(!flag.title.isEmpty)
            #expect(!flag.summary.isEmpty)
        }
    }

    /// Session tools covers every stack it gates, the coordinator and Live pages too (docs/notch/SESSION-ROADMAP.md).
    @Test func sessionToolsSaysWhatItCovers() {
        let words = FeatureFlag.sessionsPro.summary
        for part in ["find", "Previous", "worktree", "questions", "autopilot", "coordinators", "Live pages"] {
            #expect(words.contains(part), "\(part)")
        }
    }
}

/// What the user turned on, kept per Mac; never the test host's own defaults.
@MainActor
struct FeatureFlagsStoreTests {
    private func defaults() -> UserDefaults {
        let suite = "FeatureFlagsStoreTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)
        return d
    }

    @Test func aFreshStoreHasEveryFlagAtItsDefault() {
        let store = FeatureFlags(defaults: defaults())
        for flag in FeatureFlag.allCases { #expect(store.isOn(flag) == flag.defaultOn) }
        #expect(!store.labsUnlocked)
        #expect(store.changedCount == 0)
    }

    @Test func aFlagTurnedOnIsKeptAcrossLaunches() {
        let d = defaults()
        FeatureFlags(defaults: d).set(.integrationsTeams, on: true)
        let again = FeatureFlags(defaults: d)
        #expect(again.isOn(.integrationsTeams))
        #expect(!again.isOn(.billingAPI))
        #expect(again.changedCount == 1)
    }

    /// Set back to its default, a flag keeps no override: flipping the default later reaches it.
    @Test func aFlagSetBackToItsDefaultForgetsTheOverride() {
        let d = defaults()
        let store = FeatureFlags(defaults: d)
        store.set(.integrationsTeams, on: true)
        store.set(.integrationsTeams, on: false)
        #expect(store.overrides.isEmpty)
        #expect(FeatureFlags(defaults: d).overrides.isEmpty)
    }

    @Test func resetPutsEveryFlagBack() {
        let d = defaults()
        let store = FeatureFlags(defaults: d)
        store.set(.integrationsTeams, on: true)
        store.set(.billingAPI, on: true)
        store.reset()
        #expect(store.changedCount == 0)
        #expect(!FeatureFlags(defaults: d).isOn(.integrationsTeams))
    }

    /// A flag a later build removed is dropped as read, never shown or kept.
    @Test func aRemovedFlagsKeyIsIgnored() throws {
        let d = defaults()
        d.set(try JSONEncoder().encode(["integrations.gone": true, "board": true, "machine.tickets": true, "integrations.git": true, "integrations.teams": true]), forKey: FeatureFlags.overridesKey)
        let store = FeatureFlags(defaults: d)
        #expect(store.overrides == ["integrations.teams": true], "the board's, the machine's and the local clients' flags are gone")
    }

    @Test func labsStaysUnlockedUntilHidden() {
        let d = defaults()
        FeatureFlags(defaults: d).unlockLabs()
        let store = FeatureFlags(defaults: d)
        #expect(store.labsUnlocked)
        store.hideLabs()
        #expect(!FeatureFlags(defaults: d).labsUnlocked)
    }

    /// Hiding Labs hides the pane; what was turned on stays on.
    @Test func hidingLabsKeepsTheFlags() {
        let store = FeatureFlags(defaults: defaults())
        store.unlockLabs()
        store.set(.integrationsTeams, on: true)
        store.hideLabs()
        #expect(store.isOn(.integrationsTeams))
    }

    /// An engine hears its own flag change, once per change, and nothing for another's.
    @Test func aListenerHearsItsFlagChange() {
        let store = FeatureFlags(defaults: defaults())
        var heard: [Bool] = []
        store.onChange(of: .integrationsTeams) { heard.append($0) }
        store.set(.integrationsTeams, on: true)
        store.set(.integrationsTeams, on: true)
        store.set(.billingAPI, on: true)
        store.reset()
        #expect(heard == [true, false])
    }

    /// The test host's shared store: every flag on, so suites and snapshots see every feature.
    @Test func theTestHostSeesEveryFeature() {
        let store = FeatureFlags(defaults: nil, allOn: true)
        #expect(FeatureFlag.allCases.allSatisfy(store.isOn))
        store.set(.integrationsTeams, on: false)
        #expect(!store.isOn(.integrationsTeams))
    }

    /// The test host's store has no defaults: it reads defaults and writes nothing.
    @Test func withoutDefaultsNothingIsKept() {
        let store = FeatureFlags(defaults: nil)
        store.set(.integrationsTeams, on: true)
        #expect(store.isOn(.integrationsTeams))
        #expect(!FeatureFlags(defaults: nil).isOn(.integrationsTeams))
    }
}

/// Ten taps on About's logo, each within a moment of the last, unlock Labs.
struct LabsUnlockTests {
    private let start = Date(timeIntervalSinceReferenceDate: 1_000)

    private func tap(_ unlock: inout LabsUnlock, times: Int, every gap: TimeInterval = 0.3, from: Date) -> [LabsUnlock.Outcome] {
        (0..<times).map { unlock.tap(at: from.addingTimeInterval(Double($0) * gap)) }
    }

    @Test func tenQuickTapsUnlock() {
        var unlock = LabsUnlock()
        let outcomes = tap(&unlock, times: 10, from: start)
        #expect(outcomes.last == .unlocked)
        #expect(outcomes.dropLast().allSatisfy { $0 != .unlocked })
    }

    /// The last three taps say how many are left, as Android's build number does.
    @Test func theLastTapsCountDown() {
        var unlock = LabsUnlock()
        let outcomes = tap(&unlock, times: 10, from: start)
        #expect(Array(outcomes.prefix(6)) == Array(repeating: .counting, count: 6))
        #expect(Array(outcomes[6...8]) == [.remaining(3), .remaining(2), .remaining(1)])
    }

    @Test func aPauseStartsTheCountOver() {
        var unlock = LabsUnlock()
        _ = tap(&unlock, times: 9, from: start)
        let late = start.addingTimeInterval(9 * 0.3 + LabsUnlock.window + 0.1)
        #expect(unlock.tap(at: late) == .counting)
        #expect(unlock.count == 1)
    }

    @Test func afterUnlockingTheCountStartsOver() {
        var unlock = LabsUnlock()
        _ = tap(&unlock, times: 10, from: start)
        #expect(unlock.count == 0)
    }
}
