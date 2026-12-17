import Testing
import Foundation
import CoreGraphics
@testable import Luna
import LunaCore
import LunaDesign

/// The first-run window's decisions: where it is, what it keeps, when it opens.
@Suite struct OnboardingTests {
    private func suite() -> UserDefaults {
        let name = "OnboardingTests.\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    @Test func theFlowWalksFiveStepsAndStopsAtTheEnds() {
        var flow = OnboardingFlow()
        #expect(flow.step == .welcome && !flow.canGoBack && flow.canSkip && flow.position == 1)
        flow.back()
        #expect(flow.step == .welcome, "no step before the first")
        var seen: [OnboardingStep] = [flow.step]
        while !flow.isLast { flow.next(); seen.append(flow.step) }
        #expect(seen == OnboardingStep.allCases && flow.position == OnboardingFlow.count)
        flow.next()
        #expect(flow.step == .done, "no step after the last")
        #expect(flow.canGoBack && !flow.canSkip, "skipping is the first step's, past it the user is in")
        flow.back()
        #expect(flow.step == .permissions)
    }

    @Test func whatIsKeptSurvivesAndAStaleStepIsTheWelcome() {
        let d = suite()
        let record = OnboardingRecord(defaults: d)
        #expect(record.outcome == nil && record.step == .welcome)
        record.step = .agents
        record.outcome = .skipped
        let again = OnboardingRecord(defaults: d)
        #expect(again.outcome == .skipped && again.step == .agents)
        d.set(99, forKey: OnboardingRecord.stepKey)
        d.set("nonsense", forKey: OnboardingRecord.outcomeKey)
        #expect(again.step == .welcome && again.outcome == nil)
    }

    @Test func theTestHostKeepsNothing() {
        let record = OnboardingRecord.live
        #expect(record.defaults == nil && record.outcome == nil)
        record.outcome = .completed
        #expect(record.outcome == nil)
    }

    @Test func itOpensByItselfOnlyOnceOnlyWhenNewAndOnlyWithTheFlag() {
        func shows(_ outcome: OnboardingOutcome? = nil, existing: Bool = false, flag: Bool = true, host: Bool = false) -> Bool {
            OnboardingRecord.showsAtLaunch(outcome: outcome, existingInstall: existing, flagOn: flag, testHost: host)
        }
        #expect(shows())
        #expect(!shows(flag: false), "off, as if never set up")
        #expect(!shows(host: true))
        #expect(!shows(existing: true), "an install with settings is never greeted")
        for outcome in [OnboardingOutcome.completed, .skipped, .existing] { #expect(!shows(outcome)) }
    }

    @Test func anInstallWithAnySettingIsNotNew() {
        #expect(!OnboardingRecord.isExistingInstall(keys: []))
        #expect(!OnboardingRecord.isExistingInstall(keys: [Preference.deviceId.rawValue, "NSWindow Frame LunaAgents"]),
                "what Luna writes by itself says nothing")
        #expect(OnboardingRecord.isExistingInstall(keys: [Preference.agentsFontSize.rawValue]))
        #expect(OnboardingRecord.isExistingInstall(keys: [Preference.assistantEngine.rawValue, "x"]))
    }

    @Test func permissionsAreSaidAsCounts() {
        #expect(OnboardingPermissions(granted: []).summary == "None granted yet")
        #expect(OnboardingPermissions(granted: [.calendar]).summary == "1 of 3 granted")
        let all = OnboardingPermissions(granted: Set(OnboardingPermission.allCases))
        #expect(all.summary == "3 of 3 granted" && all.allGranted)
        #expect(OnboardingPermission.allCases.allSatisfy { !$0.why.isEmpty && !$0.title.isEmpty })
    }

    @Test func onlyWhatLunaUsesIsAsked() {
        // Luna posts no notifications and records no screen: neither is a row.
        #expect(OnboardingPermission.allCases.map(\.title) == ["Accessibility", "Calendar", "Microphone & Speech"])
    }

    @Test func theOnboardingFlagIsOffUntilShipped() {
        #expect(!FeatureFlag.onboarding.defaultOn)
        #expect(FeatureFlag.onboarding.group == .app)
    }
}

#if !APPSTORE
/// The helper panel beside System Settings stays inside the screen.
@Suite struct HandoffPlacementTests {
    private let screen = CGRect(x: 0, y: 0, width: 1600, height: 1000)
    private let size = CGSize(width: 250, height: 64)

    @Test func itGoesUnderTheWindowCentredOnIt() {
        let settings = CGRect(x: 500, y: 300, width: 700, height: 500)
        let f = HandoffPlacement.frame(settings: settings, screen: screen, size: size)
        #expect(f.midX == settings.midX && f.maxY == settings.minY - HandoffPlacement.margin)
    }

    @Test func withNoRoomUnderItGoesBesideIt() {
        let settings = CGRect(x: 300, y: 20, width: 700, height: 500)
        let f = HandoffPlacement.frame(settings: settings, screen: screen, size: size)
        #expect(f.minX == settings.maxX + HandoffPlacement.margin)
        #expect(f.midY == settings.midY)
    }

    @Test func withTheWindowNotFoundYetItWaitsInTheBottomCorner() {
        let f = HandoffPlacement.frame(settings: nil, screen: screen, size: size)
        #expect(f.maxX == screen.maxX - 24 && f.minY == screen.minY + 80)
    }

    @Test func itNeverLeavesTheScreen() {
        for settings in [CGRect(x: 1400, y: 50, width: 400, height: 900), CGRect(x: -200, y: 700, width: 500, height: 400), nil] {
            let f = HandoffPlacement.frame(settings: settings, screen: screen, size: size)
            #expect(screen.contains(f))
        }
    }
}
#endif

#if !APPSTORE
/// The last step's "Set up later" offers each pane once.
struct DoneStepTests {
    @Test func setUpLaterHasNoDuplicates() {
        #expect(Set(DoneStep.setUpLater).count == DoneStep.setUpLater.count)
        #expect(DoneStep.setUpLater == [.machine, .teams])
    }
}
#endif
