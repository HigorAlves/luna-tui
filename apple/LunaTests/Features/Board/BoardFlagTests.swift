import Foundation
import Testing
@testable import Luna
import LunaCore
import LunaDesign

/// With no machine the notch's and the board's routes into the window open the pull request on GitHub.
@MainActor
struct BoardNavigatorFlagTests {
    private func navigator(machine: Bool) -> (BoardNavigator, () -> [URL]) {
        let nav = BoardNavigator()
        var opened: [URL] = []
        nav.hasMachine = { machine }
        nav.openOnGitHub = { opened.append($0) }
        return (nav, { opened })
    }

    @Test func noMachineOpensThePullRequestOnGitHub() {
        let (nav, opened) = navigator(machine: false)
        let url = URL(string: "https://github.com/acme/luna/pull/7")!
        let gitAsks = nav.gitAsks
        #expect(!nav.show(pullRequest: url))
        nav.open(pullRequest: url)
        nav.showGit(.needsYou, pick: url)
        nav.showGit(.needsYou)
        #expect(nav.gitAsks == gitAsks)
        #expect(opened() == [url, url])
    }
}
