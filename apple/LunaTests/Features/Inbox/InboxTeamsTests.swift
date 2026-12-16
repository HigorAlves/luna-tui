import Testing
import Foundation
import SwiftUI
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// The Teams study's inbox ("Inbox → Teams"), as items: Rafa's URGENT P0
/// reply under Tomás's post in Platform › incidents, 3 m past its reply
/// time; Carla's IMPORTANT P1 in the Release sync group chat, due in 6 m;
/// Diego's P2 meeting chat in 48 m; Paulo's @Mobile team in Platform ›
/// releases in 52 m; Tomás's chat waiting on him since you asked 1 h ago;
/// and seven settled by your rules.
enum TeamsStudy {
    static let team = "T1"
    static let incidents = TeamsPlace(kind: .channel, id: "19:incidents", teamId: team, name: "Platform › incidents")
    static let releases = TeamsPlace(kind: .channel, id: "19:releases", teamId: team, name: "Platform › releases")
    static let releaseSync = TeamsPlace(kind: .group, id: "19:release-sync", name: "Release sync", members: 5)
    static let sprint = TeamsPlace(kind: .meeting, id: "19:sprint", name: "Sprint review", members: 6)
    static let tomasChat = TeamsPlace(kind: .oneOnOne, id: "19:me_tomas", name: "Tomás Lima", members: 2)
    static let rafa = TeamsAuthor(id: "URAFA", name: "Rafa Souza", isApp: false, email: "rafa@acme.com")
    static let tomas = TeamsAuthor(id: "UTOMAS", name: "Tomás Lima", isApp: false)
    static let mika = TeamsAuthor(id: "UMIKA", name: "Mika Kato", isApp: false, email: "mika@acme.com")
    static let carla = TeamsAuthor(id: "UCARLA", name: "Carla Borges", isApp: false)
    static let diego = TeamsAuthor(id: "UDIEGO", name: "Diego Melo", isApp: false)
    static let paulo = TeamsAuthor(id: "UPAULO", name: "Paulo Teixeira", isApp: false)
    static let devops = TeamsAuthor(id: "ADO", name: "Azure DevOps", isApp: true)
    static let postRoot = "1800000030000"
    static let postId = TeamsItems.postId(team: team, channel: incidents.id, root: postRoot)
    static let postURL = "https://teams.microsoft.com/l/message/19:incidents/1800000030000"

    static func at(_ now: Date, _ minutesAgo: Double) -> Date { now.addingTimeInterval(-minutesAgo * 60) }

    static func triage(_ p: ChatPriority, why: String, expects: Bool = true, by: ChatTriageSource = .rules,
                       category: ChatCategory = .question) -> ChatTriage {
        ChatTriage(priority: p, category: category, expectsReply: expects, summary: "", why: why, by: by)
    }

    static func items(_ now: Date) -> [TeamsItem] {
        let root = TeamsMessageView(id: postRoot, author: tomas, text: "beta.14: crash on wake, tracking here\nTwo reports from the team, crash log in the files tab.",
                                    at: at(now, 64), isRoot: true)
        let mikaReply = TeamsMessageView(id: "r2", author: mika, text: "Same on mine. Also on Slack #incidents, linking it there.", at: at(now, 39))
        var post = TeamsItem(id: postId, kind: .channelPost, place: incidents, author: rafa,
                             text: "@Higor wake crash is in the beta.14 crash reports too, need a yes or no on a hotfix",
                             messageId: "r4", at: at(now, 13), rootId: postRoot, rootAuthor: "Tomás Lima", count: 3, replies: 4,
                             matched: ["watch", "me"], flag: .urgent, context: [root, mikaReply], webUrl: postURL, arrivedAt: at(now, 13))
        post.triage = triage(.p0, why: "Rafa marked it Urgent in Teams · \"crash\" is on your always-P0 list")
        var carla = TeamsItem(id: TeamsItems.chatId(releaseSync.id), kind: .groupChat, place: releaseSync, author: carla,
                              text: "Can we cut beta.15 today, or wait for the hook fix?", messageId: "g1", at: at(now, 24), matched: ["group"],
                              flag: .important, webUrl: "https://teams.microsoft.com/l/chat/19:release-sync/0", arrivedAt: at(now, 24))
        carla.triage = triage(.p1, why: "Carla marked it Important in Teams")
        var diego = TeamsItem(id: TeamsItems.chatId(sprint.id), kind: .meetingChat, place: sprint, author: diego,
                              text: "@Higor can you send the deck you showed?", messageId: "m1", at: at(now, 12), matched: ["meeting", "me"],
                              webUrl: "https://teams.microsoft.com/l/chat/19:sprint/0", arrivedAt: at(now, 12))
        diego.triage = triage(.p2, why: "Diego mentioned you")
        var paulo = TeamsItem(id: TeamsItems.postId(team: team, channel: releases.id, root: "p1"), kind: .channelPost, place: releases, author: paulo,
                              text: "@Mobile team the changelog for 0.6 needs your line", messageId: "p1", at: at(now, 8), rootId: "p1",
                              rootAuthor: "Paulo Teixeira", matched: ["watch", "tag:Mobile team"], webUrl: "https://teams.microsoft.com/l/message/19:releases/p1",
                              arrivedAt: at(now, 8))
        paulo.triage = triage(.p2, why: "Paulo mentioned @Mobile team")
        var tomasItem = TeamsItem(id: TeamsItems.chatId(tomasChat.id), kind: .chat, place: tomasChat, author: tomas, text: "build is up",
                                  messageId: "o1", at: at(now, 70), matched: ["dm"], youReplied: true, youAsked: true,
                                  arrivedAt: at(now, 70), repliedAt: at(now, 60))
        tomasItem.triage = triage(.p2, why: "a chat from Tomás")
        var rows = [post, carla, diego, paulo, tomasItem]
        for n in 0..<7 {
            var app = TeamsItem(id: TeamsItems.postId(team: team, channel: releases.id, root: "ado\(n)"), kind: .channelPost, place: releases,
                                author: devops, text: "Pipeline luna-site #\(812 - n) succeeded", messageId: "ado\(n)", at: at(now, Double(20 + n)),
                                rootId: "ado\(n)", matched: ["watch"], arrivedAt: at(now, Double(20 + n)))
            app.triage = triage(.p3, why: "posted by an app", expects: false, category: .automated)
            rows.append(app)
        }
        return rows
    }

    /// The post's thread as Teams reads it: the post, then four replies.
    static func thread(_ now: Date) -> [TeamsMessageView] {
        [TeamsMessageView(id: postRoot, author: tomas, text: "beta.14: crash on wake, tracking here\nTwo reports from the team, crash log in the files tab.",
                          at: at(now, 64), isRoot: true),
         TeamsMessageView(id: "r1", author: diego, text: "Seeing it on the Air too.", at: at(now, 55)),
         TeamsMessageView(id: "r2b", author: carla, text: "Holding beta.15 until we know.", at: at(now, 47)),
         TeamsMessageView(id: "r2", author: mika, text: "Same on mine. Also on Slack #incidents, linking it there.", at: at(now, 39)),
         TeamsMessageView(id: "r4", author: rafa, text: "@Higor wake crash is in the beta.14 crash reports too, need a yes or no on a hotfix",
                          at: at(now, 13), flag: .urgent)]
    }

    static func sections(_ now: Date, settings: TeamsSettings = TeamsSettings()) -> TeamsItems.Sections {
        TeamsItems.sections(items(now), now: now, settings: settings)
    }

    /// Slack's side of the same crash: Mika's P0 in #incidents.
    static func slackMika(_ now: Date) -> SlackItem {
        var s = SlackStudy.item(now, SlackStudy.incidents, SlackStudy.mika, "@higor beta.14 crashes on wake for two of us, can you look?",
                                minutesAgo: 22, .p0, why: "the word \"crashes\" is on your always-P0 list", thread: true)
        s.context = [SlackMessage(ts: SlackStudy.ts(now, minutesAgo: 40), author: SlackStudy.tomas, text: "Same here, MacBook Air M4.")]
        return s
    }
}

/// Inbox → Teams: the tab (only once signed in, or failing with an account;
/// its count and red; that it joins All, the band's badge and the header),
/// the segment's counts, the list's groups and rows in the study's words
/// with Teams' flags, the thread (a post with its replies vs a chat), Make a
/// ticket through the board's add path (in Intake, linked, refused while it
/// exists), Reply, Done and Snooze as the engine's own calls against a fake
/// Graph, same ask in two tools, not set up / failed / waiting on admin,
/// the sidebar's line, the keys, the notch.
@MainActor
struct InboxTeamsTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore() -> BoardStore {
        let luna = try! LunaStore(mode: .local(.testHost), inMemory: true)
        return BoardStore(folders: ProjectFolders(defaults: nil))
    }

    private func makeTeams(_ fake: FakeGraph = FakeGraph()) -> (TeamsInbox, GraphWire) {
        let wire = GraphWire(route: { fake.answer($0) })
        let inbox = TeamsInboxTests.make(wire: wire)
        inbox.editSettings {
            $0.channels = [TeamsInboxTests.incidents]
            $0.rules.alwaysP0 = ["crash"]
        }
        return (inbox, wire)
    }

    private func makeSlack(items: [SlackItem] = [], signedIn: Bool = true) -> SlackInbox {
        let slack = SlackInbox(clock: { FakeGraph.now }, calendar: ChatTestCalendar.utc)
        slack.preview(state: signedIn ? .connected : .notSetUp, items: items)
        return slack
    }

    // MARK: - The tab

    @Test func theTabShowsOnceSignedInCountsWhatIsOpenAndTurnsRed() throws {
        let s = TeamsStudy.sections(now)
        #expect(!InboxTeams.shows(signedIn: false, state: .notSetUp, hasAccount: false), "no Teams tab until you sign in")
        #expect(InboxTeams.shows(signedIn: true, state: .connected, hasAccount: true))
        #expect(InboxTeams.shows(signedIn: false, state: .failed("Teams needs you to sign in again."), hasAccount: true),
                "the sign-in refused: the tab stays to say why")
        #expect(!InboxTeams.shows(signedIn: false, state: .failed("x"), hasAccount: false))
        #expect(InboxTeams.tab(shows: false, sections: s) == nil)
        let tab = try #require(InboxTeams.tab(shows: true, sections: s))
        #expect(tab.id == "teams" && tab.label == "Teams" && tab.symbol == "person.2")
        #expect(tab.count == 5, "four need a reply, one waits on others; the settled don't count")
        #expect(tab.tone == .alarm, "a P0, past its reply time")
        var calm = TeamsItems.Sections()
        calm.needsReply = [TeamsStudy.items(now)[2]]
        #expect(InboxTeams.tab(shows: true, sections: calm)?.tone == .plain)
        calm.overdue = 1
        #expect(InboxTeams.tab(shows: true, sections: calm)?.tone == .alarm)
        #expect(InboxTeams.needingYou(s).count == 4, "the notch counts what asks you")
    }

    @Test func itsCountJoinsAllTheBadgeAndTheHeader() throws {
        let board = (0..<6).map { n in
            Inbox.Item(kind: .waiting, taskId: UUID(), since: now.addingTimeInterval(Double(n)), ticket: "LUNA-\(n)", text: "waits on you")
        }
        let slack = InboxSlack.tab(sections: SlackStudy.sections(now))
        let teams = try #require(InboxTeams.tab(shows: true, sections: TeamsStudy.sections(now)))
        let chips = InboxMachine.chips(InboxMachine.rows(asks: board, items: []), more: [slack, teams])
        #expect(chips.map(\.id) == ["all", "tickets", "slack", "teams"])
        #expect(chips[0].count == chips.dropFirst().reduce(0) { $0 + $1.count } && chips[1].count == 6, "All is the sum of the chips; this Mac's six held asks are tickets")
        let needs = Inbox.needsYouCount(board: board.count, slack: SlackStudy.sections(now), teams: TeamsStudy.sections(now))
        #expect(needs == 6 + 3 + 4, "what asks you in both tools, with the board's; waiting on others counts on its tab only")
        #expect(Inbox.summary(count: needs).hasPrefix("13 need you"))
        #expect(Inbox.upNext(items: board, board: Board(), slack: SlackStudy.sections(now), teams: TeamsStudy.sections(now))?.count == 13,
                "Up next counts the same")
        #expect(InboxTeams.title == "Inbox · Teams")
        #expect(InboxMachine.chip("teams", more: []) == "all" && InboxMachine.chip("teams", more: [teams]) == "teams")
    }

    @Test func theSegmentCountsEachChipAndNarrowsTheList() async throws {
        let s = TeamsStudy.sections(now)
        #expect(InboxTeams.segments(s).map(\.label) == ["All", "Chats 2", "Channels 2", "Meetings 1"])
        let (inbox, _) = makeTeams()
        _ = await inbox.poll()
        #expect(InboxTeams.segments(inbox.sections).map(\.label) == ["All", "Chats 2", "Channels 1", "Meetings 1"], "the study's counts")
        let pane = InboxTeamsPane(teams: inbox, other: makeSlack())
        pane.setFilter(.channels)
        #expect(pane.sections.needsReply.map(\.id) == [TeamsInboxTests.postId])
        pane.setFilter(.meetings)
        #expect(pane.sections.needsReply.map(\.id) == [TeamsInboxTests.meetingId])
        pane.setFilter(.chats)
        #expect(pane.sections.needsReply.map(\.id) == [TeamsInboxTests.groupId] && pane.sections.waitingOnOthers.map(\.id) == [TeamsInboxTests.oneId])
    }

    // MARK: - The list

    @Test func theGroupsAreTheStudysAndSettledFolds() {
        let s = TeamsStudy.sections(now)
        let groups = InboxTeams.groups(s)
        #expect(groups.map(\.title) == ["Needs a reply", "Waiting on others", "Settled by your rules · 7"])
        #expect(groups.last?.detail == "(bots, connectors, muted channels, reactions)" && groups.last?.folds == true && groups.last?.open == false)
        let ids = InboxTeams.ids(groups)
        #expect(ids.count == 5, "the settled stay folded")
        #expect(ids.first == TeamsStudy.postId, "past its time first")
        #expect(InboxTeams.ids(InboxTeams.groups(s, settledOpen: true)).count == 12)
    }

    @Test func theRowsSayWhatTheStudySaysFlagsIncluded() {
        let settings = TeamsSettings()
        let items = TeamsStudy.items(now)
        let rafa = InboxTeams.row(items[0], now: now, settings: settings)
        #expect(rafa.initials == "RS" && rafa.author == "Rafa Souza" && rafa.badge == .init(label: "P0", style: .solid))
        #expect(rafa.flag == .urgent && TeamsFlag.urgent.label == "! URGENT")
        #expect(rafa.kind == .init(text: "Platform › incidents · post · 4 replies") && rafa.meta == nil)
        #expect(rafa.clock == .init(text: "3 m over", tone: .over))
        #expect(rafa.text == "@Higor wake crash is in the beta.14 crash reports too, need a yes or no on a hotfix")
        let carla = InboxTeams.row(items[1], now: now, settings: settings)
        #expect(carla.badge?.style == .tint && carla.flag == .important && TeamsFlag.important.label == "IMPORTANT")
        #expect(carla.kind == .init(text: "Release sync · group chat · 5 people"))
        #expect(carla.clock == .init(text: "due in 6 m", tone: .soon), "the last fifth of its 30 m: amber")
        let diego = InboxTeams.row(items[2], now: now, settings: settings)
        #expect(diego.kind == .init(text: "Sprint review · meeting chat", symbol: "video"))
        #expect(diego.clock == .init(text: "in 48 m", tone: .due) && diego.flag == nil)
        let paulo = InboxTeams.row(items[3], now: now, settings: settings)
        #expect(paulo.kind?.text == "Platform › releases · @Mobile team" && paulo.clock == .init(text: "in 52 m", tone: .due))
        let tomas = InboxTeams.row(items[4], now: now, settings: settings)
        #expect(tomas.meta == "chat" && tomas.kind == nil && tomas.clock == .init(text: "you asked 1 h ago", tone: .quiet))
        let app = InboxTeams.row(items[5], now: now, settings: settings)
        #expect(app.meta == "connector post · settled by rule" && app.clock == .init(text: "no reply needed", tone: .quiet))
        #expect(app.avatarHex == InboxChat.appHue && app.initials == "AD")
        #expect(InboxTeams.avatarHex(TeamsStudy.mika) == InboxChat.avatarHex(id: "UMIKA", isApp: false), "the same tile as in Slack")
    }

    // MARK: - The thread

    @Test func aPostShowsWithItsRepliesUnderItAndAChatAsPlainMessages() throws {
        let items = TeamsStudy.items(now)
        #expect(InboxTeams.threadTitle(items[0]) == "Platform › incidents" && TeamsWords.kindLine(items[0]) == "channel post · 4 replies")
        #expect(InboxTeams.threadTitle(items[1]) == "Release sync" && TeamsWords.kindLine(items[1]) == "group chat · 5 people")
        #expect(InboxTeams.threadTitle(items[4]) == "Chat with Tomás Lima")
        #expect(TeamsWords.why(items[0]) == "Why P0: Rafa marked it Urgent in Teams · \"crash\" is on your always-P0 list")

        let read = TeamsStudy.thread(now)
        guard case .post(let root, let earlier, let replies) = InboxTeams.layout(items[0], read: read, showEarlier: false) else {
            Issue.record("a post"); return
        }
        #expect(root?.author.name == "Tomás Lima" && earlier == 2, "the post, then \"2 earlier replies\"")
        #expect(replies.map(\.author.name) == ["Mika Kato", "Rafa Souza"] && replies.last?.flag == .urgent)
        #expect(InboxTeams.earlierLine(2) == "2 earlier replies" && InboxTeams.earlierLine(1) == "1 earlier reply")
        guard case .post(_, 0, let all) = InboxTeams.layout(items[0], read: read, showEarlier: true) else { Issue.record("opened"); return }
        #expect(all.count == 4)
        // Before it's read: what the inbox holds, the replies Teams counted beyond it said as earlier.
        guard case .post(let r0, let unseen, let held) = InboxTeams.layout(items[0], read: nil, showEarlier: false) else { Issue.record("held"); return }
        #expect(r0?.isRoot == true && held.map(\.id) == ["r2", "r4"] && unseen == 2)

        let chat = InboxTeams.layout(items[1], read: nil, showEarlier: false)
        #expect(chat == .chat([TeamsMessageView(id: "g1", author: TeamsStudy.carla, text: "Can we cut beta.15 today, or wait for the hook fix?",
                                                at: items[1].at, flag: .important)]))
        let parts = InboxTeams.rootParts(read[0].text)
        #expect(parts.subject == "beta.14: crash on wake, tracking here" && parts.body == "Two reports from the team, crash log in the files tab.")
        #expect(InboxTeams.rootParts("one line").subject == nil)
        let utc = ChatTestCalendar.utc
        #expect(InboxTeams.time(read[0], now: now, calendar: utc) == "06:56 · the post")
        #expect(InboxTeams.time(read[4], now: now, calendar: utc) == "07:47")
    }

    @Test func theThreadIsReadWhenPickedAndNeverKept() async throws {
        let (inbox, wire) = makeTeams()
        _ = await inbox.poll()
        let pane = InboxTeamsPane(teams: inbox, other: makeSlack())
        pane.pick(TeamsInboxTests.postId)
        await pane.loadThread(TeamsInboxTests.postId)
        let shown = try #require(pane.thread?.messages)
        #expect(shown.first?.isRoot == true && shown.first?.text == "beta.14: crash on wake, tracking here")
        #expect(shown.dropFirst().map(\.author.name) == ["Mika Kato", "Rafa Souza"])
        #expect(wire.calls(prefix: "/teams/").contains { $0.path.hasSuffix("/messages/\(FakeGraph.post)/replies") })
        #expect(!String(decoding: inbox.savedState ?? Data(), as: UTF8.self).contains("tracking here"), "never on disk")
    }

    // MARK: - The reply box and the foot

    @Test func theReplyBoxSaysWhereItGoesAndWhenItSends() {
        let items = TeamsStudy.items(now)
        #expect(InboxTeams.placeholder(items[0]) == "Reply to the post as you…")
        #expect(InboxTeams.placeholder(items[1]) == "Reply in the chat as you…")
        #expect(InboxTeams.sendLine(items[0]) == "Goes under Tomás's post, not as a new one · sends only when you press Reply")
        #expect(InboxTeams.sendLine(items[1]) == "Goes in the chat · sends only when you press Reply")
        #expect(InboxTeams.replyBlocker(items[0], signedIn: true, text: " ", sending: false) == "Write a reply first")
        #expect(InboxTeams.replyBlocker(items[0], signedIn: false, text: "ok", sending: false) == "Teams isn't signed in: Settings → Chat → Microsoft Teams")
        #expect(InboxTeams.replyBlocker(items[0], signedIn: true, text: "ok", sending: false) == nil)
        var orphan = items[0]
        orphan.rootId = nil
        #expect(InboxTeams.replyBlocker(orphan, signedIn: true, text: "ok", sending: false) == "This post can't be answered from Luna")
        #expect(InboxTeams.doneLine(items[0]) == "Done: Rafa Souza in Platform › incidents")
        var s = TeamsSettings()
        #expect(InboxTeams.doneHelp(items[1], settings: s) == "Done here; nothing is sent to Teams (D)")
        s.markRead = true
        s.granted = TeamsSettings.baseScopes + ["Chat.ReadWrite"]
        #expect(InboxTeams.doneHelp(items[1], settings: s) == "Done here, and the chat is marked read in Teams (D)")
        #expect(InboxTeams.doneHelp(items[0], settings: s) == "Done here; nothing is sent to Teams (D)", "a post has no read mark")
        #expect(InboxTeams.ticketLine(project: "luna-notch", post: true, also: "Slack") == "→ luna-notch Intake, the post and the Slack thread linked")
        #expect(InboxTeams.ticketLine(project: nil, post: false, also: nil) == "→ Intake, the chat linked")
    }

    @Test func replyDoneAndSnoozeAreTheEnginesCalls() async throws {
        let (inbox, wire) = makeTeams()
        _ = await inbox.poll()
        let pane = InboxTeamsPane(teams: inbox, other: makeSlack())
        let post = TeamsInboxTests.postId, group = TeamsInboxTests.groupId

        // Nothing is sent without your words and your click.
        await pane.send(post)
        #expect(wire.calls.filter { $0.method == "POST" }.isEmpty)

        pane.pick(post)
        pane.setDraft(post, "Yes, hotfix it")
        await pane.send(post)
        let posts = wire.calls.filter { $0.method == "POST" }
        #expect(posts.count == 1)
        #expect(posts[0].path == "/teams/\(FakeGraph.team)/channels/\(FakeGraph.channel)/messages/\(FakeGraph.post)/replies",
                "under the post, never as a new one")
        #expect(posts[0].json?["body"]?["content"] == "Yes, hotfix it")
        #expect(inbox.item(post)?.doneAt != nil && pane.draft(post).isEmpty)

        pane.setDraft(group, "Cut it")
        await pane.send(group)
        #expect(wire.calls.last?.path == "/chats/\(FakeGraph.group)/messages")

        inbox.undoDone(group)
        await pane.done(group)
        #expect(inbox.item(group)?.doneAt != nil && pane.lastDone?.line == "Done: Carla Borges in Release sync")
        #expect(wire.calls.filter { $0.path.hasSuffix("markChatReadForUser") }.isEmpty, "Mark read off: Done sends nothing")
        pane.undo()
        #expect(inbox.item(group)?.doneAt == nil && pane.lastDone == nil && pane.selected == group)

        let until = FakeGraph.now.addingTimeInterval(3_600)
        pane.snoozing = true
        pane.snooze(group, until: until)
        #expect(inbox.item(group)?.snoozedUntil == until && !pane.snoozing)
        #expect(inbox.sections.snoozed.map(\.id) == [group])
    }

    @Test func theKeysWalkAndAct() async throws {
        #expect(InboxTeams.key(for: .character("r")) == .reply && InboxTeams.key(for: .character("t")) == .ticket)
        #expect(InboxTeams.key(for: .character("d")) == .done && InboxTeams.key(for: .character("s")) == .snooze)
        #expect(InboxTeams.key(for: .character("o")) == .open && InboxTeams.key(for: .escape) == .close)
        #expect(InboxTeams.key(for: .character("d"), command: true) == nil)
        // The chat tabs' keys are one map, not Teams' own.
        let all: [BoardKeys.Key] = [.up, .down, .escape, .return] + "rtdsoaRTDSO".map { .character(String($0)) }
        for k in all {
            let chat: InboxChat.Key? = InboxChat.key(for: k)
            #expect(InboxTeams.key(for: k) == chat)
            #expect(InboxChat.key(for: k, option: true) == nil && InboxChat.key(for: k, control: true) == nil)
        }
        let (inbox, _) = makeTeams()
        _ = await inbox.poll()
        let pane = InboxTeamsPane(teams: inbox, other: makeSlack())
        let store = makeStore()
        pane.follow(InboxTeams.ids(InboxTeams.groups(inbox.sections)))
        let first = pane.selected
        #expect(first == TeamsInboxTests.postId)
        #expect(pane.perform(.down, store: store) && pane.selected != first)
        #expect(pane.perform(.up, store: store) && pane.selected == first)
        #expect(pane.perform(.snooze, store: store) && pane.snoozing)
        #expect(pane.perform(.close, store: store) && !pane.snoozing)
        #expect(!pane.perform(.close, store: store), "nothing to let go: the board's esc")
        let asks = pane.replyFocusAsks
        #expect(pane.perform(.reply, store: store) && pane.replyFocusAsks == asks + 1)
        #expect(pane.perform(.ticket, store: store) && pane.ticketDraft != nil)
    }

    // MARK: - Same ask, two tools

    @Test func theSameAskInSlackIsFoundOnlyWhenItIsClearlyTheSame() {
        let teams = TeamsStudy.items(now)
        let post = teams[0]
        let mika = TeamsStudy.slackMika(now)
        let others = SlackStudy.items(now).filter { $0.id != SlackStudy.items(now)[0].id }
        #expect(InboxTeams.sameAsk(post, other: ([mika] + others).map(\.chatAsk), teams: teams)?.id == mika.id, "beta.14, wake, crash: rare and shared")
        #expect(ChatSameAsk.words("@higor beta.14 crashes on wake, can you look?") == ["beta.14", "crash", "wake"])
        #expect(InboxTeams.sameAsk(teams[1], other: ([mika] + others).map(\.chatAsk), teams: teams) == nil, "Carla's release question isn't the crash")

        var late = mika
        late.ts = SlackStudy.ts(now, minutesAgo: 9 * 60)
        #expect(InboxTeams.sameAsk(post, other: [late].map(\.chatAsk), teams: teams) == nil, "hours apart: not the same moment")
        var twin = mika
        twin.id = "C9:\(mika.ts)"
        #expect(InboxTeams.sameAsk(post, other: [mika, twin].map(\.chatAsk), teams: teams) == nil, "two equally likely: no guess")
        var app = mika
        app.author = SlackStudy.github
        #expect(InboxTeams.sameAsk(post, other: [app].map(\.chatAsk), teams: teams) == nil, "an app's post is never the ask")
        var common = mika
        common.text = "can you look at this today?"
        common.context = []
        #expect(InboxTeams.sameAsk(post, other: [common].map(\.chatAsk), teams: teams) == nil, "common words prove nothing")

        // A word every other item uses isn't rare.
        #expect(ChatSameAsk.evidence("wake crash beta.14", "beta.14 crashes on wake", others: ["beta.14 wake crash"]) == 0)
        #expect(ChatSameAsk.evidence("see https://github.com/a/b/pull/27/", "https://github.com/a/b/pull/27?x=1 merged", others: []) >= 3)
        #expect(ChatSameAsk.evidence("LUNA-48 is stuck", "about LUNA-48", others: []) >= 3)
        #expect(ChatSameAsk.keys("UTF-8 and LUNA-48") == ["LUNA-48"])
    }

    /// Slack's item as the other tool's ask: its words, place, link and ref
    /// as Slack's own tab has them; the band reads nothing else of Slack.
    @Test func slacksItemIsAnAskInItsOwnWords() {
        let mika = TeamsStudy.slackMika(now)
        let ask = mika.chatAsk
        #expect(ask.tool == "Slack" && ask.id == mika.id && ask.ref == InboxSlack.ref(mika.id))
        #expect(ask.author == "Mika Kato" && ask.place == SlackWords.place(mika.channel) && ask.link == mika.permalink)
        #expect(ask.text == mika.text + "\n" + "Same here, MacBook Air M4." && ask.at == mika.date)
        #expect(!ask.isBot && ask.hydrated && !ask.settled && ask.doneAt == nil && ask.priority == .p0 && ask.linkedTicket == nil)
        let slack = makeSlack(items: [mika])
        #expect(slack.openAsks == [ask] && slack.ask(mika.id) == ask)
        #expect(makeSlack(items: [mika], signedIn: false).openAsks.isEmpty, "Slack not set up: no ask")
    }

    /// Teams' band works with any other tool as `ChatAskSource`, and with none.
    @Test func theBandTakesAnyOtherToolAndNone() throws {
        let store = makeStore()
        let wire = GraphWire(route: { _ in nil })
        let teams = TeamsInboxTests.make(wire: wire)
        teams.preview(state: .connected, signedIn: true, items: TeamsStudy.items(now))
        let post = try #require(teams.item(TeamsStudy.postId))
        #expect(InboxTeamsPane(teams: teams).sameAsk(post) == nil, "no other tool: no band")

        var zulip = TeamsStudy.slackMika(now).chatAsk
        zulip.tool = "Zulip"
        zulip.ref = "zulip:1"
        zulip.place = "#crashes"
        zulip.link = "https://zulip.example/1"
        let other = FakeAsks([zulip])
        let pane = InboxTeamsPane(teams: teams, other: other)
        #expect(pane.sameAsk(post) == zulip)
        #expect(InboxTeams.sameAsk(post, zulip, board: store.board).line == "The same ask is in Zulip: Mika Kato, #crashes, P0. One ticket can link both.")
        #expect(InboxTeams.ticket(post, board: store.board, also: zulip) == .make(line: "→ Intake, the post and the Zulip thread linked"))
        #expect(pane.makeTicket(post.id, store: store))
        let draft = try #require(pane.ticketDraft)
        #expect(draft.brief.hasSuffix("Also in Zulip: @Mika Kato in #crashes · https://zulip.example/1"))
        let made = try #require(pane.created(draft, store: store))
        #expect(other.links == [zulip.id: made.id], "linked through the source")
        pane.showOther(zulip.id)
        #expect(other.shown == [zulip.id])
    }

    // MARK: - Not set up, failed, waiting on admin

    @Test func failedSaysWhyAndChannelsWaitingOnAdminSayItQuietly() {
        let s = TeamsStudy.sections(now)
        #expect(InboxTeams.notice(state: .failed("Teams needs you to sign in again."), signedIn: false, sections: s, filter: .all,
                                  reading: false, channelsWaiting: false) == .failed("Teams needs you to sign in again.", signIn: true))
        #expect(InboxTeams.notice(state: .failed("Graph answered HTTP 500"), signedIn: true, sections: s, filter: .all,
                                  reading: false, channelsWaiting: false) == .failed("Graph answered HTTP 500", signIn: false))
        #expect(InboxTeams.failedHint(signIn: true).contains("sign in again in Settings → Chat → Microsoft Teams"))
        #expect(InboxTeams.failedHint(signIn: false) == "Luna reads it again at the next read, or now with Read now.")
        #expect(InboxTeams.notice(state: .connected, signedIn: true, sections: s, filter: .all, reading: false, channelsWaiting: false) == nil)
        let empty = TeamsItems.Sections()
        #expect(InboxTeams.notice(state: .connected, signedIn: true, sections: empty, filter: .all, reading: true, channelsWaiting: false) == .reading)
        guard case .empty(let line, waiting: true) = InboxTeams.notice(state: .connected, signedIn: true, sections: empty, filter: .channels,
                                                        reading: false, channelsWaiting: true) else { Issue.record("empty"); return }
        #expect(line.hasPrefix("Channels wait on your admin"))
        #expect(InboxTeams.emptyLine(.channels, channelsWaiting: false) == "No post in the channels you follow needs you.")
        #expect(InboxTeams.notice(state: .connected, signedIn: true, sections: empty, filter: .chats, reading: false, channelsWaiting: true)
                == .empty("No chat needs you.", waiting: false))
        #expect(InboxTeams.pickLine(open: 0, filter: .channels) == "Nothing in Channels needs you.")
        #expect(InboxTeams.pickLine(open: 2, filter: .all) == "Pick a row to read it.")
    }

    @Test func theSidebarSaysWhenTeamsWasRead() {
        let acme = TeamsInboxTests.account
        let s = TeamsSettings()
        #expect(InboxTeams.foot(shows: false, state: .notSetUp, lastRead: nil, account: nil, settings: s, now: now) == nil)
        let fresh = InboxTeams.foot(shows: true, state: .connected, lastRead: now.addingTimeInterval(-40), account: acme, settings: s, now: now)
        #expect(fresh?.text == "Teams read 40 s ago · Acme" && fresh?.tone == .live)
        #expect(InboxTeams.foot(shows: true, state: .connected, lastRead: now.addingTimeInterval(-600), account: acme, settings: s, now: now)?.tone == .down)
        #expect(InboxTeams.foot(shows: true, state: .connected, lastRead: nil, account: acme, settings: s, now: now)?.tone == .off)
        let failed = InboxTeams.foot(shows: true, state: .failed("x"), lastRead: nil, account: acme, settings: s, now: now)
        #expect(failed?.text == "Teams can't be read · Acme" && failed?.tone == .down)
    }

    // MARK: - The notch

    @Test func homeCountsTeamsAsksWithTheBoardsAndSlacks() async throws {
        let (inbox, _) = makeTeams()
        _ = await inbox.poll()
        let noSlack = makeSlack(signedIn: false)
        #expect(InboxTeams.needingYou(inbox.sections).count == 3, "the post, the group chat and the meeting ask you")
        let line = try #require(Inbox.needsYou(board: Board(), slack: noSlack, teams: inbox))
        #expect(line.count == 3 && line.detail == "Teams" && line.title.hasPrefix("Platform › incidents @Rafa Souza:"))
        #expect(Inbox.upNextTab(board: Board(), slack: noSlack, teams: inbox) == "teams", "only Teams asks: Up next opens its tab")
        let slack = makeSlack(items: SlackStudy.items(FakeGraph.now))
        let both = try #require(Inbox.needsYou(board: Board(), slack: slack, teams: inbox))
        #expect(both.count == 3 + InboxSlack.needingYou(slack.sections).count)
        #expect(Inbox.chatFirst(slack: .p1, slackAsks: true, teams: .p0, teamsAsks: true) == "teams")
        #expect(Inbox.chatFirst(slack: .p0, slackAsks: true, teams: .p0, teamsAsks: true) == "slack", "Slack's on a tie")
        inbox.signOut()
        #expect(Inbox.needsYou(board: Board(), slack: noSlack, teams: inbox) == nil
                && Inbox.upNextTab(board: Board(), slack: noSlack, teams: inbox) == Inbox.allTab)
    }
}

/// Another chat tool, as Teams' band reaches it: no Slack in it.
@MainActor
final class FakeAsks: ChatAskSource {
    var asks: [ChatAsk]
    private(set) var links: [String: UUID] = [:]
    private(set) var shown: [String] = []

    init(_ asks: [ChatAsk]) { self.asks = asks }

    var openAsks: [ChatAsk] { asks }
    func ask(_ id: String) -> ChatAsk? { asks.first { $0.id == id } }
    func linked(_ id: String, ticket: UUID?) {
        links[id] = ticket
        if let i = asks.firstIndex(where: { $0.id == id }) { asks[i].linkedTicket = ticket }
    }
    func showAsk(_ id: String) { shown.append(id) }
}
