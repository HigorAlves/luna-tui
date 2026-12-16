import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// Saved prompts under `/`, their placeholders filled from the session.
struct SnippetsTests {
    @Test func aProjectsSnippetsComeFirst() {
        let every = PromptSnippet(name: "Review", text: "Review the diff")
        let own = PromptSnippet(name: "Ship", text: "Ship {ticket}", folder: "/w/luna")
        let other = PromptSnippet(name: "Other", text: "x", folder: "/w/other")
        #expect(Snippets.offered([every, own, other], folder: URL(fileURLWithPath: "/w/luna")).map(\.name) == ["Ship", "Review"])
        #expect(Snippets.offered([every, own], folder: nil).map(\.name) == ["Review"])
    }

    @Test func placeholdersAreFilledFromTheSession() {
        let values = Snippets.values(ticket: "LUNA-14", title: "Hook state", branch: "feat/x",
                                     pr: URL(string: "https://github.com/o/r/pull/9"), folder: URL(fileURLWithPath: "/w/luna"))
        #expect(Snippets.fill("Fix {ticket} ({ticket.title}) on {branch}, PR {pr} in {folder}", values)
                == "Fix LUNA-14 (Hook state) on feat/x, PR https://github.com/o/r/pull/9 in luna")
        #expect(Snippets.fill("on {branch}", Snippets.values(ticket: nil, title: nil, branch: nil, pr: nil, folder: nil)) == "on {branch}",
                "an empty value is left for the user")
    }

    @Test func unknownPlaceholdersAreNamedAndCommandsAreSlugs() {
        #expect(Snippets.unknown("Fix {ticket} and {selection}") == ["selection"])
        #expect(Snippets.command(PromptSnippet(name: "Fix the check!", text: "")) == "fix-the-check")
    }
}
