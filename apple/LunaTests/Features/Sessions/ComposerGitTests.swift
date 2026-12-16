import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The composer's branch menu and project picker, PandaCode's way: the git
/// and gh each row runs, and the projects it lists.
struct ComposerGitTests {
    let repo = URL(fileURLWithPath: "/w/luna-notch")

    @Test func branchesAreListedNewestFirst() {
        #expect(ComposerGit.branchesArgs(repo) == ["-C", "/w/luna-notch", "for-each-ref", "--format=%(refname:short)",
                                                   "--sort=-committerdate", "refs/heads/"])
        #expect(ComposerGit.branches(fromOutput: "main\nfeat/a\n\n") == ["main", "feat/a"])
    }

    @Test func switchingIsPlainGitSwitch() {
        #expect(ComposerGit.switchArgs(repo, branch: "feat/a") == ["-C", "/w/luna-notch", "switch", "feat/a"])
    }

    @Test func aWorktreeSitsBesideTheProject() {
        #expect(ComposerGit.branchName(from: "Fix the flaky test!") == "luna/fix-the-flaky-test")
        #expect(ComposerGit.branchName(from: "  ") == "luna/work")
        let dest = ComposerGit.worktreePath(project: repo, branch: "luna/fix-it")
        #expect(dest.path == "/w/luna-notch-worktrees/luna-fix-it")
        #expect(ComposerGit.worktreeArgs(repo, branch: "luna/fix-it", destination: dest, base: "main")
                == ["-C", "/w/luna-notch", "worktree", "add", "-b", "luna/fix-it", "--", "/w/luna-notch-worktrees/luna-fix-it", "main"])
        #expect(ComposerGit.worktreeArgs(repo, branch: "x", destination: dest, base: nil).last == "/w/luna-notch-worktrees/luna-fix-it")
    }

    @Test func aPullRequestIsRefusedOnADirtyTreeOrTheBase() {
        #expect(ComposerGit.pullRequestProblem(dirty: " M a.swift\n", branch: "feat/a", base: "main") != nil)
        #expect(ComposerGit.pullRequestProblem(dirty: "", branch: "main", base: "main") != nil)
        #expect(ComposerGit.pullRequestProblem(dirty: "", branch: "feat/a", base: "main") == nil)
        #expect(ComposerGit.pushArgs(repo, remote: "origin", branch: "feat/a") == ["-C", "/w/luna-notch", "push", "--set-upstream", "origin", "feat/a:feat/a"])
        #expect(ComposerGit.prCreateArgs(title: "T", body: "B", base: "main", head: "feat/a")
                == ["pr", "create", "--title", "T", "--body", "B", "--base", "main", "--head", "feat/a"])
    }

    @Test func aFailedGhSaysWhenThisMacsLoginIsTheReason() {
        #expect(ComposerGit.failure("gh", code: 1, stderr: "HTTP 401", ghSignedIn: false) == ComposerGit.signedOutHint)
        #expect(ComposerGit.signedOutHint.contains("gh auth login") && ComposerGit.signedOutHint.contains("Sessions use this Mac's gh login"))
        #expect(ComposerGit.failure("gh", code: 1, stderr: " no pull requests found\n", ghSignedIn: true) == "no pull requests found")
        #expect(ComposerGit.failure("gh", code: 4, stderr: "", ghSignedIn: true) == "gh failed (4).")
        #expect(ComposerGit.failure("git", code: 128, stderr: "fatal: not a repo", ghSignedIn: false) == "fatal: not a repo", "git has no sign-in to blame")
    }

    @Test func theRepositoryIsReadFromGh() throws {
        let json = #"{"nameWithOwner":"HigorAlves/luna-notch","url":"https://github.com/HigorAlves/luna-notch","defaultBranchRef":{"name":"main"}}"#
        let repo = try #require(ComposerGit.repository(fromJSON: json))
        #expect(repo.name == "HigorAlves/luna-notch" && repo.defaultBranch == "main" && repo.url.host == "github.com")
        #expect(ComposerGit.pullRequestNumber(from: "https://github.com/a/b/pull/42") == 42)
        #expect(ComposerGit.pullRequestNumber(from: "#7") == 7)
        #expect(ComposerGit.pullRequestNumber(from: "nope") == nil)
    }

    @Test func projectsAreOnePerFolderAndSearchable() {
        let list = ProjectList.make(board: [("Luna", URL(fileURLWithPath: "/w/luna-notch"))],
                                    sessions: [URL(fileURLWithPath: "/w/luna-notch"), URL(fileURLWithPath: "/w/site")],
                                    recent: [URL(fileURLWithPath: "/w/pandacode")])
        #expect(list.map(\.name) == ["Luna", "pandacode", "site"], "the board's name wins; one row a folder; by name")
        #expect(ProjectList.search(list, "panda").map(\.name) == ["pandacode"])
        #expect(ProjectList.search(list, "/w/si").map(\.name) == ["site"], "paths match too")
    }

    @Test func aChatGetsAFolderOfItsOwn() {
        let id = UUID(uuidString: "ABCDEF12-0000-0000-0000-000000000000")!
        let folder = ProjectList.chatFolder(id: id, root: URL(fileURLWithPath: "/support/Luna"))
        #expect(folder.path == "/support/Luna/Chats/chat-abcdef12")
    }
}
