import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Jira in Luna's window, on the machine's reads: the mode switch, an issue asked for while the
/// window was closed, a key shown in the view that holds it or looked up.
@MainActor
struct JiraWindowTests {
    typealias F = JiraFixture
    private let machine = StubJiraMachine()

    private func make() -> (JiraWindow, JiraStore) {
        let jira = JiraStore()
        var reads = JiraMachineReads(sites: [JiraSiteFacts(site: "acme.atlassian.net")], assigned: F.assigned, doneThisWeek: F.done, state: .connected, readAt: F.now)
        reads.projects = [F.luna.id: F.platform, F.panda.id: JiraProjectSettings(projectKey: "PAN")]
        jira.preview(reads, machine: machine)
        let board = F.board
        return (JiraWindow(jira: jira, live: true, board: { board }), jira)
    }

    // MARK: The mode

    @Test func jiraIsOneOfTheSwitchsModes() {
        let jira = AgentsView.modes(gitBadge: 3).first { $0.mode == .jira }
        #expect(jira != nil, "Jira is one of the modes")
        #expect(jira?.badge == nil)
    }

    @Test func theWindowOpensOnJiraWhenItWasAskedLast() {
        #expect(AgentsView.openingMode(.board, board: false, git: false, jira: true) == .jira)
        #expect(AgentsView.openingMode(.git, board: false, git: false, jira: false) == .git)
    }

    @Test func jiraAskedForIsKeptUntilTheWindowShowsIt() {
        let nav = BoardNavigator()
        #expect(!nav.takeJira())
        let asks = nav.jiraAsks
        nav.showJira()
        #expect(nav.jiraAsks == asks + 1 && nav.jiraPending)
        #expect(nav.takeJira(), "a window built afresh reads it as it appears")
        #expect(!nav.takeJira(), "once")

        nav.showJira()
        nav.show(task: UUID())
        #expect(!nav.takeJira(), "the board asked after: the board wins")
        nav.showJira()
        nav.showGit()
        #expect(!nav.takeJira() && nav.takeGit(), "Git asked after: Git wins")
        nav.showGit()
        nav.showJira()
        #expect(!nav.takeGit() && nav.takeJira(), "and the other way round")
    }

    // MARK: Showing a key

    @Test func aKeyIsShownInTheViewThatHoldsIt() {
        let (window, _) = make()
        window.query = "something"
        window.show(key: "acme.atlassian.net/PLAT-421")
        #expect(window.view == .assigned && window.selected == "acme.atlassian.net/PLAT-421" && window.query.isEmpty)

        window.toggled = []
        window.show(key: "acme.atlassian.net/PLAT-382")
        #expect(window.selected == "acme.atlassian.net/PLAT-382" && window.toggled.contains(.done), "Done opened to show it")
        #expect(window.pick(in: window.listed(now: F.now))?.issue.key == "PLAT-382")
    }

    @Test func anIntakeKeyIsShownInNewFromIntake() {
        let (window, _) = make()
        window.preview(intake: F.intake)
        window.show(key: "acme.atlassian.net/PLAT-440")
        #expect(window.view == .intake && window.selected == "acme.atlassian.net/PLAT-440")
    }

    @Test func aKeyNotReadIsLookedUpOnTheMachineAndHeldWhileShown() async {
        let (window, _) = make()
        machine.issues["acme.atlassian.net/PLAT-123"] = F.issue("PLAT-123", "Elsewhere", status: "Open", .new, type: "Task")
        await window.lookUp("acme.atlassian.net/PLAT-123")
        #expect(machine.asked == ["issue acme.atlassian.net/PLAT-123"])
        #expect(window.view == .found && window.found?.key == "PLAT-123" && window.selected == "acme.atlassian.net/PLAT-123")
        window.view = .assigned
        #expect(window.found == nil, "left, it is let go")
    }

    @Test func aFailedLookUpSaysWhyInTheMachinesWords() async {
        let (window, _) = make()
        await window.lookUp("acme.atlassian.net/PLAT-999")
        #expect(window.view == .assigned && window.found == nil)
        #expect(window.lookFailure == "Jira has no issue PLAT-999")
    }

    @Test func theSearchsReturnJumpsOnlyForAKey() {
        let (window, _) = make()
        window.view = .linked
        window.query = "codex"
        window.submit()
        #expect(window.query == "codex" && window.view == .linked, "one word only narrows")
        window.query = "pan-77"
        window.submit()
        #expect(window.view == .assigned && window.selected == "acme.atlassian.net/PAN-77")
    }

    // MARK: The window's reads

    @Test func theIntakeIsWhatTheMachineReadWithNoReadOfItsOwn() {
        let jira = JiraStore()
        let window = JiraWindow(jira: jira, live: true, board: { F.board })
        #expect(!window.intakeRead && window.intake.isEmpty)
        jira.preview(JiraMachineReads(sites: [JiraSiteFacts(site: "acme.atlassian.net")], intake: F.intake, state: .connected, readAt: F.now), machine: machine)
        #expect(window.intake.count == 3 && window.intakeRead)
        #expect(machine.asked.isEmpty, "the machine reads intakes, never the window")
    }

    @Test func nothingIsReadFromTheTestHostsWindow() async {
        let jira = JiraStore()
        jira.preview(nil, machine: machine)
        let window = JiraWindow(jira: jira, live: false, board: { F.board })
        await window.lookUp("acme.atlassian.net/PLAT-1")
        await window.loadDetail("acme.atlassian.net/PLAT-1")
        await window.refresh()
        #expect(machine.asked.isEmpty)
    }

    @Test func thePickedIssueIsReadWholeOnTheMachine() async {
        let (window, _) = make()
        machine.issues["acme.atlassian.net/PLAT-412"] = F.issue("PLAT-412", "Whole", status: "Open", .new, type: "Task")
        window.selected = "acme.atlassian.net/PLAT-412"
        await window.loadDetail("acme.atlassian.net/PLAT-412")
        #expect(window.detail?.summary == "Whole")
        await window.loadDetail("acme.atlassian.net/PLAT-405")
        #expect(window.detail == nil, "another pick lets it go")
    }

    @Test func aPickThatCannotBeReadSaysWhy() async {
        let (window, _) = make()
        window.selected = "acme.atlassian.net/PLAT-9"
        await window.loadDetail("acme.atlassian.net/PLAT-9")
        #expect(window.detail == nil)
        #expect(window.detailFailure?.id == "acme.atlassian.net/PLAT-9" && window.detailFailure?.words == "Jira has no issue PLAT-9", "said, not an empty space")
        machine.issues["acme.atlassian.net/PLAT-412"] = F.issue("PLAT-412", "Whole", status: "Open", .new, type: "Task")
        window.selected = "acme.atlassian.net/PLAT-412"
        await window.loadDetail("acme.atlassian.net/PLAT-412")
        #expect(window.detail?.summary == "Whole" && window.detailFailure == nil, "a pick that reads lets the last failure go")
    }

    @Test func aCommentPostedReadsThePickAgain() async {
        let (window, _) = make()
        let id = "acme.atlassian.net/PLAT-412"
        machine.issues[id] = F.issue("PLAT-412", "Whole", status: "Open", .new, type: "Task")
        window.selected = id
        await window.loadDetail(id)
        await window.loadDetail(id)
        #expect(machine.asked.filter { $0.hasPrefix("issue") }.count == 1, "the same pick is read once")
        await window.reread(id)
        #expect(machine.asked.filter { $0.hasPrefix("issue") }.count == 2, "after a comment, the thread is read again")
        await window.reread("acme.atlassian.net/PLAT-9")
        #expect(machine.asked.filter { $0.hasPrefix("issue") }.count == 2, "only the issue shown")
    }

    @Test func thePickSettlesOnTheFirstRowShown() {
        let (window, _) = make()
        window.selected = "nothing"
        window.settle(window.listed(now: F.now).order)
        #expect(window.selected == "acme.atlassian.net/PLAT-412")
    }

    @Test func theSidebarsProjectsAreTheSetUpOnes() {
        let (window, _) = make()
        #expect(Set(window.projects().map(\.key)) == ["PLAT", "PAN"])
        #expect(window.timeZone == .current, "this Mac's until the machine says who the account is")
    }
}
