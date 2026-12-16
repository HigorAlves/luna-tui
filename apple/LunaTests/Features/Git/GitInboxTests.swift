import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Git's inbox, ported from luna-tui (machine/src/domain/pull-request.ts and
/// board/src/pulls.rs): the checks rolled up, the one group each pull request
/// lands in, oldest first, what each action may do and why not, in its words.
struct GitInboxTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func run(_ name: String, _ status: String, _ conclusion: String?) -> GitHubCheck {
        .run(name: name, status: status, conclusion: conclusion, url: nil)
    }
    static let green = [run("build", "COMPLETED", "SUCCESS"), run("test", "COMPLETED", "SUCCESS")]
    static let red = [run("build", "COMPLETED", "SUCCESS"), run("lint", "COMPLETED", "FAILURE")]
    static let running = [run("build", "IN_PROGRESS", nil)]

    /// A pull request of "me" in o/a, green and mergeable unless told otherwise.
    static func pr(_ n: Int = 12, repo: String = "o/a", author: String = "me", checks: [GitHubCheck] = green,
                   review: GitHubPullRequest.Review = .none, draft: Bool = false, mergeable: GitHubPullRequest.Mergeable = "MERGEABLE",
                   mergeState: GitHubPullRequest.MergeState = "UNKNOWN", threads: Int = 0, fork: Bool = false, hoursAgo: Double = 1) -> GitHubPullRequest {
        var p = GitHubPullRequest(repository: repo, number: n, title: "PR \(n)", url: URL(string: "https://github.com/\(repo)/pull/\(n)")!,
                                  author: author, branch: "feat/x", isDraft: draft, updatedAt: now.addingTimeInterval(-hoursAgo * 3600),
                                  checks: .none, review: review, hasConflicts: mergeable == "CONFLICTING")
        p.base = "main"; p.mergeable = mergeable; p.mergeState = mergeState
        p.checkList = checks; p.unresolvedThreads = threads; p.fromFork = fork
        return p
    }

    static func pull(_ pr: GitHubPullRequest, asked: Bool = false, checkout: Bool = true) -> GitPull {
        GitPull(pr: pr, mine: pr.author == "me", reviewRequested: asked, checks: GitChecks.of(pr),
                checkout: checkout ? URL(fileURLWithPath: "/r/a") : nil)
    }

    /// A pull request as the machine read it: its group left to the rules, `blockers` its refusals, `needsClone` the actions only a clone lacks.
    static func machinePull(_ pr: GitHubPullRequest, asked: Bool = false, blockers: [GitAction: String] = [:], needsClone: Set<GitAction> = [],
                            checkout: URL? = URL(fileURLWithPath: "/r/a"), job: MachinePullFacts.Job? = nil) -> GitPull {
        var read = pr
        read.machine = MachinePullFacts(split: nil, blockers: blockers, needsClone: needsClone, checkout: checkout, job: job)
        return GitPull(pr: read, mine: pr.author == "me", reviewRequested: asked, checks: GitChecks.of(pr), checkout: checkout)
    }

    private func split(_ pr: GitHubPullRequest, asked: Bool = false) -> GitSplit { Self.pull(pr, asked: asked).split }

    // MARK: Checks

    @Test func checkRunsAndStatusesCountAlikeAndKeepTheFailedOnes() {
        let list: [GitHubCheck] = [Self.run("build", "COMPLETED", "SUCCESS"),
                                   .status(context: "lint", state: "FAILURE", url: nil),
                                   Self.run("e2e", "QUEUED", nil)]
        let c = GitChecks.summarize(list)
        #expect(c.state == .failure && c.passed == 1 && c.total == 3)
        #expect(c.failed.map(\.name) == ["lint"] && c.all.map(\.state) == ["SUCCESS", "FAILURE", "QUEUED"])
        #expect(GitChecks.summarize(Self.green).state == .success)
        #expect(GitChecks.summarize(Self.running).state == .pending)
        #expect(GitChecks.summarize([]) == GitChecks(state: .none, passed: 0, total: 0, failed: [], all: []))
        #expect(GitChecks.summarize([Self.run("docs", "COMPLETED", "SKIPPED")]).state == .success, "skipped passes")
        for failed in ["FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE"] {
            #expect(Self.run("x", "COMPLETED", failed).verdict == .failed, "\(failed)")
        }
        #expect(GitHubCheck.status(context: "ci", state: "ERROR", url: nil).verdict == .failed)
        #expect(GitHubCheck.status(context: "ci", state: "EXPECTED", url: nil).verdict == .pending)
    }

    @Test func withNoListTheRollupAloneSaysHowTheChecksAre() {
        var p = Self.pr(checks: [])
        p = GitHubPullRequest(repository: p.repository, number: 1, title: "t", url: p.url, author: "me", branch: "b", isDraft: false,
                              updatedAt: Self.now, checks: .failing, review: .none, hasConflicts: false)
        #expect(GitChecks.of(p).state == .failure && GitChecks.of(p).total == 0)
    }

    // MARK: Splits

    @Test func aTeammatesPullRequestAskingForYourReviewIsReviewRequestedEvenRedOrADraft() {
        #expect(split(Self.pr(author: "them"), asked: true) == .reviewRequested)
        #expect(split(Self.pr(author: "them", checks: Self.red), asked: true) == .reviewRequested)
        #expect(split(Self.pr(author: "them", draft: true), asked: true) == .reviewRequested)
        #expect(split(Self.pr(author: "them")) == .mine, "luna-tui's: a teammate's not asking you is nothing")
    }

    @Test func yoursRunCIFailedThenChangesRequestedThenReadyThenCIRunningThenMine() {
        #expect(split(Self.pr(checks: Self.red, review: .changesRequested)) == .ciFailed)
        #expect(split(Self.pr(review: .changesRequested)) == .changesRequested)
        #expect(split(Self.pr(review: .approved, threads: 1)) == .changesRequested)
        #expect(split(Self.pr(review: .approved)) == .readyToMerge)
        #expect(split(Self.pr(checks: [], review: .approved)) == .readyToMerge, "no checks is green")
        #expect(split(Self.pr(review: .approved, mergeable: "CONFLICTING")) == .mine)
        #expect(split(Self.pr(checks: Self.running, review: .approved)) == .ciRunning)
        #expect(split(Self.pr(review: .required)) == .mine)
    }

    @Test func aRepoThatAsksForNoReviewHasNoDecisionGreenAndMergeableIsReady() {
        #expect(split(Self.pr()) == .readyToMerge)
        #expect(split(Self.pr(mergeable: "CONFLICTING")) == .mine)
        #expect(split(Self.pr(draft: true)) == .mine)
        #expect(split(Self.pr(threads: 1)) == .changesRequested)
        #expect(split(Self.pr(checks: Self.running)) == .ciRunning)
        #expect(split(Self.pr(checks: Self.red, draft: true)) == .ciFailed, "a red draft is still red")
    }

    @Test func githubsMergeStateDecidesReady() {
        #expect(split(Self.pr(mergeState: "CLEAN")) == .readyToMerge)
        #expect(split(Self.pr(mergeState: "HAS_HOOKS")) == .readyToMerge)
        #expect(split(Self.pr(review: .required, mergeState: "CLEAN")) == .readyToMerge, "GitHub says the button works")
        for state in ["BLOCKED", "BEHIND", "DIRTY", "DRAFT"] {
            #expect(split(Self.pr(review: .approved, mergeState: .init(state))) == .mine, "\(state)")
        }
        #expect(split(Self.pr(mergeState: "UNSTABLE")) == .readyToMerge)
        #expect(split(Self.pr(checks: Self.running, mergeState: "UNSTABLE")) == .ciRunning)
        #expect(split(Self.pr(draft: true, mergeState: "CLEAN")) == .mine)
        #expect(split(Self.pr(mergeState: "CLEAN", threads: 1)) == .changesRequested)
    }

    @Test func fourGroupsNeedYouAndTheirLabelsAreLunaTuis() {
        #expect(GitSplit.allCases.filter(\.needsMe) == [.reviewRequested, .updatedSinceReview, .readyToMerge, .ciFailed, .changesRequested])
        #expect(GitSplit.allCases.map(\.label) == ["Review requested", "Updated since your review", "Ready to merge", "CI failed", "CI running", "Changes requested", "Mine"])
        #expect(GitSplit.mine.sidebarLabel == "Mine, waiting" && GitSplit.mine.sectionLabel == "Mine, waiting on others")
    }

    // MARK: The list

    @Test func itemsAreTheGroupsOldestFirstAndCountsFollow() {
        let pulls = [Self.pull(Self.pr(1, review: .approved, hoursAgo: 1)),
                     Self.pull(Self.pr(2, review: .approved, hoursAgo: 3)),
                     Self.pull(Self.pr(3, checks: Self.red, hoursAgo: 2)),
                     Self.pull(Self.pr(4, review: .required, hoursAgo: 2))]
        #expect(GitInbox.items(pulls, in: .readyToMerge).map(\.pr.number) == [2, 1])
        #expect(GitInbox.items(pulls, in: .ciFailed).map(\.pr.number) == [3])
        #expect(GitInbox.items(pulls, in: .reviewRequested).isEmpty)
        let c = GitInbox.counts(pulls)
        #expect(GitSplit.allCases.map { c[$0]! } == [0, 0, 2, 1, 0, 0, 1])
        #expect(GitInbox.needsYouCount(pulls) == 3)
    }

    @Test func theInboxOpensWhatNeedsYouInTheStudysOrderAndFoldsTheRest() {
        let pulls = [Self.pull(Self.pr(1, review: .approved)),
                     Self.pull(Self.pr(2, checks: Self.running)),
                     Self.pull(Self.pr(3, checks: Self.red)),
                     Self.pull(Self.pr(4, author: "them"), asked: true),
                     Self.pull(Self.pr(5, review: .required)),
                     Self.pull(Self.pr(6, repo: "o/b", threads: 2))]
        let sections = GitInbox.sections(pulls, in: .needsYou)
        #expect(sections.map(\.split) == [.reviewRequested, .ciFailed, .changesRequested, .readyToMerge, .ciRunning, .mine])
        #expect(sections.map(\.folded) == [false, false, false, false, true, true])
        #expect(GitInbox.count(pulls, in: .needsYou) == 4)
        #expect(GitInbox.subtitle(count: 4) == "4 pull requests · oldest first" && GitInbox.subtitle(count: 1) == "1 pull request · oldest first")
        #expect(GitInbox.sections(pulls, in: .split(.ciFailed)).map(\.split) == [.ciFailed])
        #expect(GitInbox.sections(pulls, in: .split(.ciRunning)).map(\.folded) == [false], "a group shown alone is open")
        #expect(GitInbox.sections(pulls, in: .repository("O/B")).flatMap(\.pulls).map(\.pr.number) == [6])
        #expect(GitInbox.count(pulls, in: .repository("o/a")) == 5)
        #expect(GitInbox.title(.needsYou) == "Needs you" && GitInbox.title(.split(.mine)) == "Mine, waiting"
                && GitInbox.title(.repository("o/luna-notch")) == "luna-notch")
    }

    @Test func pullsFromTheSnapshotAreYoursThenThoseAskingYouOnceEach() {
        let mine = Self.pr(1, author: "Me"), theirs = Self.pr(2, author: "them")
        var read = mine
        read.machine = MachinePullFacts(split: nil, checkout: URL(fileURLWithPath: "/r/a"))
        let pulls = GitInbox.pulls(GitHubSnapshot(login: "me", myPullRequests: [read], myPullRequestCount: 1,
                                                  reviewRequests: [theirs, read], reviewRequestCount: 2))
        #expect(pulls.map(\.pr.number) == [1, 2])
        #expect(pulls[0].mine && !pulls[1].mine && pulls[1].reviewRequested)
        #expect(pulls[1].split == .reviewRequested && pulls[1].checkout == nil && pulls[0].checkout?.path == "/r/a", "its checkout is the machine's")
    }

    @Test func repositoriesAreCountedMostFirstWithTheirCheckouts() {
        let pulls = [Self.pull(Self.pr(1, repo: "o/luna-notch")), Self.pull(Self.pr(2, repo: "o/luna-notch")),
                     Self.pull(Self.pr(3, repo: "o/orc"), checkout: false), Self.pull(Self.pr(4, repo: "o/pandacode"))]
        let repos = GitInbox.repositories(pulls)
        #expect(repos.map(\.shortName) == ["luna-notch", "orc", "pandacode"])
        #expect(repos.map(\.count) == [2, 1, 1] && repos.map(\.hasCheckout) == [true, false, true])
    }

    @Test func nothingNeedsYouSaysWhatIsLeft() {
        let pulls = [Self.pull(Self.pr(1, checks: Self.running)), Self.pull(Self.pr(2, checks: Self.running)),
                     Self.pull(Self.pr(3, review: .required)), Self.pull(Self.pr(4, review: .required)), Self.pull(Self.pr(5, review: .required))]
        #expect(GitInbox.nothingLine(pulls) == "2 running, 3 of yours waiting on others.")
        #expect(GitInbox.nothingLine([]) == "No pull request is open.")
    }

    @Test func findMatchesTheNumberTitleRepositoryOrAuthor() {
        let p = Self.pull(Self.pr(212, repo: "o/pandacode", author: "mkato"))
        #expect(GitInbox.matches(p, query: "#212") && GitInbox.matches(p, query: "212") && !GitInbox.matches(p, query: "21"))
        #expect(GitInbox.matches(p, query: "panda") && GitInbox.matches(p, query: "MKATO") && GitInbox.matches(p, query: "pr 212"))
        #expect(GitInbox.matches(p, query: " ") && !GitInbox.matches(p, query: "zzz"))
    }

    // MARK: Actions

    private func keys(_ p: GitPull) -> String {
        String(GitAction.allCases.filter { $0 != .openOnGitHub && GitInbox.blocker(p, $0) == nil }.map(\.key))
    }

    @Test func theKeysThatWorkAreTheOnesTheMachineDoesNotRefuse() {
        let refused = ["it says no"]
        #expect(keys(Self.machinePull(Self.pr(review: .approved))) == "ctvmX", "nothing refused: every action runs")
        let some = Self.machinePull(Self.pr(), blockers: [.fixCI: "checks are green", .answerThreads: "no unresolved threads", .review: "review is for other people's PRs"])
        #expect(keys(some) == "mX")
        #expect(GitInbox.blocker(some, .fixCI) == "checks are green" && GitInbox.blocker(some, .merge) == nil)
        #expect(GitInbox.blocker(some, .openOnGitHub) == nil, "Open on GitHub is never off")
        let all = Self.machinePull(Self.pr(), blockers: Dictionary(uniqueKeysWithValues: GitAction.allCases.map { ($0, refused[0]) }))
        #expect(keys(all) == "" && GitInbox.blocker(all, .openOnGitHub) == nil)
    }

    @Test func aRowSaysWhyItsActionIsOffOrWhatItDoesOrThatItClonesFirst() {
        let theirs = Self.machinePull(Self.pr(author: "them"), asked: true, blockers: [.fixCI: "checks are green"])
        #expect(GitInbox.line(theirs, .fixCI) == "Off: checks are green")
        #expect(GitInbox.line(Self.machinePull(Self.pr(checks: Self.red)), .fixCI) == "An agent reads the red run and pushes a fix")
        #expect(GitInbox.line(theirs, .review) == "Line comments drafted; the verdict waits for you")
        #expect(GitInbox.line(Self.machinePull(Self.pr(review: .approved)), .close) == "Asks first; the branch stays")
        let clone = Self.machinePull(Self.pr(author: "them"), asked: true, blockers: [.review: "no checkout"], needsClone: [.review], checkout: nil)
        #expect(GitInbox.needsClone(clone, .review) && GitInbox.blocker(clone, .review, directBuild: true) == nil)
        #expect(GitInbox.line(clone, .review) == "No checkout on the Harness: it clones it first")
        #expect(!GitInbox.needsClone(clone, .merge) && !GitInbox.needsClone(Self.pull(Self.pr()), .review), "only the machine says a clone would do")
        #expect(GitInbox.blocker(clone, .review, directBuild: false) == "needs Luna's direct build")
        #expect(GitInbox.blocker(clone, .openOnGitHub, directBuild: false) == nil)
    }

    @Test func theMergeButtonSaysWhetherItsBlocked() {
        #expect(GitInbox.mergeButton(Self.machinePull(Self.pr(mergeState: "CLEAN"))) == "Merge")
        #expect(GitInbox.mergeButton(Self.machinePull(Self.pr(mergeState: "BLOCKED"), blockers: [.merge: "GitHub: blocked"])) == "Merge · blocked")
    }

    @Test func theInspectorLiftsTheAgentsThatCanRun() {
        let theirs = Self.machinePull(Self.pr(author: "them"), asked: true, blockers: [.fixCI: "x", .answerThreads: "x"])
        #expect(GitInbox.agentActions(theirs) == [.review, .fixCI, .answerThreads])
        #expect(GitInbox.agentActions(Self.machinePull(Self.pr(checks: Self.red), blockers: [.review: "x"])) == [.fixCI, .answerThreads, .review])
        #expect(GitAction.menu.map(\.keyLabel) == ["C", "T", "V", "M", "⇧X", "O"])
        #expect(GitInbox.action(forKey: "X") == .close && GitInbox.action(forKey: "x") == nil && GitInbox.action(forKey: "m") == .merge)
        #expect(GitAction.allCases.filter(\.isAgent) == [.fixCI, .answerThreads, .review])
        #expect(GitAction.fixCI.working == "Fixing CI" && GitAction.answerThreads.working == "Answering threads")
    }

    // MARK: Words

    @Test func eachRowSaysWhyItIsHereInAFewWords() {
        let red7 = Array(repeating: Self.run("ok", "COMPLETED", "SUCCESS"), count: 6) + [Self.run("lint", "COMPLETED", "FAILURE")]
        let green7 = Array(repeating: Self.run("ok", "COMPLETED", "SUCCESS"), count: 7)
        #expect(GitInbox.reason(Self.pull(Self.pr(author: "them"), asked: true)) == ("Waiting on your review", .plain))
        #expect(GitInbox.reason(Self.pull(Self.pr(checks: red7))) == ("lint failed · 6/7", .red))
        #expect(GitInbox.reason(Self.pull(Self.pr(checks: Self.red + [Self.run("e2e", "COMPLETED", "FAILURE")]))).text == "2 checks failed · 1/3")
        #expect(GitInbox.reason(Self.pull(Self.pr(threads: 2))) == ("2 unresolved threads", .plain))
        #expect(GitInbox.reason(Self.pull(Self.pr(threads: 1))).text == "1 unresolved thread")
        #expect(GitInbox.reason(Self.pull(Self.pr(review: .changesRequested))).text == "Changes requested")
        #expect(GitInbox.reason(Self.pull(Self.pr(checks: green7, review: .approved))) == ("Approved · 7/7", .green))
        #expect(GitInbox.reason(Self.pull(Self.pr(checks: Self.running))).text == "Checks running · 0/1")
        #expect(GitInbox.reason(Self.pull(Self.pr(review: .required))).text == "Waiting on a review")
        #expect(GitInbox.reason(Self.pull(Self.pr(draft: true))).text == "Draft")
    }

    @Test func theInspectorsCardsSayTheChecksTheReviewAndTheMergeStateInGitHubsWords() {
        #expect(GitInbox.checksCard(GitChecks.summarize(Self.green)) == ("Checks passed", "2 of 2"))
        #expect(GitInbox.checksCard(GitChecks.summarize(Self.red)) == ("1 check failed", "1 of 2"))
        #expect(GitInbox.checksCard(GitChecks.summarize([])) == ("No checks", nil))
        let theirs = Self.pull(Self.pr(author: "them", review: .required, mergeState: "BLOCKED"), asked: true)
        #expect(GitInbox.reviewCard(theirs) == ("Your review is requested", "No review yet · 0 threads"))
        #expect(GitInbox.mergeCard(theirs) == ("Blocked", "A required review is still missing.", true))
        #expect(GitInbox.reviewCard(Self.pull(Self.pr(review: .changesRequested, threads: 2))) == ("Changes requested", "2 unresolved threads"))
        #expect(GitInbox.mergeCard(Self.pull(Self.pr(mergeState: "BEHIND"))) == ("Behind", "The branch is behind main; update it first.", true))
        #expect(GitInbox.mergeCard(Self.pull(Self.pr(mergeState: "DIRTY"))) == ("Conflicts", "The branch has conflicts with main.", true))
        #expect(GitInbox.mergeCard(Self.pull(Self.pr(mergeState: "CLEAN"))).title == "Ready to merge")
        #expect(GitInbox.mergeCard(Self.pull(Self.pr(checks: Self.red, review: .approved, mergeState: "BLOCKED"))).detail == "A required check failed.")
    }

    @Test func agesAvatarsAndTheLastRead() {
        let now = Self.now
        #expect(GitInbox.age(now.addingTimeInterval(-3 * 86400), now: now) == "3 d")
        #expect(GitInbox.age(now.addingTimeInterval(-5 * 3600), now: now) == "5 h")
        #expect(GitInbox.age(now.addingTimeInterval(-10), now: now) == "1 m")
        #expect(GitInbox.age(now.addingTimeInterval(-15 * 86400), now: now) == "2 w")
        #expect(GitInbox.readLine(now.addingTimeInterval(-120), now: now) == "GitHub read 2 m ago")
        #expect(GitInbox.readLine(now.addingTimeInterval(-5), now: now) == "GitHub read just now")
        #expect(GitInbox.readLine(nil, now: now) == nil)
        #expect(GitInbox.initials("mkato") == "MK" && GitInbox.initials("j-rocha") == "JR" && GitInbox.initials("HigorAlves") == "HA")
    }

    @Test func aRepositorysColourIsItsProjectsElseTheSameEveryLaunch() {
        var p = BoardProject(name: "luna-notch", prefix: "LUNA"); p.hue = 4
        #expect(GitInbox.colorHex("o/luna-notch", projects: [p]) == BoardPalette.hex(4))
        #expect(GitInbox.colorHex("o/orc") == GitInbox.colorHex("someone/ORC"))
        #expect(BoardPalette.hexes.contains(GitInbox.colorHex("o/orc")))
    }

    // MARK: Checkout

    /// Where the Harness has the repository, said and opened only where it is this Mac's folder; none, a clone.
    @Test func theCheckoutIsSaidAndOpenedOnlyOnThisMac() {
        let here = Self.pull(Self.pr(1))
        #expect(GitInbox.checkout(here, harnessOnThisMac: true) == .at(URL(fileURLWithPath: "/r/a"), opens: true))
        #expect(GitInbox.checkout(here, harnessOnThisMac: false) == .at(URL(fileURLWithPath: "/r/a"), opens: false),
                "another host's folder is only named")
        #expect(GitInbox.checkout(Self.pull(Self.pr(2), checkout: false), harnessOnThisMac: true) == .none)
        var pr = Self.pr(3)
        pr.machine = MachinePullFacts(split: nil, checkout: nil)
        pr.machine?.cloning = true
        let cloning = GitPull(pr: pr, mine: true, reviewRequested: false, checks: GitChecks.of(pr), checkout: nil)
        #expect(GitInbox.checkout(cloning, harnessOnThisMac: true) == .cloning)
    }

    @Test func aCheckoutsFolderIsShortUnderHome() {
        #expect(GitInbox.shortPath(URL(fileURLWithPath: "/Users/me/Developer/discover"), home: "/Users/me") == "~/Developer/discover")
        #expect(GitInbox.shortPath(URL(fileURLWithPath: "/srv/repos/discover"), home: "/Users/me") == "/srv/repos/discover")
        #expect(GitInbox.shortPath(URL(fileURLWithPath: "/Users/meme/x"), home: "/Users/me") == "/Users/meme/x", "only the home folder itself")
    }

    @Test func aRowSaysItIsCheckedOut() {
        let label = GitPullRow.accessibilityLabel(Self.pull(Self.pr(1)), now: Date())
        #expect(label.contains("Checked out"))
        #expect(GitPullRow.accessibilityLabel(Self.pull(Self.pr(2), checkout: false), now: Date()).contains("No checkout"))
    }
}
