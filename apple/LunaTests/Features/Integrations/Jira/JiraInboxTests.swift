import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign

/// The study's Jira window as data: seven issues assigned to you (five on
/// the board), four done this week, two new from
/// the intake. Today is Sunday 1 November 2026, 09:00 in São Paulo.
enum JiraFixture {
    static let zone = TimeZone(identifier: "America/Sao_Paulo")!
    /// 2026-11-01 12:00 UTC: 09:00 in São Paulo.
    static let now = Date(timeIntervalSince1970: 1_793_534_400)

    static func issue(_ key: String, _ summary: String, status: String, _ category: JiraStatusCategory, type: String,
                      due: String? = nil, priority: String = "Medium", description: String = "",
                      comments: [JiraComment] = []) -> JiraIssue {
        JiraIssue(key: key, url: "https://acme.atlassian.net/browse/\(key)", summary: summary, description: description,
                  status: status, statusCategory: category, issueType: type, priority: priority, dueAt: due, comments: comments,
                  site: "acme.atlassian.net")
    }

    static let thread: [JiraComment] = [
        JiraComment(author: "Marta Kato", authorId: "M1", text: "Seen on 2.1.300 too.", created: "2026-10-28T13:05:00.000+0000"),
        JiraComment(author: "Higor Alves", authorId: "H1", text: "Repro: answer **Yes** in the terminal, the card stays.",
                    created: "2026-10-30T17:40:00.000+0000"),
        JiraComment(author: "Jordan Reyes", authorId: "J1", text: "Is `released` sent when the hook aborts?", created: "2026-10-31T11:12:00.000+0000"),
        JiraComment(author: "Marta Kato", authorId: "M1", text: "PR #29 fixes it for me.", created: "2026-11-01T11:40:00.000+0000"),
    ]

    static let assigned: [JiraIssue] = [
        issue("PLAT-412", "Notch keeps asking after the terminal answered", status: "In review", .indeterminate, type: "Bug",
              due: "2026-11-01", priority: "High",
              description: "When the user answers a permission prompt in the terminal, the notch card stays until clicked.\n\n## Acceptance criteria\n- [x] Terminal Yes closes the card\n- [x] Terminal No closes the card\n- [x] Background tasks show as waiting\n- [ ] Stale cards are put away",
              comments: thread),
        issue("PLAT-405", "Codex as an assistant engine", status: "In progress", .indeterminate, type: "Task", due: "2026-11-06"),
        issue("PLAT-399", "Usage pane counts Codex tokens", status: "In progress", .indeterminate, type: "Story", due: "2026-11-09"),
        issue("PLAT-421", "Board: fixed stages", status: "In refinement", .new, type: "Story"),
        issue("PLAT-418", "Session window redesign", status: "Ready", .new, type: "Task", due: "2026-11-12"),
        issue("PAN-77", "Warm agent pool size setting", status: "Backlog", .new, type: "Task"),
        issue("PLAT-430", "Dark DMG background is too light on Sonoma", status: "To do", .new, type: "Bug"),
    ]

    static let done: [JiraIssue] = (1...4).map { issue("PLAT-38\($0)", "Done \($0)", status: "Done", .done, type: "Task") }

    static let intake: [JiraIssue] = [
        issue("PLAT-440", "Notch shows the wrong buddy after sleep", status: "To do", .new, type: "Bug"),
        issue("PLAT-441", "Settings search", status: "To do", .new, type: "Story"),
        issue("PLAT-421", "Board: fixed stages", status: "In refinement", .new, type: "Story"),
    ]

    static let luna = BoardProject(name: "luna-notch", prefix: "LUNA", hue: 0)
    static let panda = BoardProject(name: "pandacode", prefix: "PAN", hue: 2)

    /// 2026-10-27, a Tuesday, 10:12 here.
    static let tuesday = now.addingTimeInterval(-5 * 86_400 + 1.2 * 3600)

    static var board: Board {
        var board = Board()
        board.projects = [luna, panda]
        func ticket(_ n: Int, _ key: String, _ column: String, branch: String? = nil) -> BoardTask {
            let issue = assigned.first { $0.key == key }!
            var t = BoardTask(number: n, title: issue.summary, columnId: column, order: Double(n))
            t.projectId = luna.id
            t.branch = branch
            t.jira = JiraLink(key: issue.key, url: issue.url, issueType: issue.issueType, status: issue.status, priority: issue.priority, dueAt: issue.dueAt)
            return t
        }
        let t41 = ticket(41, "PLAT-412", BoardStage.ship.rawValue, branch: "bug/PLAT-412")
        let t43 = ticket(43, "PLAT-399", BoardStage.build.rawValue)
        var gone = BoardTask(number: 30, title: "Old", columnId: BoardStage.done.rawValue, order: 0)
        gone.projectId = luna.id
        gone.completedAt = now
        gone.jira = JiraLink(key: "PLAT-300", url: "https://acme.atlassian.net/browse/PLAT-300", status: "Done")
        board.tasks = [t41, ticket(44, "PLAT-405", BoardStage.build.rawValue), t43, ticket(48, "PLAT-421", BoardStage.triage.rawValue),
                       ticket(47, "PLAT-418", BoardStage.plan.rawValue), gone]
        return board
    }

    static var inputs: JiraInputs {
        JiraInputs(assigned: assigned, doneThisWeek: done, intake: intake, board: board)
    }

    /// Platform's mapping, as the settings study draws it.
    static var platform: JiraProjectSettings {
        var s = JiraProjectSettings(projectKey: "PLAT")
        s.intakeJQL = "project = PLAT AND labels = luna AND status = Ready"
        s.setStatus("In refinement", for: .triage)
        s.setStatus("Ready", for: .approved)
        s.setStatus("In progress", for: .build)
        s.setStatus("In review", for: .verify)
        s.setStatus("In review", for: .ship)
        s.setStatus("Done", for: .done)
        return s
    }
}

struct JiraInboxTests {
    typealias F = JiraFixture

    private func rows(_ v: JiraView, _ inputs: JiraInputs = F.inputs) -> [JiraIssueItem] {
        JiraInbox.rows(v, inputs, now: F.now, timeZone: F.zone)
    }

    // MARK: Views, sections, counts

    @Test func assignedToMeIsTheStudysListByStatus() {
        let sections = JiraInbox.sections(rows(.assigned), view: .assigned)
        #expect(sections.map(\.title) == ["In progress", "To do", "Done this week"])
        #expect(sections.map(\.rows.count) == [3, 4, 4])
        #expect(sections[0].rows.map(\.issue.key) == ["PLAT-412", "PLAT-405", "PLAT-399"])
        #expect(sections.map(\.folded) == [false, false, true], "Done waits on no one: folded")
        #expect(JiraInbox.subtitle(sections) == "7 open · 5 on the board · by status")
    }

    @Test func eachRowCarriesItsTicketsTag() {
        let all = rows(.assigned)
        #expect(all.first { $0.issue.key == "PLAT-412" }?.ticket?.text == "LUNA-41 · Ship")
        #expect(all.first { $0.issue.key == "PLAT-405" }?.ticket?.text == "LUNA-44 · Build")
        #expect(all.first { $0.issue.key == "PLAT-399" }?.ticket?.text == "LUNA-43 · Build")
        #expect(all.first { $0.issue.key == "PAN-77" }?.ticket == nil, "unlinked: Import")
    }

    @Test func theSidebarCountsEachView() {
        let counts = JiraInbox.counts(F.inputs, now: F.now, timeZone: F.zone)
        #expect(counts[.assigned] == 7, "open issues only")
        #expect(counts[.intake] == 2, "PLAT-421 is on the board already")
        #expect(counts[.linked] == 5, "a done ticket's link isn't counted")
        #expect(counts[.dueThisWeek] == 2, "today and Friday; Monday week and the 12th are later")
    }

    @Test func eachViewHoldsItsIssues() {
        #expect(rows(.intake).map(\.issue.key) == ["PLAT-440", "PLAT-441"])
        #expect(rows(.dueThisWeek).map(\.issue.key) == ["PLAT-412", "PLAT-405"])
        #expect(Set(rows(.linked).map(\.issue.key)) == ["PLAT-412", "PLAT-405", "PLAT-399", "PLAT-421", "PLAT-418"])
        #expect(rows(.project("PAN")).map(\.issue.key) == ["PAN-77"])
        #expect(rows(.project("PLAT")).count == 6 + 4 + 2, "yours, done, linked and the intake's, once each")
        #expect(rows(.found).isEmpty)
        var found = F.inputs
        found.found = F.issue("OPS-9", "Elsewhere", status: "Open", .new, type: "Task")
        #expect(rows(.found, found).map(\.issue.key) == ["OPS-9"])
    }

    @Test func aLinkedIssueNotReadComesFromItsLink() {
        var inputs = F.inputs
        inputs.assigned = []
        let r = rows(.linked, inputs).first { $0.issue.key == "PLAT-412" }
        #expect(r?.issue.summary == "Notch keeps asking after the terminal answered", "the ticket's title")
        #expect(r?.issue.status == "In review")
        #expect(r?.issue.site == "acme.atlassian.net" && !(r?.issue.isWhole ?? true), "its site from its page, nothing read of it whole")
        #expect(r?.issue.dueAt == "2026-11-01")
    }

    @Test func theSearchAndTheFilterNarrow() {
        let all = rows(.assigned)
        #expect(JiraInbox.sections(all, view: .assigned, query: "plat-41").flatMap(\.rows).map(\.issue.key) == ["PLAT-412", "PLAT-418"])
        #expect(JiraInbox.sections(all, view: .assigned, query: "codex").flatMap(\.rows).map(\.issue.key) == ["PLAT-405", "PLAT-399"])
        #expect(JiraInbox.sections(all, view: .assigned, project: "PAN").flatMap(\.rows).map(\.issue.key) == ["PAN-77"])
        #expect(JiraInbox.sections(all, view: .assigned, query: "nothing like it").isEmpty)
    }

    @Test func foldedSectionsAreLeftOutOfTheArrowsUntilOpened() {
        let sections = JiraInbox.sections(rows(.assigned), view: .assigned)
        #expect(JiraInbox.order(sections, toggled: []).count == 7)
        #expect(JiraInbox.order(sections, toggled: [.done]).count == 11)
        #expect(JiraInbox.order(sections, toggled: [.progress]).first == "acme.atlassian.net/PLAT-421")
        #expect(JiraInbox.title(.done, view: .linked) == "Done")
    }

    @Test func theLozengeFollowsJirasCategory() {
        #expect(JiraLozenge.of(.new) == .todo)
        #expect(JiraLozenge.of(.indeterminate) == .progress)
        #expect(JiraLozenge.of(.done) == .done)
        #expect(JiraLozenge.of(nil) == .todo, "no category reads as To do")
        #expect(JiraIssueKind.of("Bug") == .bug && JiraIssueKind.of("Story") == .story && JiraIssueKind.of("Sub-task") == .task)
        #expect(JiraIssueKind.of(nil) == .task && JiraIssueKind.of("Spike") == .other)
    }

    // MARK: Due

    @Test func theDueDayInWords() {
        let due = { (d: String?) in JiraInbox.due(d, now: F.now, timeZone: F.zone) }
        #expect(due("2026-11-01") == JiraDue(text: "today", tone: .today))
        #expect(due("2026-11-02") == JiraDue(text: "Mon", tone: .plain))
        #expect(due("2026-11-06") == JiraDue(text: "Fri", tone: .plain))
        #expect(due("2026-11-08") == JiraDue(text: "Nov 8", tone: .plain), "a week out is a date")
        #expect(due("2026-10-31") == JiraDue(text: "yesterday", tone: .overdue))
        #expect(due("2026-10-29") == JiraDue(text: "Oct 29", tone: .overdue))
        #expect(due(nil) == JiraDue(text: "—", tone: .plain))
        #expect(due("soon") == JiraDue(text: "—", tone: .plain))
    }

    @Test func aDueDayEndsAt2359InTheAccountsZone() throws {
        let deadline = try #require(JiraInbox.deadline("2026-11-01", timeZone: F.zone))
        #expect(deadline == Date(timeIntervalSince1970: 1_793_588_340), "02:59 UTC on the 2nd")
        // 22:00 on the 1st in São Paulo is already the 2nd in UTC: still due today there.
        let late = Date(timeIntervalSince1970: 1_793_581_200)
        #expect(JiraInbox.due("2026-11-01", now: late, timeZone: F.zone).text == "today")
        #expect(JiraInbox.due("2026-11-01", now: late, timeZone: TimeZone(identifier: "UTC")!).text == "yesterday")
    }

    @Test func theInspectorsDueLineNamesTheCity() {
        #expect(JiraInbox.city("America/Sao_Paulo") == "São Paulo")
        #expect(JiraInbox.city("Europe/London") == "London")
        #expect(JiraInbox.city(nil) == nil && JiraInbox.city("Nowhere/Else") == nil)
        #expect(JiraInbox.dueLine(priority: "High", dueAt: "2026-11-01", now: F.now, timeZone: F.zone, city: "São Paulo")
                == "High · due today 23:59 (São Paulo)")
        #expect(JiraInbox.dueLine(priority: nil, dueAt: "2026-11-06", now: F.now, timeZone: F.zone, city: nil) == "due Fri 23:59")
        #expect(JiraInbox.dueLine(priority: "Low", dueAt: nil, now: F.now, timeZone: F.zone, city: "São Paulo") == "Low · no due date")
    }

    // MARK: The ticket's card

    @Test func theNextStepIsTheMappingsNextMove() {
        let s = F.platform
        #expect(JiraInbox.nextStep(stage: .ship, issueStatus: "In review", settings: s) == "Done → Done, when the PR merges")
        #expect(JiraInbox.nextStep(stage: .build, issueStatus: "In progress", settings: s) == "Verify → In review, when the work is verified")
        #expect(JiraInbox.nextStep(stage: .verify, issueStatus: "In review", settings: s) == "Done → Done, when the PR merges",
                "Ship wants the status it is in already: no move")
        #expect(JiraInbox.nextStep(stage: .intake, issueStatus: "To do", settings: s) == "Triage → In refinement, when Triage starts")
        #expect(JiraInbox.nextStep(stage: .done, issueStatus: "Done", settings: s) == nil)
        #expect(JiraInbox.nextStep(stage: .ship, issueStatus: "In review", settings: JiraProjectSettings()) == nil, "not linked")
    }

    @Test func theBranchIsTheTicketsOrThePatterns() {
        let issue = F.assigned[0]
        let t = F.board.tasks[0]
        #expect(JiraInbox.branch(ticket: t, issue: issue, settings: F.platform) == "bug/PLAT-412")
        var fresh = t; fresh.branch = nil
        #expect(JiraInbox.branch(ticket: fresh, issue: issue, settings: F.platform) == "bug/PLAT-412", "{type}/{key}")
        var bad = F.platform; bad.branch = "{slug}"
        #expect(JiraInbox.branch(ticket: fresh, issue: issue, settings: bad) == nil)
    }

    @Test func whenSaysTheTimeOnThisMacsClock() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = F.zone
        #expect(JiraInbox.when(F.now.addingTimeInterval(40 * 60), now: F.now, calendar: cal) == "today 09:40")
        #expect(JiraInbox.when(F.tuesday, now: F.now, calendar: cal) == "Tue 10:12")
        #expect(JiraInbox.when(F.now.addingTimeInterval(-86_400), now: F.now, calendar: cal) == "yesterday 09:00")
        #expect(JiraInbox.when(F.now.addingTimeInterval(-20 * 86_400), now: F.now, calendar: cal) == "Oct 12 09:00")
    }

    @Test func unlinkIsRefusedOnceABranchIsMade() {
        let board = F.board
        #expect(JiraUnlink.of(board.tasks[0]) == .branchMade("bug/PLAT-412"))
        #expect(JiraUnlink.of(board.tasks[0]).title == "Unlink · branch made")
        #expect(JiraUnlink.of(board.tasks[0]).help == "The ticket works on bug/PLAT-412, named from this issue")
        #expect(JiraUnlink.of(board.tasks[1]) == .unlink)
        #expect(JiraUnlink.of(nil) == .none && JiraUnlink.of(nil).title == "Link to a ticket…")
        var plain = board.tasks[1]; plain.jira = nil
        #expect(JiraUnlink.of(plain) == .none)
    }

    // MARK: Description and keys

    @Test func theDescriptionsTickBoxesAreItsCriteria() {
        let c = JiraInbox.criteria(F.assigned[0].description)
        #expect(c.body == "When the user answers a permission prompt in the terminal, the notch card stays until clicked.")
        #expect(c.checks.count == 4 && c.ticked == 3)
        #expect(c.line == "Acceptance criteria · 3 of 4 ticked")
        #expect(c.checks.last == JiraCriteria.Check(text: "Stale cards are put away", done: false))
        let none = JiraInbox.criteria("Just words.\n\n- a bullet")
        #expect(none.body == "Just words.\n\n- a bullet" && none.line == nil)
    }

    @Test func aKeyInTheSearchIsJirasKey() {
        #expect(JiraInbox.key(in: " plat-123 ") == "PLAT-123")
        #expect(JiraInbox.key(in: "PLAT") == nil && JiraInbox.key(in: "codex tokens") == nil)
    }

    @Test func theTicketsMapKeepsTheOpenOne() {
        var board = F.board
        var done = board.tasks[1]
        done.id = UUID(); done.completedAt = F.now
        board.tasks.append(done)
        let tickets = JiraInbox.tickets(in: board), issue = JiraIssue(key: "PLAT-405", url: "", summary: "", description: "")
        #expect(tickets.byKey["PLAT-405"]?.count == 2 && JiraInbox.ticket(of: issue, in: tickets)?.isDone == false, "the open ticket wins over a done one after it")
    }
}

/// The inspector's comments: the latest few, oldest first, the rest behind
/// "Show earlier"; Jira's stamp read as a date.
struct JiraCommentsTests {
    private func comment(_ n: Int) -> JiraComment {
        JiraComment(author: "A\(n)", authorId: nil, text: "c\(n)", created: "2026-10-2\(n)T09:00:00.000+0000")
    }

    @Test func theLatestFewShowAndTheRestWaitBehindShowEarlier() {
        let all = (1...7).map(comment)
        let folded = JiraInbox.comments(all, showAll: false)
        #expect(folded.shown.map(\.author) == ["A5", "A6", "A7"])
        #expect(folded.earlier == 4)
        let open = JiraInbox.comments(all, showAll: true)
        #expect(open.shown.count == 7 && open.earlier == 0)
        #expect(JiraInbox.comments(Array(all.prefix(2)), showAll: false).earlier == 0)
    }

    @Test func jirasStampIsReadWithItsOffset() {
        let d = JiraInbox.commentDate("2026-10-27T09:00:00.000+0000")
        #expect(d == ISO8601DateFormatter().date(from: "2026-10-27T09:00:00Z"))
        #expect(JiraInbox.commentDate("2026-10-27T09:00:00.000-0300") == ISO8601DateFormatter().date(from: "2026-10-27T12:00:00Z"))
        #expect(JiraInbox.commentDate("not a date") == nil)
    }

    @Test func theCardSaysHowMany() {
        #expect(JiraInbox.commentsTitle(0) == nil)
        #expect(JiraInbox.commentsTitle(1) == "Comments · 1")
        #expect(JiraInbox.commentsTitle(12) == "Comments · 12")
    }
}
