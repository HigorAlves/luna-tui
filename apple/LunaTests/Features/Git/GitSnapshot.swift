import Testing
import LunaDesign
import SwiftUI
import AppKit
@testable import Luna
import LunaCore
@testable import BuddyEngine

/// Renders Git to PNGs for a person to compare with the Git study
/// (GitWindow and GitParts), light and dark: the window, a row's actions,
/// the row's anatomy and each state, and the state with no machine. Opt-in:
/// `TEST_RUNNER_LUNA_SNAPSHOT_DIR=/some/dir xcodebuild test -only-testing:LunaTests/GitSnapshot`.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"] != nil), .tags(.snapshot))
struct GitSnapshot {
    static let me = "HigorAlves"

    private static func run(_ name: String, _ conclusion: String?) -> GitHubCheck {
        .run(name: name, status: conclusion == nil ? "IN_PROGRESS" : "COMPLETED", conclusion: conclusion, url: nil)
    }

    /// A pull request as the study's rows have them.
    static func pr(_ repo: String, _ n: Int, _ title: String, author: String = me, branch: String = "feat/x", hoursAgo: Double,
                   checks: [GitHubCheck], review: GitHubPullRequest.Review = .none, mergeState: GitHubPullRequest.MergeState = "UNKNOWN",
                   threads: Int = 0) -> GitHubPullRequest {
        var p = GitHubPullRequest(repository: "HigorAlves/\(repo)", number: n, title: title,
                                  url: URL(string: "https://github.com/HigorAlves/\(repo)/pull/\(n)")!, author: author, branch: branch,
                                  isDraft: false, updatedAt: Date().addingTimeInterval(-hoursAgo * 3600), checks: .none, review: review,
                                  hasConflicts: false)
        p.base = "main"; p.mergeable = "MERGEABLE"; p.mergeState = mergeState; p.checkList = checks; p.unresolvedThreads = threads
        // The machine has a checkout of every repository but orc's, and refuses what the pull request can't do.
        p.machine = MachinePullFacts(split: nil, checkout: repo == "orc" ? nil : URL(fileURLWithPath: "/Users/me/Developer/\(repo)"))
        return p
    }

    static let green5 = ["build", "test", "clippy", "fmt", "e2e"].map { run($0, "SUCCESS") }
    static let green7 = ["build", "test", "lint", "mod", "site", "cla", "e2e"].map { run($0, "SUCCESS") }
    static let red7 = ["build", "test", "mod", "site", "cla", "e2e"].map { run($0, "SUCCESS") } + [run("lint", "FAILURE")]

    /// The study's inbox: five that need you, two running, three of yours waiting.
    static var snapshot: GitHubSnapshot {
        let mine = [
            pr("luna-notch", 28, "feat(assistant): Codex in the assistant, API or subscription", hoursAgo: 24, checks: red7, mergeState: "UNSTABLE"),
            pr("luna-notch", 29, "fix(hooks): the notch lets go when the terminal answers", branch: "fix/hook-state", hoursAgo: 4,
               checks: green7, review: .changesRequested, mergeState: "BLOCKED", threads: 2),
            pr("luna-notch", 27, "refactor(agents): the Claude control protocol, as PandaCode runs it", hoursAgo: 6, checks: green7,
               review: .approved, mergeState: "CLEAN"),
            pr("luna-notch", 30, "feat(board): Today's week strip", hoursAgo: 1, checks: [run("build", nil), run("test", "SUCCESS")]),
            pr("luna-notch", 31, "fix(island): the rung's spinner on Core Animation", hoursAgo: 0.5, checks: [run("build", nil)]),
            pr("luna-notch", 26, "docs(agents): the window's wire shapes", hoursAgo: 30, checks: green7, review: .required, mergeState: "BLOCKED"),
            pr("pandacode", 205, "Composer keeps the draft per session", hoursAgo: 50, checks: green5, review: .required, mergeState: "BLOCKED"),
            pr("orc", 14, "flow: resume from the QA gate", hoursAgo: 70, checks: green5, review: .required, mergeState: "BLOCKED"),
        ]
        let reviews = [
            pr("pandacode", 212, "Warm agents keep their MCP host between turns", author: "mkato", branch: "feat/warm-mcp", hoursAgo: 72,
               checks: green5, review: .required, mergeState: "BLOCKED"),
            pr("luna", 87, "Board: Slack digest skips muted channels", author: "j-rocha", hoursAgo: 5,
               checks: [run("build", nil), run("test", "SUCCESS")], review: .required, mergeState: "BLOCKED"),
        ]
        return GitHubSnapshot(login: me, myPullRequests: mine, myPullRequestCount: mine.count,
                              reviewRequests: reviews, reviewRequestCount: reviews.count)
    }

    /// The study's state: checkouts for all but orc, #212 picked, its ticket PAN-9 in Verify.
    private func seed(_ snapshot: GitHubSnapshot = GitSnapshot.snapshot) {
        let state = IslandState.shared, git = GitStore.shared
        state.githubSnapshot = snapshot
        state.githubUpdatedAt = Date().addingTimeInterval(-120)
        state.githubError = nil
        git.view = .needsYou; git.query = ""; git.repository = nil; git.toggled = []
        git.selected = snapshot.reviewRequests.first?.id

        let store = BoardStore.shared
        store.update { $0 = Board() }
        let p = store.addProject(named: "pandacode")
        store.editProject(p.id) { $0.prefix = "PAN"; $0.hue = 2 }
        let notch = store.addProject(named: "luna-notch")
        store.editProject(notch.id) { $0.hue = 0 }
        let tui = store.addProject(named: "luna")
        store.editProject(tui.id) { $0.hue = 4 }
        let orc = store.addProject(named: "orc")
        store.editProject(orc.id) { $0.hue = 1 }
        if let picked = snapshot.reviewRequests.first {
            let t = store.addTask(title: picked.title, column: BoardStage.verify.rawValue, project: p.id)
            store.edit(t.id) { $0.number = 9; $0.externalRef = "github:\(picked.repository)#\(picked.number)" }
        }
    }

    private func reset() {
        IslandState.shared.githubSnapshot = nil
        IslandState.shared.githubUpdatedAt = nil
        let git = GitStore.shared
        git.selected = nil; git.view = .needsYou
    }

    private func write(_ view: some View, _ name: String, width: CGFloat, height: CGFloat, dark: Bool) throws {
        let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["LUNA_SNAPSHOT_DIR"]!)
        let host = NSHostingView(rootView: view.frame(width: width, height: height).environment(\.colorScheme, dark ? .dark : .light).lunaEnvironment())
        host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        host.frame = CGRect(x: 0, y: 0, width: width, height: height)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: dir.appendingPathComponent("git-\(name)-\(dark ? "dark" : "light").png"))
    }

    /// The window as the study's GitWindow draws it: the sidebar under the
    /// switch, the list, the 400 pt inspector.
    private func window() -> some View {
        let git = GitStore.shared
        return HStack(spacing: 0) {
            VStack(spacing: 0) {
                WindowModeSwitch(modes: AgentsView.modes(gitBadge: git.needsYou), selection: .constant(AgentsView.Mode.git))
                    .padding(.horizontal, 10).padding(.top, 34).padding(.bottom, 8)
                GitSidebar()
            }
            .frame(width: 260).background(SidebarGround())
            GitListView(onRun: { _, _ in })
                .background(SettingsTheme.page)
            if let pick = git.pick {
                GitInspector(pull: pick, now: Date(), onRun: { _ in })
                    .frame(width: GitInspector.width).frame(maxHeight: .infinity)
                    .background(SettingsTheme.page)
                    .overlay(alignment: .leading) { Rectangle().fill(WindowChrome.hairline).frame(width: 1) }
            }
        }
    }

    @Test func renderTheWindow() throws {
        seed()
        defer { reset() }
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(window(), "window", width: 1440, height: 900, dark: dark)
        }
    }

    /// The pull request as the machine read it, with its task.
    static func withJob(_ pr: GitHubPullRequest, _ job: MachinePullFacts.Job) -> GitHubPullRequest {
        var p = pr
        p.machine?.job = job
        return p
    }

    /// GitParts: a row's anatomy (the machine's task fixing CI), and the actions on luna-notch #28.
    @Test func renderTheRowAndItsActions() throws {
        seed()
        defer { reset() }
        let git = GitStore.shared
        let red = try #require(git.pulls.first { $0.pr.number == 28 })
        let fixing = GitPull(pr: Self.withJob(red.pr, .init(id: "t1", state: "ci_watch", action: .fixCI)), mine: red.mine,
                             reviewRequested: red.reviewRequested, checks: red.checks, checkout: red.checkout)
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(GitPullRow(pull: fixing, selected: false, now: Date(),
                                 repoHex: GitInbox.colorHex(fixing.pr.repository, projects: BoardStore.shared.board.projects))
                        .background(WindowChrome.raised, in: .rect(cornerRadius: 8))
                        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.primary.opacity(0.08)))
                        .padding(20).background(SettingsTheme.page),
                      "row", width: 800, height: 76, dark: dark)
            try write(GitActionMenu(pull: red, readAt: IslandState.shared.githubUpdatedAt, onRun: { _ in })
                        .background(WindowChrome.raised, in: .rect(cornerRadius: 12))
                        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.primary.opacity(0.1)))
                        .padding(20).background(SettingsTheme.page),
                      "menu", width: 440, height: 404, dark: dark)
        }
    }

    /// GitParts' states in the window: nothing needs you, GitHub can't be read.
    @Test func renderTheStates() throws {
        let quiet = Self.snapshot
        let waiting = GitHubSnapshot(login: Self.me, myPullRequests: quiet.myPullRequests.filter { [30, 31, 26, 205, 14].contains($0.number) },
                                     myPullRequestCount: 5, reviewRequests: [], reviewRequestCount: 0)
        defer { reset() }
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            seed(waiting)
            GitStore.shared.selected = nil
            try write(window(), "nothing", width: 1440, height: 600, dark: dark)
            seed()
            IslandState.shared.githubError = "GitHub rejected the token (401)"
            IslandState.shared.githubUpdatedAt = Date().addingTimeInterval(-2 * 3600)
            try write(window(), "offline", width: 1440, height: 760, dark: dark)
            IslandState.shared.githubSnapshot = nil
            GitStore.shared.selected = nil
            try write(window(), "unread", width: 1440, height: 420, dark: dark)
        }
    }

    /// The offline card by why: each kind with its own advice.
    @Test func renderTheOfflineCards() throws {
        let kinds: [(GitOffline, String)] = [(.failed("GitHub rejected the token (401)"), "refused"), (.machineDown("The Luna machine isn't running."), "machine-down"),
                                             (.unread, "unread")]
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            for (kind, name) in kinds {
                try write(GitOfflineCard(offline: kind, readAgo: "2 h").padding(20).background(SettingsTheme.page),
                          "offline-\(name)", width: 480, height: 190, dark: dark)
            }
        }
    }

    /// GitHub's searches cut at a page: "20 of 25 · Open on GitHub".
    @Test func renderTheCappedSearches() throws {
        let s = Self.snapshot
        seed(GitHubSnapshot(login: s.login, myPullRequests: s.myPullRequests,
                            myPullRequestCount: 31, reviewRequests: s.reviewRequests, reviewRequestCount: 25))
        defer { reset() }
        GitStore.shared.toggled = [.ciRunning, .mine]
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(window(), "capped", width: 1440, height: 900, dark: dark)
        }
    }

    /// GitParts' confirmations: Merge, Close, No checkout on the machine; and the notch's Up next.
    @Test func renderTheSheetsAndTheNotch() throws {
        seed()
        defer { reset() }
        let pulls = GitStore.shared.pulls
        let ready = try #require(pulls.first { $0.pr.number == 27 })
        let answering = try #require(pulls.first { $0.pr.number == 29 })
        let orc = try #require(pulls.first { $0.pr.number == 14 })
        let snapshot = Self.snapshot
        let line = try #require(UpNext.lines(UpNext.Inputs(github: snapshot)).first { $0.kind == .reviews })
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(GitMergeSheet(pull: ready, onDone: {}).background(WindowChrome.raised).background(SettingsTheme.page), "merge", width: 340, height: 150, dark: dark)
            try write(GitCloseSheet(pull: answering, onDone: {}).background(WindowChrome.raised).background(SettingsTheme.page), "close", width: 340, height: 120, dark: dark)
            try write(GitCloneSheet(pull: orc, action: .review, onCloned: { _ in }, onCancel: {}).background(WindowChrome.raised).background(SettingsTheme.page),
                      "clone", width: 340, height: 150, dark: dark)
        }
        try write(UpNextCard(state: IslandState.shared, lines: [line]).padding(10).background(Color.black), "notch", width: 340, height: 100, dark: true)
    }

    /// No machine is connected: Git asks for one (`Connect a machine`), in the window's list.
    @Test func renderTheStateWithNoMachine() throws {
        let connection = MachineConnection.shared
        let was = connection.isSetUp
        connection.isSetUp = false
        defer { connection.isSetUp = was; reset() }
        IslandState.shared.githubSnapshot = nil
        for dark in [false, true] {
            NSAppearance.current = NSAppearance(named: dark ? .darkAqua : .aqua)
            try write(window(), "no-machine", width: 1440, height: 520, dark: dark)
        }
    }
}
