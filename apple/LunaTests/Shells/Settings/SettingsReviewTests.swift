import Testing
import LunaCore
import Foundation
import ServiceManagement
@testable import Luna
import LunaDesign

/// Settings' smaller decisions: what is said, what is kept, what is refused.
@MainActor
struct SettingsReviewTests {
    @Test func anEmptiedAPIKeyIsRemovedNotStored() {
        let name = "SettingsReviewTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let keychain = KeychainStore(memory: [:])
        let setup = HarnessSetup(defaults: defaults, keychain: keychain)
        setup.saveKey("sk-123", for: .claude)
        #expect(keychain.get(AssistantProvider.claude.keyItem) == "sk-123")
        setup.saveKey("  \n", for: .claude)
        #expect(keychain.get(AssistantProvider.claude.keyItem) == nil && !setup.hasKey(.claude))
    }

    @Test func launchAtLoginIsOnOnlyOnceMacOSRunsIt() {
        #expect(LoginItemStatus.isOn(.enabled))
        #expect(!LoginItemStatus.isOn(.requiresApproval), "waiting for approval, it doesn't run yet")
        #expect(!LoginItemStatus.isOn(.notRegistered))
        #expect(LoginItemStatus.note(.requiresApproval)?.contains("Login Items") == true)
        #expect(LoginItemStatus.note(.enabled) == nil)
    }

    @Test func removingAHarnessNamesTheProjectsThatUseIt() {
        let recipe = HarnessRecipe(id: "user.x", name: "Mine", agent: .claudeCode, start: "{{task.brief}}")
        var a = BoardProject(name: "Luna", prefix: "LUNA"); a.harnessId = "user.x"
        var b = BoardProject(name: "Site", prefix: "SITE"); b.harnessId = "user.x"
        let c = BoardProject(name: "Other", prefix: "OTH")
        #expect(HarnessesPane.removalMessage(recipe, projects: [c]) == "No project uses it.")
        #expect(HarnessesPane.removalMessage(recipe, projects: [a, c])
            == "“Luna” starts with it. It goes back to Claude Code's built-in harness.")
        #expect(HarnessesPane.removalMessage(recipe, projects: [a, b, c])
            == "“Luna” and “Site” start with it. They go back to Claude Code's built-in harness.")
    }

    @Test func theICloudFootnoteNamesEverythingThatSyncs() {
        let line = ICloudStatus.footnote
        for part in ["focus history", "board", "comments", "labels", "desks", "writing coach", "Keep short examples", "sessions Luna ran"] {
            #expect(line.contains(part), "\(part)")
        }
        // A new model in the store is a new line in the footnote.
        #expect(LunaSchemaCurrent.models.count == 8)
    }

    @Test func anUpdaterNeverStartedSaysThisBuildCannotUpdate() {
        #expect(UpdatesStatus.footnote(mode: .on, channel: .stable, running: false).contains("can't update itself"))
        #expect(UpdatesStatus.footnote(mode: .on, channel: .stable, running: true).contains("once a day"))
        #expect(UpdatesStatus.footnote(mode: .off(.debugBuild), channel: .beta, running: false).contains("development builds"))
    }

    @Test func theSuggestionsSwitchSaysWhatItCovers() {
        #expect(BoardSettingsPane.suggestionsSubtitle.contains("acceptance criteria"))
        #expect(!BoardSettingsPane.suggestionsSubtitle.contains("labels"), "Luna suggests no labels")
        #expect(BoardSettingsPane.workdayLabel(0) == "None")
        #expect(BoardSettingsPane.workdayLabel(435) == BoardLogic.duration(minutes: 435))
    }
}
