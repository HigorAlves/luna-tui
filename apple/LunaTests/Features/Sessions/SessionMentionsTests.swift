import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// `@` in a session's composer: a board ticket, a pull request, a Jira issue,
/// a Slack or Teams thread, inserted as a token the agent reads and expanded
/// on send into what each one is. Only what is still in the text goes.
struct SessionMentionsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func board() -> (Board, BoardTask) {
        var b = Board()
        let p = BoardProject(name: "Luna", prefix: "LUNA")
        b.projects = [p]
        var t = BoardTask(number: 14, title: "Hook state hardening", columnId: BoardStage.build.rawValue, order: 1)
        t.projectId = p.id
        t.priority = .high
        t.brief = "Keep the hook's state across relaunches."
        t.acceptance = [BoardCheck(text: "Survives a relaunch", done: false)]
        t.branch = "feat/hook-state"
        b.tasks = [t]
        return (b, t)
    }

    private func pull(_ n: Int = 10, checks: GitHubPullRequest.Checks = .failing) -> GitPull {
        var p = GitHubPullRequest(repository: "HigorAlves/luna", number: n, title: "Docs tab",
                                  url: URL(string: "https://github.com/HigorAlves/luna/pull/\(n)")!, author: "mkato", branch: "docs",
                                  isDraft: false, updatedAt: now, checks: checks, review: .changesRequested, hasConflicts: true)
        p.base = "main"
        p.unresolvedThreads = 2
        p.checkList = [GitHubCheck.parse(["__typename": "CheckRun", "name": "test", "status": "COMPLETED", "conclusion": "FAILURE"])].compactMap { $0 }
        return GitPull(pr: p, mine: true, reviewRequested: false, checks: GitChecks.of(p))
    }

    private func jira(comments: Int = 0) -> JiraIssue {
        var i = JiraIssue(key: "PLAT-412", url: "https://acme.atlassian.net/browse/PLAT-412", summary: "Login loops",
                          description: "Steps:\n- [ ] open the app", status: "In Progress", issueType: "Bug", priority: "High")
        i.comments = (0..<comments).map { JiraComment(author: "Ana", text: "comment \($0)", created: "2026-11-0\($0 + 1)T10:00:00.000+0000") }
        return i
    }

    // MARK: - Tokens

    @Test func aTicketIsItsIdAndOneWithoutAProjectIsItsTitleQuoted() {
        var (b, t) = board()
        #expect(SessionMentions.token(task: t, board: b) == "LUNA-14")
        t.projectId = nil; t.number = 0
        b.tasks = [t]
        #expect(SessionMentions.token(task: t, board: b) == "\"Hook state hardening\"")
    }

    @Test func slackAndTeamsTokensNameThePlace() {
        #expect(SessionMentions.slug("Platform › incidents") == "platform-incidents")
        #expect(SessionMentions.slug("  #general  ") == "general")
    }

    @Test func aTokenTakenTwiceGetsANumber() {
        let c = [MentionCandidate(token: "slack:general", title: "a", detail: "", symbol: "", ref: .slack("1")),
                 MentionCandidate(token: "slack:general", title: "b", detail: "", symbol: "", ref: .slack("2"))]
        #expect(SessionMentions.unique(c).map(\.token) == ["slack:general", "slack:general-2"])
    }

    // MARK: - What is kept

    @Test func onlyMentionsStillInTheTextGo() {
        let picked = [SessionMention(token: "LUNA-14", ref: .task(UUID())), SessionMention(token: "luna#10", ref: .pull("HigorAlves/luna#10"))]
        let kept = SessionMentions.kept(picked, in: "look at @LUNA-14 please")
        #expect(kept.map(\.token) == ["LUNA-14"])
    }

    @Test func aTokenMatchesOnlyAsAWholeToken() {
        #expect(SessionMentions.contains("slack:general", in: "see @slack:general, thanks"))
        #expect(SessionMentions.contains("LUNA-14", in: "fix @LUNA-14."), "a sentence's full stop ends it")
        #expect(!SessionMentions.contains("slack:general", in: "see @slack:general-2"))
        #expect(!SessionMentions.contains("LUNA-1", in: "@LUNA-14"))
        #expect(!SessionMentions.contains("LUNA-14", in: "LUNA-14 without the at"))
        #expect(SessionMentions.contains("\"Hook state\"", in: "fix @\"Hook state\" now"))
    }

    @Test func aTypedKeyResolvesOnlyWhenOneSourceKnowsIt() {
        #expect(SessionMentions.typedKeys(in: "fix @LUNA-14 and @PLAT-412, not me@x.io or LUNA-3") == ["LUNA-14", "PLAT-412"])
        let id = UUID()
        #expect(SessionMentions.resolveTyped("LUNA-14", task: id, jiraKnows: false) == .task(id))
        #expect(SessionMentions.resolveTyped("PLAT-412", task: nil, jiraKnows: true) == .jira("PLAT-412"))
        #expect(SessionMentions.resolveTyped("LUNA-14", task: id, jiraKnows: true) == nil, "both know it: ambiguous")
        #expect(SessionMentions.resolveTyped("NOPE-1", task: nil, jiraKnows: false) == nil)
    }

    // MARK: - Ranking

    @Test func theQuerysShapeDecidesWhatLeads() {
        #expect(SessionMentions.lead("12") == .refs)
        #expect(SessionMentions.lead("#12") == .refs)
        #expect(SessionMentions.lead("LUNA-1") == .keys)
        #expect(SessionMentions.lead("luna#") == .keys)
        #expect(SessionMentions.lead("slack:gen") == .keys)
        #expect(SessionMentions.lead("Agent") == .files)
        #expect(SessionMentions.lead("") == .files)
    }

    @Test func rankingMatchesTokensThenTitlesAndCapsEachSource() {
        let tasks = (1...8).map { MentionCandidate(token: "LUNA-\($0)", title: "Task \($0)", detail: "", symbol: "", ref: .task(UUID())) }
        let jira = MentionCandidate(token: "PLAT-412", title: "Login loops", detail: "", symbol: "", ref: .jira("PLAT-412"))
        let pr = MentionCandidate(token: "luna#10", title: "Docs tab", detail: "", symbol: "", ref: .pull("x#10"))
        let all = tasks + [jira, pr]
        #expect(SessionMentions.rank(all, query: "luna-").count == 5, "five a source")
        #expect(SessionMentions.rank(all, query: "login").map(\.token) == ["PLAT-412"])
        #expect(SessionMentions.rank(all, query: "l").allSatisfy { $0.token.lowercased().contains("l") }, "one letter matches tokens only")
        #expect(SessionMentions.rank(all, query: "").count == 3 + 1 + 1, "an empty @ shows three a source")
        #expect(SessionMentions.rank(all, query: "10").first?.token == "luna#10", "digits lead with pull requests")
    }

    @Test func arrangeOrdersTheListByLead() {
        let r = SessionMentions.arrange(attached: ["a"], files: ["f1", "f2"], strongFiles: 1, github: ["#1"], mentions: ["m"], lead: .files, query: "f")
        #expect(r == ["a", "f1", "m", "#1", "f2"])
        #expect(SessionMentions.arrange(attached: [], files: ["f"], strongFiles: 0, github: ["#1"], mentions: ["m"], lead: .refs, query: "1") == ["#1", "m", "f"])
        #expect(SessionMentions.arrange(attached: [], files: ["f"], strongFiles: 0, github: ["#1"], mentions: ["m"], lead: .keys, query: "L-") == ["m", "#1", "f"])
        #expect(SessionMentions.arrange(attached: [], files: ["f"], strongFiles: 1, github: ["#1"], mentions: ["m"], lead: .files, query: "") == ["m", "#1", "f"],
                "an empty @ puts the mentions first")
    }

    @Test func filesWhoseNameStartsWithTheQueryAreTheStrongOnes() {
        let ranked = FileMentions.rank(["Luna/AgentComposer.swift", "docs/", "\"My Agent.md\"", "Luna/Views/agent/", "README.md"], query: "agent")
        #expect(FileMentions.leading(ranked, query: "agent") == 2)
        #expect(FileMentions.leading(["\"Agent notes.md\""], query: "agent") == 1, "a quoted path is read without its quotes")
        #expect(FileMentions.leading(ranked, query: "") == 0)
    }

    // MARK: - What the agent reads

    @Test func aTicketSaysItsStageCriteriaAndBranch() {
        let (b, t) = board()
        let text = SessionMentions.context(task: t, board: b)
        #expect(text.contains("Ticket LUNA-14 on Luna's board"))
        #expect(text.contains("Stage: Build"))
        #expect(text.contains("Priority: High"))
        #expect(text.contains("Project: Luna"))
        #expect(text.contains("Branch: feat/hook-state"))
        #expect(text.contains("Hook state hardening"))
        #expect(text.contains("- [ ] Survives a relaunch"))
    }

    @Test func aPullRequestSaysWhatIsRed() {
        let text = SessionMentions.context(pull: pull())
        #expect(text.contains("https://github.com/HigorAlves/luna/pull/10"))
        #expect(text.contains("Title: Docs tab"))
        #expect(text.contains("Checks: failing (test)"))
        #expect(text.contains("Review: changes requested"))
        #expect(text.contains("Conflicts with its base"))
        #expect(text.contains("Unresolved review threads: 2"))
    }

    @Test func aJiraIssueSaysItsFieldsDescriptionAndComments() {
        let text = SessionMentions.context(jira: jira(comments: 2), tokens: 1500)
        #expect(text.contains("Jira issue PLAT-412: Login loops"))
        #expect(text.contains("https://acme.atlassian.net/browse/PLAT-412"))
        #expect(text.contains("Status: In Progress · Type: Bug · Priority: High"))
        #expect(text.contains("- [ ] open the app"), "its tick boxes are the criteria: kept")
        #expect(text.contains("comment 0") && text.contains("comment 1"))
        #expect(!SessionMentions.context(jira: jira(), tokens: 1500).contains("Comments"))
    }

    @Test func aJiraIssueKeepsTheLatestCommentsThatFit() {
        var i = jira()
        i.comments = (0..<9).map { JiraComment(author: "Ana", text: String(repeating: "word \($0) ", count: 80), created: "2026-11-0\($0 + 1)T10:00:00.000+0000") }
        let text = SessionMentions.context(jira: i, tokens: 400)
        #expect(text.contains("word 8"))
        #expect(!text.contains("word 0"))
        #expect(text.contains("Earlier comments are left out"))
    }

    @Test func theBlockCutsEachItemToItsBudget() {
        let long = String(repeating: "A sentence here. ", count: 2000)
        let block = SessionMentions.block([MentionEntry(token: "LUNA-14", kind: "board ticket", body: long)], tokens: 100)
        #expect(block.hasPrefix("\n\n" + SessionMentions.heading))
        #expect(block.contains("@LUNA-14 · board ticket"))
        #expect(block.count < 500)
        #expect(SessionMentions.block([], tokens: 100) == "")
    }

    @Test func appleRunsGetASmallerBudget() {
        #expect(SessionMentions.itemTokens(kind: .apple) < SessionMentions.itemTokens(kind: .claudeCode))
    }
}
