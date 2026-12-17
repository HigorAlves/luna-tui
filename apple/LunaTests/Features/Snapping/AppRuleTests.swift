import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// An app rule places an app's new windows once: every new window, or only the
/// first one after the app launches.
@Suite
struct AppRuleTests {

    private func rule(_ bundle: String, _ when: AppRule.When, _ id: SnapCommand.ID = .left) -> AppRule {
        let frame = SnapCommand.defaults.first { $0.id == id }!.target
        return AppRule(bundleId: bundle, appName: bundle, target: .init(frame: frame, command: id),
                       display: .windowsOwn, when: when)
    }

    // MARK: - Matching

    @Test func everyNewWindowMatchesEveryWindow() {
        let rules = [rule("com.apple.Terminal", .everyNewWindow)]
        #expect(AppRules.match(rules, bundleId: "com.apple.Terminal", firstWindowSinceLaunch: true) == rules[0])
        #expect(AppRules.match(rules, bundleId: "com.apple.Terminal", firstWindowSinceLaunch: false) == rules[0])
    }

    @Test func firstWindowMatchesOnlyTheFirstSinceLaunch() {
        let rules = [rule("com.apple.Safari", .firstWindow)]
        #expect(AppRules.match(rules, bundleId: "com.apple.Safari", firstWindowSinceLaunch: true) == rules[0])
        #expect(AppRules.match(rules, bundleId: "com.apple.Safari", firstWindowSinceLaunch: false) == nil)
    }

    @Test func anAppWithNoRuleMatchesNothing() {
        let rules = [rule("com.apple.Safari", .everyNewWindow)]
        #expect(AppRules.match(rules, bundleId: "com.apple.Notes", firstWindowSinceLaunch: true) == nil)
        #expect(AppRules.match([], bundleId: "com.apple.Notes", firstWindowSinceLaunch: true) == nil)
    }

    @Test func theLastRuleAddedForAnAppWins() {
        let older = rule("com.apple.Terminal", .everyNewWindow, .left)
        let newer = rule("com.apple.Terminal", .everyNewWindow, .rightThird)
        #expect(AppRules.match([older, newer], bundleId: "com.apple.Terminal", firstWindowSinceLaunch: true) == newer)
    }

    /// The newest rule decides on its own: an older every-window rule does not
    /// come back for the windows a newer first-window rule passes over.
    @Test func theLastRuleDecidesEvenWhenItSaysNo() {
        let older = rule("com.apple.Terminal", .everyNewWindow, .left)
        let newer = rule("com.apple.Terminal", .firstWindow, .rightThird)
        #expect(AppRules.match([older, newer], bundleId: "com.apple.Terminal", firstWindowSinceLaunch: false) == nil)
    }

    // MARK: - Saving

    @Test func aRuleRoundTripsThroughJSON() throws {
        let rules = [
            rule("com.apple.Terminal", .everyNewWindow, .rightThird),
            AppRule(bundleId: "com.apple.Safari", appName: "Safari",
                    target: .init(frame: GridFrame(col: 2, row: 1, cols: 10, rows: 10), command: nil),
                    display: .named("Studio Display"), when: .firstWindow),
        ]
        let back = try JSONDecoder().decode([AppRule].self, from: JSONEncoder().encode(rules))
        #expect(back == rules)
    }
}
