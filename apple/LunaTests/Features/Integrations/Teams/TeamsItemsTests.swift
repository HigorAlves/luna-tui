import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// Teams' rules, pure: flags before rules, folding, splits and words, quiet with presence.
struct TeamsItemsTests {
    static let now = Date(timeIntervalSince1970: 1_800_000_600)
    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    static let channel = TeamsPlace(kind: .channel, id: "C1", teamId: "T1", name: "Platform › incidents")
    static let group = TeamsPlace(kind: .group, id: "G1", name: "Release sync", members: 5)
    static let rafa = TeamsAuthor(id: "URAFA", name: "Rafa Souza", isApp: false, email: "rafa@acme.com")

    private func input(_ text: String, author: TeamsAuthor = rafa, place: TeamsPlace = channel, flag: TeamsFlag? = nil,
                       mentionsMe: Bool = false, kind: TeamsItemKind = .channelPost) -> TeamsItems.RuleInput {
        TeamsItems.RuleInput(author: author, text: text, place: place, kind: kind, mentionsMe: mentionsMe, flag: flag, isOwn: false)
    }

    private func triage(_ v: TeamsItems.Verdict) -> ChatTriage? {
        if case .keep(_, let t, _) = v { return t }
        return nil
    }

    private func floor(_ v: TeamsItems.Verdict) -> ChatPriority? {
        if case .keep(let f, _, _) = v { return f }
        return nil
    }

    // MARK: - Importance → flags → priority

    @Test func importanceIsTeamsOwnFlag() {
        #expect(TeamsFlag(importance: "urgent") == .urgent)
        #expect(TeamsFlag(importance: "high") == .important)
        #expect(TeamsFlag(importance: "normal") == nil)
        #expect(TeamsFlag(importance: nil) == nil)
        #expect(TeamsFlag.urgent.label == "! URGENT" && TeamsFlag.important.label == "IMPORTANT")
        #expect(TeamsFlag.urgent.floor == .p0 && TeamsFlag.important.floor == .p1)
    }

    @Test func teamsFlagsComeBeforeTheRulesAndCanBeSwitchedOff() {
        var s = TeamsSettings()
        let urgent = TeamsItems.rules(input("ship it?", flag: .urgent), settings: s)
        #expect(floor(urgent) == .p0)
        #expect(triage(urgent)?.priority == .p0)
        #expect(triage(urgent)?.expectsReply == true, "flagged by a person: it asks you")
        #expect(triage(urgent)?.why == "Rafa marked it Urgent in Teams")

        let important = TeamsItems.rules(input("can we cut it", place: Self.group, flag: .important, kind: .groupChat), settings: s)
        #expect(triage(important)?.priority == .p1)

        s.useFlags = false
        let off = TeamsItems.rules(input("ship it?", flag: .urgent, mentionsMe: true), settings: s)
        #expect(floor(off) == nil)
        #expect(triage(off)?.priority == .p2)
        #expect(triage(off)?.why == "Rafa mentioned you")
    }

    @Test func theRulesRaiseItAndEmailMatchesAVip() {
        var s = TeamsSettings()
        s.rules.alwaysP0 = ["crash"]
        s.rules.vips = [ChatPerson(name: "Rafa Souza", email: "Rafa@Acme.com")]
        let word = TeamsItems.rules(input("wake crashes again", flag: .important), settings: s)
        #expect(floor(word) == .p0)
        #expect(triage(word)?.why == "Rafa marked it Important in Teams · \"crashes\" is on your always-P0 list · Rafa is a VIP")
        let vip = TeamsItems.rules(input("hello", mentionsMe: true), settings: s)
        #expect(floor(vip) == .p1, "a VIP, matched in Teams by email")
        var noEmail = s
        noEmail.rules.vips = [ChatPerson(name: "Rafa Souza")]
        #expect(floor(TeamsItems.rules(input("hello", mentionsMe: true), settings: noEmail)) == nil, "no email, no Teams id: matches nobody")
    }

    @Test func appsMutedChannelsAndReactionsAreSettled() {
        let s = TeamsSettings()
        let app = TeamsItems.rules(input("Pipeline #812 succeeded", author: TeamsAuthor(id: "ADO", name: "Azure DevOps", isApp: true)), settings: s)
        #expect(triage(app)?.category == .automated && triage(app)?.expectsReply == false && triage(app)?.by == .rules)
        var muted = input("lunch?")
        muted.muted = true
        #expect(triage(TeamsItems.rules(muted, settings: s))?.why == "a muted channel")
        let reaction = TeamsItems.rules(input("like on your message", kind: .reaction), settings: s)
        #expect(triage(reaction)?.category == .social)
        #expect(TeamsItems.rules(TeamsItems.RuleInput(author: Self.rafa, text: "x", place: Self.channel, kind: .channelPost,
                                                      mentionsMe: false, isOwn: true), settings: s) == .drop)
        let plain = TeamsItems.rules(input("FYI the deploy is done"), settings: s)
        #expect(triage(plain) == nil, "unsorted: for the model or no one")
    }

    @Test func mentionsOfYouATagAndBroadcastsOnlyWhereYouWatch() {
        var s = TeamsSettings()
        let mentions = [TeamsMention(id: 0, text: "Higor", userId: "UME"), TeamsMention(id: 1, text: "Mobile team", tag: "Mobile team"),
                        TeamsMention(id: 2, text: "General", conversation: "channel")]
        #expect(TeamsItems.matches(mentions, me: "UME", watched: false, settings: s) == ["me"])
        #expect(TeamsItems.matches(mentions, me: "UME", watched: true, settings: s) == ["me", "tag:Mobile team"])
        s.broadcasts = true
        #expect(TeamsItems.matches(mentions, me: "UME", watched: true, settings: s) == ["me", "tag:Mobile team", "broadcast:channel"])
        #expect(TeamsItems.matches(mentions, me: "UME", watched: false, settings: s) == ["me"], "@channel only in channels you watch")
        s.mentions = false
        #expect(TeamsItems.matches(mentions, me: "UME", watched: false, settings: s).isEmpty)
    }

    // MARK: - Folding

    private func incoming(_ id: String, _ message: String, at offset: Double, text: String = "hi", flag: TeamsFlag? = nil,
                          matched: [String] = ["watch"]) -> TeamsItems.Incoming {
        TeamsItems.Incoming(id: id, kind: .channelPost, place: Self.channel, author: Self.rafa, text: text, messageId: message,
                            at: Self.now.addingTimeInterval(offset), rootId: "P1", matched: matched, flag: flag)
    }

    @Test func aPostAndItsRepliesFoldIntoOneRowAndANewReplyAfterDoneBringsItBack() {
        var item = TeamsItems.fold(nil, incoming("post:T1:C1:P1", "P1", at: -300), now: Self.now).item
        item = TeamsItems.fold(item, incoming("post:T1:C1:P1", "R1", at: -200, text: "reply", flag: .important, matched: ["me"]), now: Self.now).item
        let urgent = TeamsItems.fold(item, incoming("post:T1:C1:P1", "R2", at: -100, text: "hotfix?", flag: .urgent), now: Self.now)
        #expect(urgent.retriage)
        item = urgent.item
        #expect(item.count == 3)
        #expect(item.text == "hotfix?")
        #expect(item.flag == .urgent, "the most pressing flag folded in")
        #expect(item.matched == ["watch", "me"])
        #expect(TeamsItems.fold(item, incoming("post:T1:C1:P1", "R1", at: -200), now: Self.now).retriage == false, "seen before")

        item.doneAt = Self.now
        let back = TeamsItems.fold(item, incoming("post:T1:C1:P1", "R3", at: 10), now: Self.now.addingTimeInterval(20)).item
        #expect(back.doneAt == nil)
        #expect(back.reopenedAt == Self.now.addingTimeInterval(20))
        #expect(back.count == 4)

        // Your reply marks it answered; someone else's reply after Done reopens it.
        var answered = TeamsItems.touch(back, .init(replies: 3, latestIsYours: true, latestAt: Self.now, asked: true), now: Self.now).item
        #expect(answered.youReplied && answered.youAsked)
        answered.doneAt = Self.now
        let moved = TeamsItems.touch(answered, .init(replies: 4, latestIsYours: false), now: Self.now.addingTimeInterval(60)).item
        #expect(moved.doneAt == nil && !moved.youReplied)
    }

    @Test func severalMentionsInOneChatAreOneRow() {
        let place = TeamsPlace(kind: .meeting, id: "M1", name: "Sprint review")
        func m(_ id: String, _ offset: Double) -> TeamsItems.Incoming {
            TeamsItems.Incoming(id: TeamsItems.chatId("M1"), kind: .meetingChat, place: place, author: Self.rafa, text: "@Higor \(id)",
                                messageId: id, at: Self.now.addingTimeInterval(offset), matched: ["meeting", "me"])
        }
        var item = TeamsItems.fold(nil, m("a", -50), now: Self.now).item
        item = TeamsItems.fold(item, m("b", -40), now: Self.now).item
        item = TeamsItems.fold(item, m("c", -30), now: Self.now).item
        #expect(item.id == "chat:M1" && item.count == 3 && item.text == "@Higor c")
    }

    // MARK: - Splits and words

    private func asked(_ id: String, priority: ChatPriority, at offset: Double, kind: TeamsItemKind = .channelPost,
                       place: TeamsPlace = channel) -> TeamsItem {
        TeamsItem(id: id, kind: kind, place: place, author: Self.rafa, text: "ask", messageId: id, at: Self.now.addingTimeInterval(offset),
                  triage: ChatTriage(priority: priority, category: .question, expectsReply: true, summary: "ask", why: "", by: .rules),
                  arrivedAt: Self.now)
    }

    @Test func splitsClocksAndTheStudysWords() {
        let s = TeamsSettings()
        let late = asked("a", priority: .p0, at: -780)            // due 10 m after: 3 m over
        let soon = asked("b", priority: .p1, at: -24 * 60, kind: .groupChat, place: Self.group)  // due in 6 m
        var waiting = asked("c", priority: .p2, at: -7200, kind: .chat, place: TeamsPlace(kind: .oneOnOne, id: "O1", name: "Tomás Lima"))
        waiting.youReplied = true
        waiting.youAsked = true
        waiting.repliedAt = Self.now.addingTimeInterval(-3600)
        var settled = asked("d", priority: .p3, at: -60)
        settled.triage = ChatTriage(priority: .p3, category: .automated, expectsReply: false, summary: "", why: "posted by an app", by: .rules)

        let sec = TeamsItems.sections([late, soon, waiting, settled], now: Self.now, settings: s)
        #expect(sec.needsReply.map(\.id) == ["a", "b"])
        #expect(sec.waitingOnOthers.map(\.id) == ["c"])
        #expect(sec.settled.map(\.id) == ["d"])
        #expect(sec.overdue == 1)
        #expect(sec.counts[.chats] == 2 && sec.counts[.channels] == 1 && sec.counts[.meetings] == 0)
        #expect(TeamsWords.trailing(late, now: Self.now, settings: s) == "3 m over")
        #expect(TeamsWords.trailing(soon, now: Self.now, settings: s) == "in 6 m")
        #expect(TeamsWords.trailing(waiting, now: Self.now, settings: s) == "you asked 1 h ago")
        #expect(TeamsWords.trailing(settled, now: Self.now, settings: s) == "no reply needed")
        #expect(TeamsWords.meta(soon, now: Self.now) == "Release sync · group chat · 5 people")
        #expect(TeamsWords.meta(settled, now: Self.now) == "connector post · settled by rule")
        var tagged = late
        tagged.matched = ["watch", "tag:Mobile team"]
        #expect(TeamsWords.meta(tagged, now: Self.now) == "Platform › incidents · @Mobile team")
        var replied = late
        replied.replies = 4
        #expect(TeamsWords.meta(replied, now: Self.now) == "Platform › incidents · post · 4 replies")
        #expect(TeamsWords.kindLine(replied) == "channel post · 4 replies")
        #expect(TeamsItems.sections([late, soon, waiting], filter: .chats, now: Self.now, settings: s).needsReply.map(\.id) == ["b"])
    }

    @Test func quietIsQuietHoursAndYourBusyOrDoNotDisturbInTeams() {
        var s = TeamsSettings()
        s.quietHours = nil
        let p0 = asked("a", priority: .p0, at: -10)
        let p1 = asked("b", priority: .p1, at: -10)
        let p2 = asked("c", priority: .p2, at: -10)
        func said(_ presence: TeamsPresence?, at date: Date = Self.now) -> [String] {
            TeamsItems.notices(before: [:], after: [p0, p1, p2], now: date, settings: s, presence: presence, calendar: Self.utc).map(\.itemId)
        }
        #expect(said(nil) == ["a", "b"], "P0 and P1 needing you are said")
        #expect(said(TeamsPresence(availability: "Busy")) == ["a", "b"])
        #expect(TeamsItems.threshold(now: Self.now, settings: s, presence: TeamsPresence(availability: "DoNotDisturb")) == .p1)
        #expect(TeamsItems.threshold(now: Self.now, settings: s, presence: TeamsPresence(availability: "Available")) == nil)
        s.quietHours = ChatQuietHours(start: 0, end: 24 * 60 - 1)
        #expect(said(TeamsPresence(availability: "Busy")) == ["a"], "quiet hours: P0 only")
        s.quietWithPresence = false
        s.quietHours = nil
        #expect(TeamsItems.threshold(now: Self.now, settings: s, presence: TeamsPresence(availability: "Busy")) == nil)
        #expect(TeamsWords.quiet(s, presence: TeamsPresence(availability: "Busy"), now: Self.now) == nil)
        s.quietWithPresence = true
        #expect(TeamsWords.quiet(s, presence: TeamsPresence(availability: "DoNotDisturb"), now: Self.now) == "you're on Do not disturb in Teams, so P1 and up")
        #expect(TeamsWords.status(TeamsPresence(availability: "Busy"), settings: s) == "Busy · P1 and up")
    }

    @Test func permissionsReadGrantedWaitingOrOff() {
        var s = TeamsSettings()
        s.granted = ["Chat.Read", "Presence.Read", "ChatMessage.Send", "ChannelMessage.Send", "User.Read"]
        #expect(s.grant(.chatRead) == .granted)
        #expect(s.grant(.send) == .granted)
        #expect(s.grant(.channelRead) == .waiting, "needs your admin")
        #expect(s.grant(.markRead) == .off)
        s.markRead = true
        #expect(s.grant(.markRead) == .waiting)
        #expect(s.scopes(channels: false).contains("Chat.ReadWrite"), "asked when you turn it on")
        s.granted.append("ChannelMessage.Read.All")
        #expect(s.grant(.channelRead) == .granted)
        s.channelsRefused = true
        #expect(s.grant(.channelRead) == .waiting)
        #expect(TeamsPermission.channelRead.caption == "ChannelMessage.Read.All · your admin approves it")
        #expect(!TeamsSettings.baseScopes.contains("ChannelMessage.Read.All"), "sign-in never needs an admin")
    }
}
