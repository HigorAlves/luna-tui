import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A mention's card under the message: what each kind says, as the board,
/// Git, Jira and the Inbox already say it.
struct MentionCardModelTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func aTicketSaysItsStagePriorityProgressBranchPRAndRun() {
        var b = Board()
        let p = BoardProject(name: "Luna", prefix: "LUNA")
        b.projects = [p]
        var t = BoardTask(number: 14, title: "Hook state hardening", columnId: BoardStage.build.rawValue, order: 1)
        t.projectId = p.id
        t.priority = .high
        t.brief = "Keep the hook's state across relaunches.\n\nSo a restart never drops a pending approval."
        t.acceptance = [BoardCheck(text: "a", done: true), BoardCheck(text: "b"), BoardCheck(text: "c")]
        t.branch = "feat/hook-state"
        t.pullRequest = BoardPullRequest(number: 29, url: URL(string: "https://github.com/o/r/pull/29")!, state: .open, checks: .failing,
                                         additions: 412, deletions: 88)
        var run = BoardRun(id: UUID(), agentSessionId: nil, kind: .claudeCode, startedAt: now)
        run.state = .working
        t.runs = [run]
        b.tasks = [t]

        let c = MentionCardModel.ticket(t, board: b, now: now)
        #expect(c.kicker == "LUNA-14 · Ticket · Luna")
        #expect(c.title == "Hook state hardening")
        #expect(c.priority == .high)
        #expect(c.badges.contains(MentionCardModel.Badge(text: "Build", tone: .plain)))
        #expect(c.badges.contains(MentionCardModel.Badge(text: "Agent working", tone: .working)))
        #expect(c.excerpt.hasPrefix("Keep the hook's state across relaunches."))
        #expect(c.progress == MentionCardModel.Progress(done: 1, total: 3, label: "criteria"))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "arrow.triangle.branch", text: "feat/hook-state")))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "arrow.triangle.pull", text: "PR #29 · checks failing", tone: .alarm)))
    }

    @Test func aTicketWithoutCriteriaCountsItsSubtasksAndAPastDueIsRed() {
        var t = BoardTask(number: 0, title: "Loose", columnId: BoardStage.intake.rawValue, order: 1)
        t.checklist = [BoardCheck(text: "a", done: true)]
        t.dueAt = now.addingTimeInterval(-86_400)
        let c = MentionCardModel.ticket(t, board: Board(), now: now)
        #expect(c.kicker == "Ticket")
        #expect(c.progress == MentionCardModel.Progress(done: 1, total: 1, label: "subtasks"))
        #expect(c.facts.first { $0.symbol == "calendar" }?.tone == .alarm)
        #expect(c.badges.allSatisfy { $0.tone == .plain }, "no run, no run badge")
    }

    @Test func aPullRequestSaysItsChecksReviewAndWhatBlocksIt() {
        var pr = GitHubPullRequest(repository: "HigorAlves/luna", number: 29, title: "Session redesign",
                                   url: URL(string: "https://github.com/HigorAlves/luna/pull/29")!, author: "mkato", branch: "redesign",
                                   isDraft: false, updatedAt: now, checks: .failing, review: .changesRequested, hasConflicts: true)
        pr.base = "main"
        pr.unresolvedThreads = 2
        pr.checkList = [GitHubCheck.parse(["__typename": "CheckRun", "name": "test", "status": "COMPLETED", "conclusion": "FAILURE"])].compactMap { $0 }
        let c = MentionCardModel.pull(GitPull(pr: pr, mine: true, reviewRequested: false, checks: GitChecks.of(pr)))
        #expect(c.kicker == "luna#29 · Pull request")
        #expect(c.badges.contains(MentionCardModel.Badge(text: "Checks failing", tone: .alarm)))
        #expect(c.badges.contains(MentionCardModel.Badge(text: "Changes requested", tone: .waiting)))
        #expect(c.excerpt.contains("redesign → main") && c.excerpt.contains("@mkato"))
        #expect(c.excerpt.contains("Failing: test"))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "exclamationmark.triangle", text: "Conflicts", tone: .alarm)))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "text.bubble", text: "2 open threads", tone: .waiting)))
    }

    @Test func aJiraIssueSaysItsStatusDescriptionCriteriaAndComments() {
        var i = JiraIssue(key: "PLAT-412", url: "https://acme.atlassian.net/browse/PLAT-412", summary: "Login loops",
                          description: "The app loops after the token renews.\n\n- [x] repro\n- [ ] fix", status: "In Progress",
                          statusCategory: .indeterminate, issueType: "Bug", priority: "High", dueAt: "2026-12-01")
        i.comments = [JiraComment(author: "Ana", text: "seen", created: "2026-11-01T10:00:00.000+0000")]
        let c = MentionCardModel.jira(i)
        #expect(c.kicker == "PLAT-412 · Bug")
        #expect(c.title == "Login loops")
        #expect(c.badges.contains(MentionCardModel.Badge(text: "In Progress", tone: .working)))
        #expect(c.badges.contains(MentionCardModel.Badge(text: "High", tone: .plain)))
        #expect(c.excerpt == "The app loops after the token renews.", "its tick boxes are the progress, not the excerpt")
        #expect(c.progress == MentionCardModel.Progress(done: 1, total: 2, label: "criteria"))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "calendar", text: "Due 2026-12-01")))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "text.bubble", text: "1 comment")))
    }

    @Test func aSlackThreadSaysWhoWhatAndWhetherItWaitsOnYou() {
        let channel = SlackChannel(id: "C1", name: "incidents", kind: .channel)
        var i = SlackItem(id: "C1:1", kind: .mention, channel: channel, author: SlackAuthor(id: "U1", name: "Mika Kato", isBot: false),
                          text: "Is the hook fix going out today?", ts: "1", arrivedAt: now)
        i.replies = 4
        i.triage = ChatTriage(priority: .p0, category: .question, expectsReply: true, summary: "", why: "", by: .rules)
        let c = MentionCardModel.slack(i)
        #expect(c.kicker == "#incidents · Slack")
        #expect(c.title == "Mika Kato")
        #expect(c.excerpt == "Is the hook fix going out today?")
        #expect(c.badges.contains(MentionCardModel.Badge(text: "P0", tone: .alarm)))
        #expect(c.badges.contains(MentionCardModel.Badge(text: "Needs a reply", tone: .waiting)))
        #expect(c.facts.contains(MentionCardModel.Fact(symbol: "arrowshape.turn.up.left", text: "4 replies")))
    }

    @Test func anExcerptIsTheFirstWordsOnOneParagraphCut() {
        #expect(MentionCardModel.excerpt("# Title\n\nFirst para\nstill first.\n\nSecond.") == "Title First para still first. Second.")
        let long = String(repeating: "word ", count: 200)
        #expect(MentionCardModel.excerpt(long).count <= MentionCardModel.excerptLimit + 1)
        #expect(MentionCardModel.excerpt(long).hasSuffix("…"))
    }
}
