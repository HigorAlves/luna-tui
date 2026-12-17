import Testing
@testable import LunaMachine

/// `settings/github`: the review bots the Harness handles like a collaborator.
struct GitHubSettingsTests {
    @Test func theReviewBotsAreTheListTheHarnessKeepsAndAnUnknownKeyStays() {
        #expect(GitHubSettingsValues(values: [:]).trustedBots == [])
        var v = GitHubSettingsValues(values: ["trustedBots": ["coderabbitai[bot]", "augmentcode[bot]"], "later": "kept"])
        #expect(v.trustedBots == ["coderabbitai[bot]", "augmentcode[bot]"])
        v.trustedBots = ["coderabbitai[bot]"]
        #expect(v.values["trustedBots"] == ["coderabbitai[bot]"] && v.values["later"] == "kept")
    }

    @Test func aNameIsTrimmedAndAddedOnceWhateverItsCase() {
        var v = GitHubSettingsValues(values: ["trustedBots": ["coderabbitai[bot]"]])
        v.add("  CodeRabbitAI[bot] ")
        v.add("augmentcode")
        v.add("   ")
        #expect(v.trustedBots == ["coderabbitai[bot]", "augmentcode"])
    }
}
