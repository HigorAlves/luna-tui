import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Git's list and its ways in: why GitHub can't be read and what fixes it,
/// searches cut at a page, a row as VoiceOver hears it, the menu's word on
/// how old GitHub's reasons are, and Git asked for while the window was closed.
@MainActor
@Suite(.serialized, .tags(.serial))
struct GitListTests {
    private typealias T = GitInboxTests

    // MARK: GitHub can't be read

    @Test func theOfflineCardSaysWhyAndWhatFixesIt() {
        #expect(GitOffline.kind(error: nil, read: true) == nil, "read, and nothing went wrong")
        #expect(GitOffline.kind(error: nil, read: false) == .unread)
        #expect(GitOffline.kind(error: "", read: false) == .unread)
        #expect(GitOffline.kind(error: "GitHub rejected the token (401)", read: true) == .failed("GitHub rejected the token (401)"))
        #expect(GitOffline.failed("API error 502").reason == "API error 502." && GitOffline.failed("x").command == nil)
        #expect(GitOffline.failed("x").opensSettings, "a refused account is replaced in Settings → Integrations → GitHub")
        #expect(GitOffline.machineDown("It isn't running.").command == "pnpm start" && !GitOffline.machineDown("x").opensSettings)
        #expect(GitOffline.unread.title == "GitHub can't be read" && GitOffline.unread.reason == "GitHub hasn't been read yet.")
        #expect(GitOfflineCard.line(reason: GitOffline.machineDown("The Luna machine isn't running.").reason, readAgo: "2 h")
                == "The Luna machine isn't running. The list shows what was read 2 h ago.")
    }

    // MARK: Searches cut at a page

    @Test func aSearchCutAtAPageSaysHowManyOfHowMany() {
        let mine = (1...20).map { T.pr($0) }, asked = (21...40).map { T.pr($0, author: "them") }
        let snapshot = GitHubSnapshot(login: "me", myPullRequests: mine, myPullRequestCount: 31,
                                      reviewRequests: asked, reviewRequestCount: 25)
        #expect(GitListView.capped(snapshot, view: .needsYou) == ("20 of 25", "20 of 31"))
        #expect(GitListView.capped(snapshot, view: .split(.reviewRequested)) == ("20 of 25", nil))
        #expect(GitListView.capped(snapshot, view: .split(.ciFailed)) == (nil, "20 of 31"))
        #expect(GitListView.capped(snapshot, view: .repository("o/a")) == (nil, nil), "the totals are every repository's")
        #expect(GitListView.capped(nil, view: .needsYou) == (nil, nil))
    }

    // MARK: A row, as VoiceOver hears it

    @Test func aRowReadsItsColumnsAndOffersTheActionsThatCanRun() {
        let red = T.machinePull(T.pr(28, repo: "o/luna-notch", checks: T.red, hoursAgo: 24),
                                blockers: [.answerThreads: "no unresolved threads", .review: "review is for other people's PRs", .merge: "a check is red"])
        #expect(GitPullRow.accessibilityLabel(red, now: T.now)
                == "luna-notch #28, PR 28, by you, A check failed, lint failed · 1/2, Checked out, waiting 1 d")
        #expect(GitPullRow.accessibleActions(red, directBuild: true) == [.fixCI, .close, .openOnGitHub],
                "the menu's that can run: not Answer threads, Review or Merge")
        #expect(GitPullRow.accessibleActions(red, directBuild: false) == [.openOnGitHub])

        let theirs = T.machinePull(T.pr(212, repo: "o/pandacode", author: "mkato"), asked: true,
                                   blockers: [.fixCI: "no checkout", .answerThreads: "no checkout", .review: "no checkout", .close: "closing is for your own PRs"],
                                   needsClone: [.review], checkout: nil)
        #expect(GitPullRow.accessibilityLabel(theirs, now: T.now).contains("by mkato"))
        #expect(GitPullRow.accessibilityLabel(theirs, now: T.now).contains("No checkout"))
        #expect(GitPullRow.accessibleActions(theirs, directBuild: true) == [.review, .merge, .openOnGitHub], "a clone first, then the review")
        let working = T.machinePull(T.pr(212, repo: "o/pandacode", author: "mkato"), asked: true, job: .init(id: "t1", state: "reviewing", action: .review))
        #expect(GitPullRow.accessibilityLabel(working, now: T.now).contains(GitAction.review.working), "the machine's task on it")
    }

    // MARK: How old GitHub's word is

    @Test func anActionThatIsOffSaysWhenGitHubWasRead() {
        let red = T.machinePull(T.pr(28, checks: T.red), blockers: [.merge: "a check is red"])
        #expect(GitActionRow.help(red, .merge, readAt: T.now.addingTimeInterval(-120), now: T.now)
                == "Off: " + (GitInbox.blocker(red, .merge) ?? "") + " (GitHub read 2 m ago)")
        #expect(GitActionRow.help(red, .merge, readAt: nil, now: T.now) == "Off: " + (GitInbox.blocker(red, .merge) ?? ""))
        #expect(GitActionRow.help(red, .fixCI, readAt: T.now, now: T.now) == GitAction.fixCI.title, "one that can run says what it is")
    }

    // MARK: Git asked for while the window was closed

    @Test func gitAskedForIsKeptUntilTheWindowShowsIt() {
        let nav = BoardNavigator()
        let git = GitStore.shared
        defer { git.view = .needsYou; git.selected = nil }
        #expect(!nav.takeGit())
        let asks = nav.gitAsks
        nav.showGit(.split(.reviewRequested))
        #expect(nav.gitAsks == asks + 1 && nav.gitPending, "the window up switches on the bump")
        #expect(nav.takeGit(), "a window built afresh reads it as it appears")
        #expect(!nav.takeGit(), "and takes it: it is shown once")

        nav.showGit()
        nav.show(task: UUID())
        #expect(!nav.takeGit(), "asked for the board after: the board wins")
        nav.showGit()
        nav.showToday()
        #expect(!nav.takeGit())
    }

    @Test func theWindowOpensOnWhatWasAskedLast() {
        #expect(AgentsView.openingMode(.board, board: false, git: true) == .git, "built afresh on the board, Git asked for")
        #expect(AgentsView.openingMode(.board, board: true, git: true) == .git, "Git was asked after: the board's asks clear it")
        #expect(AgentsView.openingMode(.git, board: true, git: false) == .board)
        #expect(AgentsView.openingMode(.sessions, board: false, git: false) == .sessions)
    }
}

/// A number in a SwiftUI literal (`Text("#\(n)")`) is formatted for the
/// locale: pull request 2259 reads "#2.259" in Brazil. A reference is never
/// grouped, so none is written that way.
@Suite struct ReferenceNumberTests {
    @Test func noPullRequestNumberIsWrittenInALocalizedLiteral() throws {
        let literal = try NSRegularExpression(pattern: #"(Text|Button|Label)\("[^"]*#\\\("#)
        let found = try LunaSources.all().flatMap { file in
            file.code.filter { line in
                literal.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)) != nil
            }.map { "\(file.name): \($0.trimmingCharacters(in: .whitespaces))" }
        }
        #expect(found.isEmpty, "Use Text(verbatim:) or a String: \(found)")
    }
}
