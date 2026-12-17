import Testing
import LunaCore
import Foundation
@testable import Luna
import LunaDesign
@testable import BuddyEngine

/// An organization for the inbox to read: Carla's IMPORTANT question in
/// the Release sync group chat, Tomás's 1:1 where you asked last, Diego's
/// @mention in a meeting chat, and Platform › incidents with Tomás's post,
/// Mika's reply and Rafa's URGENT one, plus a connector's post.
final class FakeGraph: @unchecked Sendable {
    static let t0: Double = 1_800_000_000   // 2027-01-15 08:00 UTC
    static let now = Date(timeIntervalSince1970: t0 + 600)
    static func iso(_ offset: Double) -> JSONValue {
        .string(TeamsClient.iso(Date(timeIntervalSince1970: t0 + offset)))
    }

    static let group = "19:release@thread.v2"
    static let oneOnOne = "19:me_tomas@unq.gbl.spaces"
    static let meeting = "19:meeting_sprint@thread.v2"
    static let team = "T1"
    static let channel = "19:c0ffee@thread.tacv2"
    static let post = "1800000030000"

    static func user(_ id: String, _ name: String) -> JSONValue { ["user": ["id": .string(id), "displayName": .string(name), "userIdentityType": "aadUser"]] }

    static func message(_ id: String, _ offset: Double, from: JSONValue, html: String, importance: String = "normal",
                        mentions: [JSONValue] = [], replyTo: String? = nil, webUrl: String? = nil) -> JSONValue {
        var m: [String: JSONValue] = ["id": .string(id), "messageType": "message", "createdDateTime": iso(offset),
                                      "lastModifiedDateTime": iso(offset), "importance": .string(importance), "from": from,
                                      "body": ["contentType": "html", "content": .string(html)], "mentions": .array(mentions)]
        if let replyTo { m["replyToId"] = .string(replyTo) }
        if let webUrl { m["webUrl"] = .string(webUrl) }
        return .object(m)
    }

    static func mentionOfMe(_ n: Int = 0) -> JSONValue {
        ["id": .number(Double(n)), "mentionText": "Higor", "mentioned": ["user": ["id": "UME", "displayName": "Higor Alves"]]]
    }

    private let lock = NSLock()
    private var chatMessages_: [String: [JSONValue]] = [
        group: [message("g1", 120, from: user("UCARLA", "Carla Borges"), html: "<p>Can we cut beta.15 today, or wait for the hook fix?</p>",
                        importance: "high")],
        oneOnOne: [message("o1", 60, from: user("UTOMAS", "Tomás Lima"), html: "build is up"),
                   message("o2", 200, from: user("UME", "Higor Alves"), html: "can you send the notarization log?")],
        meeting: [message("m1", 300, from: user("UDIEGO", "Diego Melo"), html: "<at id=\"0\">Higor</at> can you send the deck you showed?",
                          mentions: [mentionOfMe()])],
    ]
    private var replies_: [JSONValue] = [
        message("r1", 100, from: user("UMIKA", "Mika Kato"), html: "Same on mine.", replyTo: post),
        message("r2", 400, from: user("URAFA", "Rafa Souza"), html: "<at id=\"0\">Higor</at> wake crash is in the beta.14 crash reports too, need a yes or no on a hotfix",
                importance: "urgent", mentions: [mentionOfMe()], replyTo: post),
    ]
    private var presence_ = "Busy"
    private var forbidChannels_ = false
    private var throttles_ = 0
    var refuseFirst = false
    var refuseAll = false
    /// Every Graph call answers 401, even with a renewed token (the token endpoint still answers).
    var refuseGraph = false
    private var refused = false
    private var tokenOffline_ = false
    private var forbidden_: Set<String> = []
    private var gone_: Set<String> = []
    private var broken_: Set<String> = []
    private var tokenWords_: String? = nil

    /// login.microsoftonline.com can't be reached (offline).
    var tokenOffline: Bool { get { lock.withLock { tokenOffline_ } } set { lock.withLock { tokenOffline_ = newValue } } }
    /// Microsoft's token endpoint answers 400 `invalid_request` with these words.
    var tokenWords: String? { get { lock.withLock { tokenWords_ } } set { lock.withLock { tokenWords_ = newValue } } }
    /// Channels (by channel id) that answer 403 though the scope is granted.
    var forbidden: Set<String> { get { lock.withLock { forbidden_ } } set { lock.withLock { forbidden_ = newValue } } }
    /// Posts and chats (by id) Teams no longer has: 404.
    var gone: Set<String> { get { lock.withLock { gone_ } } set { lock.withLock { gone_ = newValue } } }
    /// Posts and chats (by id) that answer 500.
    var broken: Set<String> { get { lock.withLock { broken_ } } set { lock.withLock { broken_ = newValue } } }

    /// People only `/users/{id}` knows (in no chat): their emails.
    static let directory = ["UNINA": "nina@acme.com", "URAFA": "rafa@acme.com"]
    static let releases = "19:releases@thread.tacv2"
    static let appPost = "1800000050000"

    var presence: String { get { lock.withLock { presence_ } } set { lock.withLock { presence_ = newValue } } }
    var forbidChannels: Bool { get { lock.withLock { forbidChannels_ } } set { lock.withLock { forbidChannels_ = newValue } } }
    /// The next N calls to /me/chats answer 429 with Retry-After: 2.
    var throttles: Int { get { lock.withLock { throttles_ } } set { lock.withLock { throttles_ = newValue } } }

    func add(chat: String, _ m: JSONValue) { lock.withLock { chatMessages_[chat, default: []].append(m) } }
    func addReply(_ m: JSONValue) { lock.withLock { replies_.append(m) } }

    static let members: [String: [(String, String, String)]] = [
        group: [("UME", "Higor Alves", "higor@acme.com"), ("UCARLA", "Carla Borges", "carla@acme.com"), ("URAFA", "Rafa Souza", "rafa@acme.com"),
                ("UTOMAS", "Tomás Lima", "tomas@acme.com"), ("UMIKA", "Mika Kato", "mika@acme.com")],
        oneOnOne: [("UME", "Higor Alves", "higor@acme.com"), ("UTOMAS", "Tomás Lima", "tomas@acme.com")],
        meeting: [("UME", "Higor Alves", "higor@acme.com"), ("UDIEGO", "Diego Melo", "diego@acme.com")],
    ]

    private func since(_ call: GraphWire.Call) -> Date? {
        guard let f = call.query["$filter"], let r = f.range(of: "gt ") else { return nil }
        return TeamsClient.date(String(f[r.upperBound...]))
    }

    func answer(_ call: GraphWire.Call) -> GraphWire.Answer? {
        if call.path.hasSuffix("/oauth2/v2.0/token") {
            if tokenOffline { return .drop(.notConnectedToInternet) }
            if let words = tokenWords { return .json(["error": "invalid_request", "error_description": .string(words)], status: 400) }
            if refuseAll { return .json(["error": "invalid_grant", "error_description": "AADSTS70008: expired"], status: 400) }
            return .json(["access_token": "AT-2", "refresh_token": "RT-2", "expires_in": 3600, "scope": .string(TeamsSettings.baseScopes.joined(separator: " "))])
        }
        if refuseAll || refuseGraph { return .json([:], status: 401) }
        if refuseFirst, call.headers["Authorization"] == "Bearer AT-1" {
            lock.withLock { refused = true }
            return .json([:], status: 401)
        }
        let p = call.path
        switch (call.method, p) {
        case ("GET", "/me"):
            return .json(["id": "UME", "displayName": "Higor Alves", "mail": "higor@acme.com"])
        case ("GET", "/organization"):
            return .json(["value": [["id": "TEN-1", "displayName": "Acme"]]])
        case ("GET", "/me/presence"):
            return .json(["availability": .string(presence)])
        case ("GET", "/me/chats"):
            let throttled: Bool = lock.withLock { if throttles_ > 0 { throttles_ -= 1; return true }; return false }
            if throttled { return .json(["error": ["code": "TooManyRequests"]], status: 429, headers: ["Retry-After": "2"]) }
            let all: [String: [JSONValue]] = lock.withLock { chatMessages_ }
            let kinds = [Self.group: ("group", "Release sync"), Self.oneOnOne: ("oneOnOne", ""), Self.meeting: ("meeting", "Sprint review")]
            let chats = kinds.keys.sorted().map { id -> JSONValue in
                let latest = (all[id] ?? []).compactMap { $0["createdDateTime"]?.string }.max() ?? ""
                return ["id": .string(id), "chatType": .string(kinds[id]!.0), "topic": kinds[id]!.1.isEmpty ? .null : .string(kinds[id]!.1),
                        "webUrl": .string("https://teams.microsoft.com/l/chat/\(id)/0"),
                        "lastMessagePreview": ["createdDateTime": .string(latest)]]
            }
            return .json(["value": .array(chats)])
        case ("GET", "/me/joinedTeams"):
            return .json(["value": [["id": .string(Self.team), "displayName": "Platform"]]])
        case ("GET", "/teams/\(Self.team)/channels"):
            return .json(["value": [["id": .string(Self.channel), "displayName": "incidents"], ["id": "19:releases@thread.tacv2", "displayName": "releases"]]])
        case ("GET", "/teams/\(Self.team)/channels/\(Self.channel)/messages"):
            if forbidden.contains(Self.channel) { return .json(["error": ["code": "Forbidden", "message": "Private channel"]], status: 403) }
            if forbidChannels { return .json(["error": ["code": "Forbidden", "message": "Missing role permissions"]], status: 403) }
            var root = Self.message(Self.post, 30, from: Self.user("UTOMAS", "Tomás Lima"), html: "beta.14: crash on wake, tracking here",
                                    webUrl: "https://teams.microsoft.com/l/message/\(Self.channel)/\(Self.post)")
            let replies: [JSONValue] = lock.withLock { replies_ }
            if case .object(var o) = root {
                o["replies"] = .array(replies)
                o["replies@odata.count"] = .number(Double(replies.count))
                root = .object(o)
            }
            let app = Self.message("1800000050000", 50, from: ["application": ["id": "ADO", "displayName": "Azure DevOps", "applicationIdentityType": "connector"]],
                                   html: "Pipeline luna-site #812 succeeded")
            return .json(["value": [root, app]])
        case ("GET", "/teams/\(Self.team)/channels/19:releases@thread.tacv2/messages"):
            if forbidden.contains(Self.releases) { return .json(["error": ["code": "Forbidden", "message": "Private channel"]], status: 403) }
            return .json(["value": []])
        case ("POST", _) where p.hasSuffix("/markChatReadForUser"):
            return .text("", status: 204)
        case ("POST", _) where p.hasSuffix("/messages") || p.hasSuffix("/replies"):
            return .json(["id": "sent-1"], status: 201)
        default:
            if call.method == "GET", p.hasPrefix("/users/") {
                let id = String(p.dropFirst("/users/".count))
                guard let mail = Self.directory[id] else { return .json(["error": ["code": "Request_ResourceNotFound"]], status: 404) }
                return .json(["id": .string(id), "mail": .string(mail)])
            }
            let postPrefix = "/teams/\(Self.team)/channels/\(Self.channel)/messages/"
            if call.method == "GET", p.hasPrefix(postPrefix) {
                let rest = String(p.dropFirst(postPrefix.count))
                let id = rest.hasSuffix("/replies") ? String(rest.dropLast("/replies".count)) : rest
                if gone.contains(id) { return .json(["error": ["code": "NotFound"]], status: 404) }
                if broken.contains(id) { return .json(["error": ["code": "InternalServerError"]], status: 500) }
                if id == Self.appPost {
                    if rest.hasSuffix("/replies") { return .json(["value": []]) }
                    return .json(Self.message(Self.appPost, 50, from: ["application": ["id": "ADO", "displayName": "Azure DevOps", "applicationIdentityType": "connector"]],
                                              html: "Pipeline luna-site #812 succeeded"))
                }
                guard id == Self.post else { return .json(["error": ["code": "NotFound"]], status: 404) }
                if rest.hasSuffix("/replies") { return .json(["value": .array(lock.withLock { replies_ })]) }
                return .json(Self.message(Self.post, 30, from: Self.user("UTOMAS", "Tomás Lima"), html: "beta.14: crash on wake, tracking here",
                                          webUrl: "https://teams.microsoft.com/l/message/\(Self.channel)/\(Self.post)"))
            }
            if call.method == "GET", p.hasPrefix("/chats/"), !p.dropFirst("/chats/".count).contains("/") {
                let id = String(p.dropFirst("/chats/".count))
                if gone.contains(id) { return .json(["error": ["code": "NotFound"]], status: 404) }
                if broken.contains(id) { return .json(["error": ["code": "InternalServerError"]], status: 500) }
                return .json(["id": .string(id), "chatType": "group", "topic": "Old project", "webUrl": .string("https://teams.microsoft.com/l/chat/\(id)/0")])
            }
            if call.method == "GET", p.hasPrefix("/chats/"), p.hasSuffix("/members") {
                let id = String(p.dropFirst("/chats/".count).dropLast("/members".count))
                return .json(["value": .array((Self.members[id] ?? []).map { ["userId": .string($0.0), "displayName": .string($0.1), "email": .string($0.2)] })])
            }
            if call.method == "GET", p.hasPrefix("/chats/"), p.hasSuffix("/messages") {
                let id = String(p.dropFirst("/chats/".count).dropLast("/messages".count))
                let after = since(call)
                let all: [JSONValue] = lock.withLock { chatMessages_[id] ?? [] }
                let shown = all.filter { m in after.map { (TeamsClient.date(m["lastModifiedDateTime"]?.string) ?? .distantPast) > $0 } ?? true }
                return .json(["value": .array(shown.reversed())])
            }
            // The thread pane's read: the post, then its replies.
            let postPath = "/teams/\(Self.team)/channels/\(Self.channel)/messages/\(Self.post)"
            if call.method == "GET", p == postPath {
                return .json(Self.message(Self.post, 30, from: Self.user("UTOMAS", "Tomás Lima"), html: "beta.14: crash on wake, tracking here",
                                          webUrl: "https://teams.microsoft.com/l/message/\(Self.channel)/\(Self.post)"))
            }
            if call.method == "GET", p == postPath + "/replies" {
                let replies: [JSONValue] = lock.withLock { replies_ }
                return .json(["value": .array(replies)])
            }
            return nil
        }
    }
}

/// The inbox end to end against a fake Microsoft Graph: held in memory, never
/// reading by itself, no model, no network.
@MainActor
struct TeamsInboxTests {
    static let postId = TeamsItems.postId(team: FakeGraph.team, channel: FakeGraph.channel, root: FakeGraph.post)
    static let groupId = TeamsItems.chatId(FakeGraph.group)
    static let oneId = TeamsItems.chatId(FakeGraph.oneOnOne)
    static let meetingId = TeamsItems.chatId(FakeGraph.meeting)
    static let account = TeamsAccount(userId: "UME", name: "Higor Alves", email: "higor@acme.com", tenantId: "TEN-1", tenantName: "Acme")
    static let incidents = TeamsChannelRef(teamId: FakeGraph.team, channelId: FakeGraph.channel, team: "Platform", channel: "incidents")

    static func make(wire: GraphWire, clock: TestClock = TestClock(FakeGraph.now), sorter: FakeSorter = FakeSorter { _ in nil },
                     rules: ChatRulesStore? = nil, restoring: Data? = nil, signedIn: Bool = true) -> TeamsInbox {
        let inbox = TeamsInbox(defaults: nil, live: false, transport: wire.transport, sleep: wire.sleep, sorter: sorter,
                               clock: { clock.now }, calendar: ChatTestCalendar.utc, restoring: restoring, rules: rules)
        if signedIn {
            inbox.adopt(TeamsTokens(access: "AT-1", refresh: "RT-1", expiresAt: clock.now.addingTimeInterval(3600),
                                    scopes: TeamsSettings.baseScopes + ["ChannelMessage.Read.All"], tenantId: "TEN-1"), account: account)
        }
        return inbox
    }

    private func make(_ fake: FakeGraph = FakeGraph(), clock: TestClock = TestClock(FakeGraph.now),
                      sorter: FakeSorter = FakeSorter { _ in nil }) -> (TeamsInbox, GraphWire, FakeGraph, TestClock) {
        let wire = GraphWire(route: { fake.answer($0) })
        let inbox = Self.make(wire: wire, clock: clock, sorter: sorter)
        inbox.editSettings {
            $0.channels = [Self.incidents]
            $0.rules.alwaysP0 = ["crash"]
        }
        return (inbox, wire, fake, clock)
    }

    @Test func notSignedInNothingIsCalledAndThereIsNoLoop() async {
        let wire = GraphWire(route: { FakeGraph().answer($0) })
        let inbox = Self.make(wire: wire, signedIn: false)
        #expect(!inbox.isSetUp)
        #expect(inbox.state == .notSetUp)
        #expect(await inbox.poll() == false)
        #expect(await inbox.pass() == nil)
        #expect(wire.calls.isEmpty)
    }

    @Test func oneReadFoldsChatsAMeetingAndAPostWithItsRepliesIntoTheStudysRows() async throws {
        let (inbox, wire, _, clock) = make()
        let heard = NoticeBox()
        inbox.onNotices = { heard.said.append($0) }
        #expect(await inbox.poll())
        #expect(inbox.state == .connected)
        #expect(wire.calls("/me/chats").count == 1, "one request for every chat's newest message")

        let post = try #require(inbox.item(Self.postId))
        #expect(post.kind == .channelPost)
        #expect(post.count == 3, "the post and its two replies are one row")
        #expect(post.author.name == "Rafa Souza")
        #expect(post.text == "@Higor wake crash is in the beta.14 crash reports too, need a yes or no on a hotfix")
        #expect(post.flag == .urgent)
        #expect(post.priority == .p0)
        #expect(TeamsWords.why(post) == "Why P0: Rafa marked it Urgent in Teams · \"crash\" is on your always-P0 list")
        #expect(TeamsWords.meta(post, now: clock.now) == "Platform › incidents · post · 2 replies")
        #expect(post.webUrl == "https://teams.microsoft.com/l/message/\(FakeGraph.channel)/\(FakeGraph.post)")
        #expect(TeamsWords.replyPlace(post) == "Goes under Tomás's post, not as a new one")

        let group = try #require(inbox.item(Self.groupId))
        #expect(group.kind == .groupChat)
        #expect(group.flag == .important && group.priority == .p1)
        #expect(TeamsWords.meta(group, now: clock.now) == "Release sync · group chat · 5 people")
        #expect(group.triage?.expectsReply == true, "flagged by a person: it asks you")

        let meeting = try #require(inbox.item(Self.meetingId))
        #expect(TeamsWords.meta(meeting, now: clock.now) == "Sprint review · meeting chat")
        #expect(meeting.priority == .p2)

        let one = try #require(inbox.item(Self.oneId))
        #expect(one.youReplied && one.youAsked)
        #expect(TeamsWords.trailing(one, now: clock.now, settings: inbox.settings) == "you asked 7 m ago")
        #expect(TeamsWords.meta(one, now: clock.now) == "chat")

        let app = try #require(inbox.item(TeamsItems.postId(team: FakeGraph.team, channel: FakeGraph.channel, root: "1800000050000")))
        #expect(TeamsItems.isSettled(app))
        #expect(TeamsWords.meta(app, now: clock.now) == "connector post · settled by rule")

        #expect(inbox.sections.needsReply.map(\.id) == [Self.postId, Self.groupId, Self.meetingId])
        #expect(inbox.sections.waitingOnOthers.map(\.id) == [Self.oneId])
        #expect(inbox.sections.settled.count == 1)
        #expect(inbox.sections.counts == [.all: 4, .chats: 2, .channels: 1, .meetings: 1])
        #expect(inbox.presence == TeamsPresence(availability: "Busy"))
        #expect(inbox.headline == "4 open · 1 marked Urgent · you're Busy in Teams, so P1 and up")
        #expect(TeamsWords.openLine(inbox.sections) == "4 · 1 urgent")
        #expect(TeamsWords.status(inbox.presence, settings: inbox.settings) == "Busy · P1 and up")
        #expect(inbox.lastReadNew == 5)
        #expect(TeamsWords.lastRead(inbox.lastRead, new: inbox.lastReadNew, now: clock.now.addingTimeInterval(40)) == "40 s ago · 5 new")
        #expect(inbox.sidebarLine == "Teams read 0 s ago · Acme")

        // Busy in Teams: P1 and up are said, the P2 meeting chat isn't.
        let said = heard.said.flatMap { $0 }
        #expect(said.map(\.itemId) == [Self.postId, Self.groupId])
        #expect(said.first?.text == "P0 in Teams: Platform › incidents @Rafa Souza: @Higor wake crash is in the beta.14 crash reports too, need a yes or no on a hotfix")
    }

    @Test func aPostWithANewReplyAfterDoneComesBackAndSeveralMentionsInAChatAreOneRow() async throws {
        let (inbox, _, fake, clock) = make()
        #expect(await inbox.poll())
        await inbox.done(Self.postId)
        #expect(inbox.item(Self.postId)?.doneAt != nil)
        clock.now = clock.now.addingTimeInterval(120)
        fake.addReply(FakeGraph.message("r3", 700, from: FakeGraph.user("UMIKA", "Mika Kato"), html: "Hotfix?", replyTo: FakeGraph.post))
        fake.add(chat: FakeGraph.meeting, FakeGraph.message("m2", 650, from: FakeGraph.user("UDIEGO", "Diego Melo"),
                                                           html: "<at id=\"0\">Higor</at> and the notes", mentions: [FakeGraph.mentionOfMe()]))
        #expect(await inbox.poll())
        let back = try #require(inbox.item(Self.postId))
        #expect(back.doneAt == nil, "a new reply after Done brings the post back")
        #expect(back.reopenedAt == clock.now)
        #expect(back.count == 4)
        let meeting = try #require(inbox.item(Self.meetingId))
        #expect(meeting.count == 2, "two mentions in one chat, one row")
        #expect(meeting.text == "@Higor and the notes")
        #expect(inbox.items.count == 5)
    }

    @Test func channelsRefusedForWantOfAdminConsentWaitWhileChatsStillWork() async throws {
        let fake = FakeGraph()
        fake.forbidChannels = true
        let (inbox, wire, _, _) = make(fake)
        // Not granted yet: a 403 is your admin's, and every channel waits.
        inbox.adopt(TeamsTokens(access: "AT-1", refresh: "RT-1", expiresAt: FakeGraph.now.addingTimeInterval(3600),
                                scopes: TeamsSettings.baseScopes, tenantId: "TEN-1"), account: Self.account)
        #expect(await inbox.poll())
        #expect(inbox.settings.channelsRefused)
        #expect(inbox.settings.grant(.channelRead) == .waiting)
        #expect(TeamsWords.channels(inbox.settings) == "Waiting on admin")
        #expect(inbox.item(Self.groupId) != nil, "chats work without it")
        #expect(inbox.item(Self.postId) == nil)
        let before = wire.calls(prefix: "/teams/").count
        #expect(await inbox.poll())
        #expect(wire.calls(prefix: "/teams/").count == before, "no channel read while waiting on the admin")
        fake.forbidChannels = false
        await inbox.refresh()
        #expect(!inbox.settings.channelsRefused, "Read now tries again")
        #expect(inbox.item(Self.postId) != nil)
        #expect(TeamsWords.adminRequest(inbox.settings).contains("ChannelMessage.Read.All"))
    }

    @Test func nothingIsStoredWithTextAndARelaunchReadsTheWordsAgain() async throws {
        let sorter = FakeSorter { _ in ChatSortVerdict(priority: .p2, category: .question, expectsReply: true,
                                                         summary: "SUMMARY-SECRET", why: "WHY-SECRET", draft: "DRAFT-SECRET") }
        let (inbox, wire, fake, clock) = make(sorter: sorter)
        inbox.editSettings { $0.sortTheRest = true }
        #expect(await inbox.poll())
        await inbox.done(Self.groupId)
        let data = try #require(inbox.savedState)
        let text = String(decoding: data, as: UTF8.self)
        for secret in ["beta.15", "crash", "notarization", "deck", "Pipeline", "SUMMARY-SECRET", "WHY-SECRET", "DRAFT-SECRET",
                       "Carla", "Rafa", "Release sync", "Sprint review", "incidents", "Azure DevOps", "acme.com"] {
            #expect(!text.contains(secret), "\(secret) is not on disk")
        }
        let relaunch = Self.make(wire: wire, clock: clock, restoring: data)
        relaunch.editSettings { $0.channels = [Self.incidents] }
        #expect(relaunch.items.count == inbox.items.count)
        #expect(relaunch.sections.needsReply.isEmpty, "known only by id until read again")
        #expect(await relaunch.poll())
        let back = try #require(relaunch.item(Self.postId))
        #expect(back.hydrated)
        #expect(back.text.hasPrefix("@Higor wake crash"))
        #expect(relaunch.item(Self.groupId)?.doneAt == clock.now, "your Done survived")
        _ = fake
    }

    @Test func aThrottleIsWaitedOutThenReadsComeEveryFiveMinutesUntilQuiet() async throws {
        let fake = FakeGraph()
        fake.throttles = 1
        let (inbox, wire, _, clock) = make(fake)
        _ = await inbox.pass()
        #expect(wire.slept.contains(.seconds(2)), "as long as Teams asked")
        #expect(inbox.slow)
        #expect(inbox.wake(clock.now) <= 60, "the minute's tick still comes")
        clock.now = clock.now.addingTimeInterval(61)
        let before = wire.calls("/me/chats").count
        _ = await inbox.pass()
        #expect(wire.calls("/me/chats").count == before, "no read a minute later: 5 min until quiet")
        clock.now = clock.now.addingTimeInterval(300)
        _ = await inbox.pass()
        #expect(wire.calls("/me/chats").count == before + 1)
        #expect(!inbox.slow, "a quiet read: back to every minute")
    }

    @Test func nothingIsReadWhileTheMacSleepsAndOneCatchUpReadOnWake() async throws {
        let (inbox, wire, _, clock) = make()
        _ = await inbox.pass()
        let before = wire.calls.count
        inbox.willSleep()
        clock.now = clock.now.addingTimeInterval(3_600)
        #expect(await inbox.pass() == nil, "asleep: the loop stops")
        #expect(wire.calls.count == before)
        inbox.didWake()
        clock.now = clock.now.addingTimeInterval(1)
        _ = await inbox.pass()
        #expect(wire.calls("/me/chats").count == 2, "one catch-up read")
    }

    @Test func replyGoesInTheChatOrUnderThePostAndDoneMarksReadOnlyWhenOn() async throws {
        let (inbox, wire, _, _) = make()
        #expect(await inbox.poll())
        try await inbox.reply(Self.postId, text: "Yes, hotfix <now>")
        let reply = try #require(wire.calls.last)
        #expect(reply.method == "POST")
        #expect(reply.path == "/teams/\(FakeGraph.team)/channels/\(FakeGraph.channel)/messages/\(FakeGraph.post)/replies")
        #expect(reply.json?["body"]?["content"] == "Yes, hotfix &lt;now&gt;")
        #expect(inbox.item(Self.postId)?.doneAt != nil)
        #expect(inbox.item(Self.postId)?.youReplied == true)

        try await inbox.reply(Self.groupId, text: "Cut it")
        #expect(wire.calls.last?.path == "/chats/\(FakeGraph.group)/messages")

        await inbox.done(Self.meetingId)
        #expect(wire.calls(prefix: "/chats/").filter { $0.path.hasSuffix("markChatReadForUser") }.isEmpty, "Mark read is off by default")
        inbox.undoDone(Self.meetingId)
        inbox.editSettings { $0.markRead = true }
        await inbox.done(Self.meetingId)
        #expect(wire.calls(prefix: "/chats/").filter { $0.path.hasSuffix("markChatReadForUser") }.isEmpty, "not without Chat.ReadWrite")
        inbox.adopt(TeamsTokens(access: "AT-1", refresh: "RT-1", expiresAt: FakeGraph.now.addingTimeInterval(3600),
                                scopes: TeamsSettings.baseScopes + ["Chat.ReadWrite"], tenantId: "TEN-1"), account: Self.account)
        inbox.undoDone(Self.meetingId)
        await inbox.done(Self.meetingId)
        let mark = try #require(wire.calls.last)
        #expect(mark.path == "/chats/\(FakeGraph.meeting)/markChatReadForUser")
        #expect(mark.json == ["user": ["id": "UME", "tenantId": "TEN-1"]])

        let snooze = ChatItems.snoozeOptions(now: inbox.now, calendar: ChatTestCalendar.utc)[0]
        inbox.snooze(Self.oneId, until: snooze.until)
        #expect(inbox.sections.snoozed.map(\.id) == [Self.oneId])
        inbox.setPriority(Self.oneId, .p0)
        #expect(inbox.item(Self.oneId)?.overridden == true)
        let draft = try #require(inbox.makeTicketDraft(Self.groupId))
        #expect(draft.title == "Can we cut beta.15 today, or wait for the hook fix?")
        #expect(draft.description.hasPrefix("From Teams: @Carla Borges in Release sync · https://teams.microsoft.com/l/chat/"))
        let ticket = UUID()
        inbox.linked(Self.groupId, ticket: ticket)
        #expect(inbox.makeTicketDraft(Self.groupId, ticketExists: { $0 == ticket }) == nil)
        #expect(inbox.webURL(Self.postId)?.absoluteString.hasPrefix("https://teams.microsoft.com/l/message/") == true)
    }

    @Test func quietHoursHoldAllButP0AndAvailableSaysEverything() async throws {
        let fake = FakeGraph()
        fake.presence = "Available"
        let (inbox, _, _, _) = make(fake)
        let heard = NoticeBox()
        inbox.onNotices = { heard.said.append($0) }
        inbox.editSettings { $0.quietHours = nil }
        #expect(await inbox.poll())
        #expect(heard.said.flatMap { $0 }.map(\.itemId).sorted() == [Self.postId, Self.groupId].sorted(), "P0 and P1, not P2")
        #expect(TeamsWords.status(inbox.presence, settings: inbox.settings) == "Available")
    }
}
