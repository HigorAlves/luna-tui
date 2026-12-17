import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Inbox → Slack: the tab (with no machine it says to connect one; its count and red; that it joins All,
/// the band's badge and the header), the list's groups and rows in the study's words, the thread's words,
/// the reply box, the foot, not set up and failed, the sidebar's line and the notch. The machine's items
/// are drawn as it sorted them; what is done to them is asked of it (`MachineSlackTests`).
@MainActor
struct InboxSlackTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000 + 7_200)

    // MARK: - The tab

    @Test func theTabCountsWhatIsOpenAndTurnsRed() {
        let s = SlackStudy.sections(now)
        let tab = InboxSlack.tab(sections: s)
        #expect(tab.id == "slack" && tab.label == "Slack" && tab.symbol == "bubble.left")
        #expect(tab.count == 4, "the study's 4: three need a reply, one waits on others; the settled don't count")
        #expect(tab.tone == .alarm, "a P0, two past their reply time")
        var calm = SlackItems.Sections()
        calm.needsReply = [SlackStudy.items(now)[2]]
        #expect(InboxSlack.tab(sections: calm).tone == .plain)
        calm.overdue = 1
        #expect(InboxSlack.tab(sections: calm).tone == .alarm)
        #expect(InboxSlack.needingYou(s).count == 3, "the notch counts what asks you")
    }

    @Test func itsCountJoinsAllTheBadgeAndTheHeader() {
        let board = (0..<6).map { n in
            Inbox.Item(kind: .waiting, taskId: UUID(), since: now.addingTimeInterval(Double(n)), ticket: "LUNA-\(n)", text: "waits on you")
        }
        let tab = InboxSlack.tab(sections: SlackStudy.sections(now))
        let chips = InboxMachine.chips(InboxMachine.rows(asks: board, items: []), more: [tab])
        #expect(chips.map(\.id) == ["all", "tickets", "slack"])
        #expect(chips[0].count == chips[1].count + chips[2].count && chips[1].count == 6, "All is the sum of the chips; this Mac's six held asks are tickets")
        #expect(tab.count == 4, "Slack's tab: what is open, waiting on others among it")
        // What needs you is one rule: what asks you (a reply, a decision), not what waits on others.
        let needs = Inbox.needsYouCount(board: board.count, slack: SlackStudy.sections(now), teams: nil)
        #expect(needs == 9, "six of the board's and Slack's three that ask you")
        #expect(Inbox.summary(count: needs).hasPrefix("9 need you"))
        #expect(Inbox.upNext(items: board, board: Board(), slack: SlackStudy.sections(now), teams: nil)?.count == 9, "Up next's, the same")
        #expect(InboxMachine.chip("slack", more: []) == "all", "Slack gone: All")
        #expect(InboxMachine.chip("slack", more: [tab]) == "slack" && InboxMachine.chip("failed", more: []) == "all")
        #expect(InboxSlack.title(slackShown: true) == "Inbox · Slack" && InboxSlack.title(slackShown: false) == "Inbox")
    }

    @Test func theHeadlineIsTheEngines() {
        var s = SlackSettings()
        s.quietHours = ChatQuietHours(start: 20 * 60, end: 8 * 60)
        #expect(SlackWords.headline(SlackStudy.sections(now), settings: s, now: now, calendar: ChatTestCalendar.utc) == "4 open · 2 past their reply time · quiet hours from 20:00")
        let inbox = SlackInbox(clock: { now }, calendar: ChatTestCalendar.utc)
        inbox.preview(state: .connected, items: SlackStudy.items(now))
        #expect(inbox.sections.open == 4 && inbox.isSetUp)
    }

    // MARK: - The list

    @Test func theGroupsAreTheStudysAndSettledFolds() {
        let s = SlackStudy.sections(now)
        let groups = InboxSlack.groups(s, open: [])
        #expect(groups.map(\.title) == ["Needs a reply", "Waiting on others", "Settled by your rules · 6"])
        #expect(groups.last?.detail == "(app posts, muted channels)" && groups.last?.folds == true && groups.last?.open == false)
        let ids = InboxSlack.ids(groups)
        #expect(ids.count == 4, "the settled stay folded")
        #expect(ids.first == s.needsReply.first?.id && s.needsReply.first?.author.name == "Mika Kato", "past its time first")
        #expect(InboxSlack.ids(InboxSlack.groups(s, open: ["settled"])).count == 10)
        var withDecide = s
        withDecide.decide = [SlackStudy.items(now)[2]]
        #expect(InboxSlack.groups(withDecide, open: []).map(\.title).prefix(3) == ["Needs a reply", "Decide", "Waiting on others"], "the engine's order")
    }

    @Test func theSelectionLandsOnTheRowThatTookItsPlace() {
        #expect(InboxSlack.next(after: "b", in: ["a", "b", "c"], now: ["a", "c"]) == "c")
        #expect(InboxSlack.next(after: "c", in: ["a", "b", "c"], now: ["a", "b"]) == "b", "the last one gone: the one before")
        #expect(InboxSlack.next(after: "a", in: ["a"], now: []) == nil)
        #expect(InboxSlack.next(after: nil, in: [], now: ["x", "y"]) == "x")
        #expect(InboxSlack.next(after: "y", in: ["x", "y"], now: ["x", "y"]) == "y")
    }

    @Test func theRowsSayWhatTheStudySays() {
        let items = SlackStudy.items(now)
        let mika = InboxSlack.row(items[0], now: now)
        #expect(mika.initials == "MK" && mika.author == "Mika Kato" && mika.badge == .init(label: "P0", style: .solid))
        #expect(mika.meta == "#incidents · thread · 2 mentions")
        #expect(mika.clock == .init(text: "12 m over", tone: .over))
        #expect(mika.text == "@higor beta.14 crashes on wake for two of us, can you look?")
        let joao = InboxSlack.row(items[1], now: now)
        #expect(joao.meta == "DM" && joao.badge?.style == .tint && joao.clock == .init(text: "4 m over", tone: .over))
        let ana = InboxSlack.row(items[2], now: now)
        #expect(ana.meta == "#luna-feedback" && ana.badge?.style == .grey && ana.clock == .init(text: "in 41 m", tone: .due))
        let rafa = InboxSlack.row(items[3], now: now)
        #expect(rafa.meta == "thread you're in" && rafa.clock == nil, "the machine says nothing is due")
        let app = InboxSlack.row(items[4], now: now)
        #expect(app.meta == "app post · settled by rule" && app.clock == .init(text: "no reply needed", tone: .quiet))
        #expect(app.avatarHex == InboxSlack.appHue && app.initials == "GH" && app.badge?.style == .faint)
        #expect(InboxSlack.badge(nil) == nil, "unsorted: no badge")
        #expect(InboxSlack.avatarHex(SlackStudy.mika) == InboxSlack.avatarHex(SlackStudy.mika), "the same person, the same tile")
        #expect(InboxSlack.avatarHues.contains(InboxSlack.avatarHex(SlackStudy.ana)))
    }

    // MARK: - The thread

    @Test func theThreadSaysWhereAndWhy() {
        let items = SlackStudy.items(now)
        #expect(InboxSlack.threadTitle(items[0]) == "#incidents · thread")
        #expect(InboxSlack.threadTitle(items[1]) == "DM with João Rocha")
        #expect(InboxSlack.threadTitle(items[2]) == "#luna-feedback")
        #expect(InboxSlack.threadTitle(SlackStudy.item(now, SlackChannel(id: "G1", name: "x", kind: .mpim), SlackStudy.ana, "hi",
                                                       minutesAgo: 1, .p2)) == "Group DM")
        #expect(SlackWords.why(items[0]) == "Why P0: the word \"crashes\" is on your always-P0 list · Mika is a VIP")
        #expect(InboxSlack.placeholder(items[0]) == "Reply in the thread as you…")
        #expect(InboxSlack.placeholder(items[1]) == "Reply in the DM as you…")
        let fallback = InboxSlack.messages(items[0], read: nil)
        #expect(fallback.map(\.author.name) == ["Tomás Lima", "Mika Kato"], "unread: the context, then the ask")
        let read = [SlackMessage(ts: "1", author: SlackStudy.mika, text: "a")]
        #expect(InboxSlack.messages(items[0], read: read) == read)
        let at = Date(timeIntervalSince1970: 1_800_000_000)   // 2027-01-15 08:00 UTC
        #expect(InboxSlack.time(SlackTs.ts(at.addingTimeInterval(-600)), now: at, calendar: ChatTestCalendar.utc) == "07:50")
        #expect(InboxSlack.time(SlackTs.ts(at.addingTimeInterval(-86_400)), now: at, calendar: ChatTestCalendar.utc) == "Yesterday 08:00")
        #expect(InboxSlack.time(SlackTs.ts(at.addingTimeInterval(-3 * 86_400)), now: at, calendar: ChatTestCalendar.utc) == "Jan 12 08:00")
    }

    @Test func aMessageIsDrawnFromTheMachinesFormattingOrItsPlainWords() {
        var m = SlackMessage(ts: "1", author: SlackStudy.mika, text: "plain")
        #expect(String(InboxSlack.attributed(m).characters) == "plain")
        var formatted = AttributedString("bold")
        formatted.inlinePresentationIntent = .stronglyEmphasized
        m.formatted = formatted
        #expect(InboxSlack.attributed(m) == formatted)
    }

    @Test func aThreadForTheMentionsAgentsIsQuotedAndLinked() {
        let item = SlackStudy.items(now)[0]
        #expect(SlackItems.quoted(item).hasPrefix("From Slack: @Mika Kato in #incidents · https://acme.slack.com/archives/C1/"))
        #expect(SlackItems.quoted(item).contains("> @Tomás Lima: Same here, MacBook Air M4.") && SlackItems.quoted(item).hasSuffix("can you look?"))
        #expect(SlackItems.ticketTitle(item) == "@higor beta.14 crashes on wake for two of us, can you look?")
    }

    // MARK: - The reply box and the foot

    @Test func theReplyBoxSaysWhenItSends() {
        let items = SlackStudy.items(now)
        #expect(InboxSlack.sendLabel(nudging: false) == "Reply" && InboxSlack.sendLabel(nudging: true) == "Send nudge")
        #expect(InboxSlack.sendLine(nudging: false, author: "Rafa Souza") == "Sends only when you press Reply")
        #expect(InboxSlack.offersNudge(items[3], now: now) && !InboxSlack.offersNudge(items[0], now: now), "Nudge: waiting on others only")
        #expect(InboxSlack.replyBlocker(setUp: true, text: "  ", sending: false) == "Write a reply first")
        #expect(InboxSlack.replyBlocker(setUp: false, text: "ok", sending: false) == "The Harness isn't connected: Settings → Integrations → Harness")
        #expect(InboxSlack.replyBlocker(setUp: true, text: "ok", sending: false) == nil)
        var drafted = items[2]
        drafted.triage?.draft = "  Love it, adding to the list. "
        #expect(InboxSlack.suggestion(drafted) == "Love it, adding to the list.")
        #expect(InboxSlack.suggestion(items[2]) == nil)
        let rows = InboxSlack.snoozeRows(now: now, calendar: ChatTestCalendar.utc)
        #expect(rows.map(\.title) == ["1 hour", "3 hours", "Tomorrow 9:00", "Next Monday 9:00"])
        #expect(rows[0].detail == "until 11:00" && rows[2].detail == "until Sat 09:00")
        #expect(InboxSlack.doneLine(items[0]) == "Done: Mika Kato in #incidents")
    }

    @Test func theFootOffersTheMachinesBacklogOrTheTicketItMade() {
        let item = SlackStudy.items(now)[0]
        #expect(InboxSlack.ticket(item, board: Board()) == .make(line: "→ the Harness's backlog, the thread linked"))
        var b = Board()
        let task = BoardTask(number: 1, title: "Crash on wake", columnId: BoardStage.triage.rawValue, order: 1)
        b.tasks = [task]
        var linked = item
        linked.linkedTicket = task.id
        guard case .open(let ticket, _) = InboxSlack.ticket(linked, board: b) else { Issue.record("Open ticket"); return }
        #expect(ticket == task.id)
    }

    @Test func aSuggestionFillsTheBoxOnceAndClearStaysCleared() {
        var item = SlackStudy.items(now)[1]
        item.triage?.draft = "Yes, this afternoon."
        let inbox = SlackInbox(clock: { now })
        inbox.preview(state: .connected, items: [item])
        let pane = InboxSlackPane(slack: inbox)
        pane.pick(item.id)
        #expect(pane.draft(item.id) == "Yes, this afternoon." && pane.suggested.contains(item.id))
        pane.clearSuggestion(item.id)
        pane.pick(nil)
        pane.pick(item.id)
        #expect(pane.draft(item.id).isEmpty && !pane.suggested.contains(item.id), "cleared stays cleared")
    }

    @Test func aNudgeFillsTheBoxAndGoesWhenTheMachineGoes() async throws {
        let inbox = SlackInbox(clock: { now })
        let items = SlackStudy.items(now)
        inbox.preview(state: .connected, items: items)
        let pane = InboxSlackPane(slack: inbox)
        let id = items[3].id
        pane.nudge(id)
        #expect(pane.draft(id) == InboxSlack.nudgeText && pane.nudging.contains(id))
        pane.cancelNudge(id)
        #expect(!pane.nudging.contains(id))
        pane.setDraft(id, "typed")
        inbox.preview(state: .notSetUp)
        try await Task.sleep(for: .milliseconds(30))
        #expect(pane.draft(id).isEmpty, "no machine: nothing typed is kept")
    }

    // MARK: - Not set up, failed

    @Test func noMachineSaysToConnectOneAndFailedSaysWhy() {
        let s = SlackStudy.sections(now)
        #expect(InboxSlack.notice(state: .notSetUp, sections: SlackItems.Sections(), reading: false) == .connect)
        #expect(InboxSlack.notice(state: .failed("ratelimited"), sections: s, reading: false) == .failed("ratelimited"))
        #expect(InboxSlack.notice(state: .connected, sections: s, reading: false) == nil)
        #expect(InboxSlack.notice(state: .checking, sections: SlackItems.Sections(), reading: false) == .reading)
        #expect(InboxSlack.notice(state: .connected, sections: SlackItems.Sections(), reading: false) == .empty)
        #expect(InboxSlack.failedLine("The machine can't read it", readAgo: "12 m ago")
                == "The machine can't read it. The list shows what was read 12 m ago.")
        #expect(InboxSlack.tab(sections: SlackItems.Sections()).count == 0, "failed or not set up, the tab stays and says why")
    }

    @Test func theSidebarSaysHowTheMachineReadsSlack() {
        let acme = SlackAccount(userId: "UME", name: "higor", team: "Acme", url: "https://acme.slack.com/")
        #expect(InboxSlack.foot(setUp: false, state: .notSetUp, socket: .off, account: nil, readEveryMinutes: 1) == nil)
        let live = InboxSlack.foot(setUp: true, state: .connected, socket: .connected, account: acme, readEveryMinutes: 1)
        #expect(live?.text == "Slack live · acme.slack.com" && live?.tone == .live)
        #expect(InboxSlack.foot(setUp: true, state: .connected, socket: .disconnected, account: acme, readEveryMinutes: 1)?.tone == .down)
        let off = InboxSlack.foot(setUp: true, state: .connected, socket: .off, account: acme, readEveryMinutes: 5)
        #expect(off?.text == "Slack · acme.slack.com" && off?.tone == .off && off?.help.contains("every 5 m") == true)
        #expect(InboxSlack.foot(setUp: true, state: .failed("x"), socket: .connected, account: acme, readEveryMinutes: 1)?.tone == .down)
    }

    // MARK: - The notch

    @Test func homeCountsSlacksAsksWithTheBoards() throws {
        let inbox = SlackInbox(clock: { now })
        inbox.preview(state: .connected, items: Array(SlackStudy.items(now).prefix(2)))
        let asks = InboxSlack.needingYou(inbox.sections)
        #expect(asks.count == 2, "the mention and the DM ask you")
        let line = try #require(Inbox.needsYou(board: Board(), slack: inbox))
        #expect(line.count == 2 && line.detail == "Slack" && line.title.hasPrefix("#incidents @Mika Kato:"))
        #expect(Inbox.upNextTab(board: Board(), slack: inbox) == "slack", "only Slack asks: Up next opens its tab")
        var i = UpNext.Inputs()
        i.inbox = line
        #expect(UpNext.lines(i).first?.text == "2 need you")
        inbox.preview(state: .notSetUp)
        #expect(Inbox.needsYou(board: Board(), slack: inbox) == nil && Inbox.upNextTab(board: Board(), slack: inbox) == Inbox.allTab,
                "no machine: no line, and the Inbox would open on All, never an empty tab")
    }

    @Test func theReplyBoxTakesTheCursorOnlyFromTheUser() {
        #expect(!InboxChat.takesCursor(asked: false, click: false), "a focus nobody asked for is handed back")
        #expect(InboxChat.takesCursor(asked: true, click: false), "Reply's key or button")
        #expect(InboxChat.takesCursor(asked: false, click: true), "a click in the box")
        #expect(InboxChat.takesCursor(asked: false, click: false, tab: true), "Tab moving the keyboard's focus to it")
    }
}
