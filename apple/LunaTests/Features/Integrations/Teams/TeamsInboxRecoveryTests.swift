import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// A sorter that fails, quoting what it was given, as a model's error might.
final class QuotingSorter: ChatSorting, @unchecked Sendable {
    struct Failure: LocalizedError {
        var errorDescription: String? { "the model refused \"Can we cut beta.15 today\" from carla@acme.com in 'Release sync'" }
    }
    func sort(_ items: [ChatSortInput], me: String) async throws -> [String: ChatSortVerdict] { throw Failure() }
}

// `LogBox`, the captured log, is ChatTestSupport's.

/// What the review found in the Teams engine, each pinned: the log, a
/// renewal that couldn't reach Microsoft, a refused sign-in, one channel's
/// 403, items a relaunch knows only by id, VIPs by email in channels, the
/// sweep, shared rules heard once, and channels kept by id.
@MainActor
struct TeamsInboxRecoveryTests {
    typealias T = TeamsInboxTests

    private func make(_ fake: FakeGraph = FakeGraph(), clock: TestClock = TestClock(FakeGraph.now),
                      sorter: ChatSorting = FakeSorter { _ in nil }, restoring: Data? = nil, rules: ChatRulesStore? = nil,
                      scopes: [String] = TeamsSettings.baseScopes + ["ChannelMessage.Read.All"],
                      expires: Date? = nil, log: LogBox? = nil) -> (TeamsInbox, GraphWire, TestClock) {
        let wire = GraphWire(route: { fake.answer($0) })
        var sink: (@MainActor (String) -> Void)? = nil
        if let log { sink = { line in log.lines.append(line) } }
        let inbox = TeamsInbox(defaults: nil, live: false, transport: wire.transport, sleep: wire.sleep, sorter: sorter,
                               clock: { clock.now }, calendar: ChatTestCalendar.utc, restoring: restoring, rules: rules, log: sink)
        inbox.adopt(TeamsTokens(access: "AT-1", refresh: "RT-1", expiresAt: expires ?? clock.now.addingTimeInterval(3600),
                                scopes: scopes, tenantId: "TEN-1"), account: T.account)
        inbox.editSettings {
            $0.channels = [T.incidents]
            $0.rules.alwaysP0 = ["crash"]
        }
        return (inbox, wire, clock)
    }

    // MARK: 1. The log

    @Test func theLogHoldsIdsKindsAndCodesNeverMessageTextNamesOrEmails() async throws {
        let box = LogBox()
        let fake = FakeGraph()
        let (inbox, _, clock) = make(fake, sorter: QuotingSorter(), log: box)
        inbox.editSettings { $0.sortTheRest = true; $0.channels.append(TeamsChannelRef(teamId: FakeGraph.team, channelId: FakeGraph.releases)) }
        fake.forbidden = [FakeGraph.releases]
        #expect(await inbox.poll())
        // Microsoft's sign-in error naming the account and the organization.
        fake.tokenWords = "AADSTS50020: User account 'carla@acme.com' from identity provider is not in tenant \"Acme\". Trace: https://login.microsoftonline.com/x"
        inbox.adopt(TeamsTokens(access: "AT-1", refresh: "RT-1", expiresAt: clock.now.addingTimeInterval(-1), scopes: TeamsSettings.baseScopes,
                                tenantId: "TEN-1"), account: T.account)
        #expect(await inbox.poll())
        #expect(!box.lines.isEmpty)
        #expect(box.lines.contains { $0.contains("403") }, "the channel's refusal is said, by its code")
        #expect(box.lines.contains { $0.contains("AADSTS50020") }, "Microsoft's code stays")
        for line in box.lines {
            for secret in ["carla@acme.com", "acme.com", "Acme", "beta.15", "crash", "Release sync", "Carla", "Rafa", "Tomás", "incidents",
                           "Platform", "Sprint review", "notarization", "login.microsoftonline.com"] {
                #expect(!line.contains(secret), "\(secret) is not in the log: \(line)")
            }
        }
    }

    @Test func theBuddysLinesAreLoggedByIdKindAndPriorityOnly() {
        let n = SlackItems.Notice(itemId: "post:T1:C1:R1", kind: .urgent, priority: .p0,
                                  text: "P0 in Teams: Platform › incidents @Rafa Souza: wake crash, rafa@acme.com")
        let said = TeamsSay.logLine(n, held: false)
        let held = TeamsSay.logLine(n, held: true)
        #expect(said == "Teams: buddy says needs you (P0) for post:T1:C1:R1")
        #expect(held == "Teams: buddy holds needs you (P0) for post:T1:C1:R1")
        for line in [said, held] {
            for secret in ["Platform", "incidents", "Rafa", "crash", "acme"] { #expect(!line.contains(secret)) }
        }
        #expect(TeamsLog.scrub("User 'a@b.com' in \"Contoso\" at https://x.y/z: me@corp.io") == "User … in … at … …")
    }

    // MARK: 2. A renewal Microsoft couldn't be reached for

    @Test func aRenewalOfflineIsAFailedReadTheLoopKeepsGoingAndRecovers() async throws {
        let fake = FakeGraph()
        fake.tokenOffline = true
        let clock = TestClock(FakeGraph.now)
        let (inbox, wire, _) = make(fake, clock: clock, expires: FakeGraph.now.addingTimeInterval(-1))
        let wait = await inbox.pass()
        #expect(wait != nil, "the loop keeps going")
        #expect(inbox.isSetUp, "the tokens stay")
        #expect(!inbox.refused)
        guard case .failed = inbox.state else { Issue.record("not failed: \(inbox.state)"); return }
        #expect(wire.calls("/me/chats").isEmpty)

        // Still offline a minute later: tried again, then twice as long.
        clock.now = clock.now.addingTimeInterval(61)
        #expect(await inbox.pass() != nil)
        let tries = wire.calls.filter { $0.path.hasSuffix("/oauth2/v2.0/token") }.count
        clock.now = clock.now.addingTimeInterval(61)
        _ = await inbox.pass()
        #expect(wire.calls.filter { $0.path.hasSuffix("/oauth2/v2.0/token") }.count == tries, "two failures: two minutes before the next")

        fake.tokenOffline = false
        clock.now = clock.now.addingTimeInterval(120)
        #expect(await inbox.pass() != nil)
        #expect(inbox.state == .connected, "back once Microsoft answers")
        #expect(inbox.item(T.groupId) != nil)
        #expect(TeamsInbox.retryDelay(failures: 0, interval: 60) == 0)
        #expect((1...6).map { TeamsInbox.retryDelay(failures: $0, interval: 60) } == [60, 120, 240, 300, 300, 300])
        #expect(TeamsInbox.retryDelay(failures: 1, interval: 900) == 900, "never sooner than Read every")
    }

    // MARK: 3. A refused sign-in stays stopped

    @Test func aRefusedSignInIsNotRestartedBySettingsOnlyBySignInOrReadNow() async throws {
        let fake = FakeGraph()
        fake.refuseGraph = true
        let (inbox, wire, _) = make(fake)
        #expect(await inbox.poll() == false)
        #expect(inbox.refused)
        #expect(inbox.isSetUp, "a second 401 keeps the tokens: Read now can try them")
        let before = wire.calls.count
        inbox.editSettings { $0.readEveryMinutes = 5 }
        inbox.configurationChanged()
        #expect(inbox.refused, "a settings change doesn't clear it")
        #expect(!inbox.looping)
        #expect(await inbox.pass() == nil)
        #expect(await inbox.poll() == false)
        #expect(wire.calls.count == before, "nothing asked while refused")
        #expect(!TeamsInbox.mayLoop(live: true, signedIn: true, enabled: true, asleep: false, refused: true))
        #expect(TeamsInbox.mayLoop(live: true, signedIn: true, enabled: true, asleep: false, refused: false))

        fake.refuseGraph = false
        await inbox.refresh()
        #expect(!inbox.refused, "Read now tries once more")
        #expect(inbox.state == .connected)
    }

    // MARK: 4. One channel's 403

    @Test func one403WithTheScopeGrantedSkipsOnlyThatChannelAndASweptOneLeavesAfterThree() async throws {
        let fake = FakeGraph()
        fake.forbidden = [FakeGraph.channel]
        let (inbox, wire, _) = make(fake)
        inbox.editSettings { $0.channels.append(TeamsChannelRef(teamId: FakeGraph.team, channelId: FakeGraph.releases)) }
        #expect(await inbox.poll())
        #expect(!inbox.settings.channelsRefused, "granted: not your admin's")
        #expect(inbox.settings.grant(.channelRead) == .granted)
        #expect(wire.calls("/teams/\(FakeGraph.team)/channels/\(FakeGraph.releases)/messages").count == 1, "the next channel still read")
        #expect(inbox.item(T.postId) == nil)
        #expect(inbox.item(T.groupId) != nil)

        // A channel you don't follow, refused: swept three times, then left out.
        let other = FakeGraph()
        other.forbidden = [FakeGraph.releases]
        let (sweeping, wire2, _) = make(other)
        for _ in 0..<4 { #expect(await sweeping.poll()) }
        #expect(wire2.calls("/teams/\(FakeGraph.team)/channels/\(FakeGraph.releases)/messages").count == TeamsInbox.channelGiveUp)
        #expect(wire2.calls("/teams/\(FakeGraph.team)/channels/\(FakeGraph.channel)/messages").count == 4, "the followed one, every read")
        #expect(!sweeping.settings.channelsRefused)
    }

    // MARK: 5. Items a relaunch knows only by id

    @Test func aRelaunchFillsPostsItNoLongerReadsAndForgetsWhatTeamsNoLongerHas() async throws {
        let fake = FakeGraph()
        let (inbox, wire, clock) = make(fake)
        #expect(await inbox.poll())
        await inbox.done(T.meetingId)
        let post = try #require(inbox.item(T.postId))
        var state = try JSONDecoder().decode(TeamsInboxState.self, from: try #require(inbox.savedState))
        func copy(_ item: TeamsItem, root: String) -> TeamsItemRecord {
            var i = item
            i.id = TeamsItems.postId(team: FakeGraph.team, channel: FakeGraph.channel, root: root)
            i.rootId = root
            i.messageId = root
            return TeamsItemRecord(i)
        }
        var chat = try #require(inbox.item(T.groupId))
        chat.place.id = "19:gone@thread.v2"
        chat.id = TeamsItems.chatId(chat.place.id)
        state.records += [copy(post, root: "GONE"), copy(post, root: "BROKEN"), TeamsItemRecord(chat)]
        fake.gone = ["GONE", "19:gone@thread.v2"]
        fake.broken = ["BROKEN"]

        // Relaunched, no longer following the channel nor sweeping: only a direct read can fill the post.
        let relaunch = TeamsInboxTests.make(wire: wire, clock: clock, restoring: try JSONEncoder().encode(state))
        relaunch.editSettings { $0.mentions = false; $0.rules.alwaysP0 = ["crash"] }
        #expect(relaunch.items.count == 8)
        #expect(await relaunch.poll())
        let filled = try #require(relaunch.item(T.postId))
        #expect(filled.hydrated)
        #expect(filled.text.hasPrefix("@Higor wake crash"))
        #expect(filled.count == post.count, "filled, not counted again")
        #expect(filled.doneAt == nil && filled.reopenedAt == nil)
        #expect(filled.priority == .p0)
        #expect(!wire.calls("/teams/\(FakeGraph.team)/channels/\(FakeGraph.channel)/messages/\(FakeGraph.post)").isEmpty)
        #expect(relaunch.item(TeamsItems.postId(team: FakeGraph.team, channel: FakeGraph.channel, root: "GONE")) == nil, "a 404: forgotten")
        #expect(relaunch.item(TeamsItems.chatId("19:gone@thread.v2")) == nil, "a chat you left: forgotten")
        let broken = TeamsItems.postId(team: FakeGraph.team, channel: FakeGraph.channel, root: "BROKEN")
        #expect(relaunch.item(broken) != nil, "one failure: tried again")
        #expect(relaunch.item(T.meetingId)?.doneAt != nil, "a done one waits for its chat to move")
        #expect(await relaunch.poll())
        #expect(await relaunch.poll())
        #expect(relaunch.item(broken) == nil, "three failures: forgotten")
        #expect(relaunch.sections.needsReply.contains { $0.id == T.postId })
    }

    @Test func anUnfilledItemAWeekOldThatCouldntBeFilledIsForgottenByTheTick() async throws {
        let fake = FakeGraph()
        let (inbox, wire, clock) = make(fake)
        #expect(await inbox.poll())
        var old = try #require(inbox.item(T.postId))
        old.id = TeamsItems.postId(team: FakeGraph.team, channel: FakeGraph.channel, root: "BROKEN")
        old.rootId = "BROKEN"
        old.messageId = "BROKEN"
        old.at = clock.now.addingTimeInterval(-8 * 86_400)
        fake.broken = ["BROKEN"]
        let state = TeamsInboxState(records: [TeamsItemRecord(old)])
        let relaunch = TeamsInboxTests.make(wire: wire, clock: clock, restoring: try JSONEncoder().encode(state))
        relaunch.tick()
        #expect(relaunch.item(old.id) != nil, "not tried yet: kept")
        #expect(await relaunch.poll())
        relaunch.tick()
        #expect(relaunch.item(old.id) == nil)
    }

    // MARK: 8. VIPs by email in channel posts

    @Test func aVipPickedByEmailIsFoundInAChannelPostFromChatsOrFromTheDirectory() async throws {
        let rules = ChatRulesStore(defaults: nil)
        rules.edit { $0.vips = [ChatPerson(name: "Nina Ito", email: "nina@acme.com"), ChatPerson(name: "Carla Borges", email: "carla@acme.com")] }
        let fake = FakeGraph()
        fake.addReply(FakeGraph.message("r9", 500, from: FakeGraph.user("UNINA", "Nina Ito"), html: "<at id=\"0\">Higor</at> status?",
                                        mentions: [FakeGraph.mentionOfMe()], replyTo: FakeGraph.post))
        let (inbox, wire, _) = make(fake, rules: rules)
        #expect(await inbox.poll())
        #expect(TeamsWords.why(try #require(inbox.item(T.postId)))?.contains("Nina is a VIP") == true)
        #expect(wire.calls("/users/UNINA").count == 1, "asked once")
        #expect(await inbox.poll())
        #expect(wire.calls("/users/UNINA").count == 1, "remembered")

        // Without User.ReadBasic.All: no directory, but a person seen in a chat is known by their email there.
        let other = FakeGraph()
        other.addReply(FakeGraph.message("r9", 500, from: FakeGraph.user("UCARLA", "Carla Borges"), html: "<at id=\"0\">Higor</at> status?",
                                         mentions: [FakeGraph.mentionOfMe()], replyTo: FakeGraph.post))
        let rules2 = ChatRulesStore(defaults: nil)
        rules2.edit { $0.vips = [ChatPerson(name: "Carla Borges", email: "carla@acme.com")] }
        let (plain, wire2, _) = make(other, rules: rules2, scopes: TeamsSettings.baseScopes.filter { $0 != "User.ReadBasic.All" } + ["ChannelMessage.Read.All"])
        #expect(await plain.poll())
        #expect(wire2.calls(prefix: "/users/").isEmpty)
        #expect(TeamsWords.why(try #require(plain.item(T.postId)))?.contains("Carla is a VIP") == true)
        #expect(plain.settings.grant(.people) == .off, "asked at the next sign-in")
        #expect(TeamsSettings.baseScopes.contains("User.ReadBasic.All"))
    }

    // MARK: 9 and 10. The sweep, and what Watch says

    @Test func theSweepCoversEveryChannelWithinAboutFifteenMinutesAndWatchSaysSo() {
        #expect(TeamsInbox.sweepSize(others: 0, interval: 60) == 0)
        for n in [1, 10, 40, 150] {
            #expect(TeamsInbox.sweepMinutes(others: n, interval: 60) <= 15, "\(n) channels")
            #expect(TeamsInbox.sweepSize(others: n, interval: 60) <= TeamsInbox.sweepBudget)
        }
        #expect(TeamsInbox.sweepSize(others: 40, interval: 60) == 3)
        #expect(TeamsInbox.sweepMinutes(others: 400, interval: 60) == 40, "Graph's pace first: ten a read at most")
        #expect(TeamsInbox.sweepMinutes(others: 3, interval: 900) == 15)
        var s = TeamsSettings()
        s.channels = [T.incidents]
        #expect(TeamsWords.watchNote(s, channelCount: 41) == "Channels you follow are read at every read. @mentions of you in the others are found within about 14 min. Reactions to your messages show when that chat next has a message.")
        #expect(TeamsWords.watchNote(s, channelCount: 0).contains("within about 15 min"))
        s.mentions = false
        #expect(!TeamsWords.watchNote(s, channelCount: 41).contains("@mentions"))
    }

    @Test func everyReadSweepsTheOldestSweptChannelsYouDontFollow() async throws {
        let (inbox, wire, _) = make()
        #expect(await inbox.poll())
        #expect(await inbox.poll())
        #expect(wire.calls("/teams/\(FakeGraph.team)/channels/\(FakeGraph.releases)/messages").count == 2, "one channel, every read")
        inbox.editSettings { $0.mentions = false }
        #expect(await inbox.poll())
        #expect(wire.calls("/teams/\(FakeGraph.team)/channels/\(FakeGraph.releases)/messages").count == 2, "no mentions, no sweep")
    }

    // MARK: 12. Channels kept by id

    @Test func followedAndMutedChannelsAreKeptByIdAndNamedAgainFromTeams() async throws {
        var s = TeamsSettings()
        s.channels = [T.incidents]
        s.muted = [TeamsChannelRef(teamId: "T3", channelId: "C4", team: "General", channel: "random")]
        let json = String(decoding: try JSONEncoder().encode(s), as: UTF8.self)
        for name in ["Platform", "incidents", "General", "random"] { #expect(!json.contains(name), "\(name) is not on disk") }
        let back = try JSONDecoder().decode(TeamsSettings.self, from: Data(json.utf8))
        #expect(back.channels == s.channels, "the same channel by id")
        #expect(back.channels.first?.named == false)
        #expect(back.channels.first?.label == "a channel")
        let old = #"{"channels":[{"teamId":"T1","channelId":"C1","team":"Platform","channel":"incidents"}]}"#
        let older = try JSONDecoder().decode(TeamsSettings.self, from: Data(old.utf8))
        #expect(older.channels.first?.channel == "", "names an older build kept are dropped")

        let (inbox, _, _) = make()
        inbox.editSettings { $0.channels = [] }
        inbox.editSettings { $0.channels = [TeamsChannelRef(teamId: FakeGraph.team, channelId: FakeGraph.channel)] }
        #expect(inbox.settings.channels.first?.label == "a channel")
        #expect(await inbox.poll())
        #expect(inbox.settings.channels.first?.label == "Platform › incidents", "named again from /me/joinedTeams")
        #expect(TeamsWords.meta(try #require(inbox.item(T.postId)), now: inbox.now).hasPrefix("Platform › incidents"))
    }

    // MARK: 6. Settings shows a failure

    @Test func settingsShowsAFailureWithItsOneAction() {
        #expect(TeamsSettingsPane.failure(.connected, problem: nil, signedIn: true, refused: false) == nil)
        #expect(TeamsSettingsPane.failure(.notSetUp, problem: nil, signedIn: false, refused: false) == nil)
        let offline = TeamsSettingsPane.failure(.failed("/me/chats: offline"), problem: "/me/chats: offline", signedIn: true, refused: false)
        #expect(offline?.words == "/me/chats: offline")
        #expect(offline?.action == .readNow)
        let gone = TeamsSettingsPane.failure(.failed("Microsoft asks you to sign in again (invalid_grant)."), problem: nil, signedIn: false, refused: true)
        #expect(gone?.action == .signInAgain, "tokens gone, the account still known: sign in again")
        #expect(TeamsSettingsPane.failure(.failed("401"), problem: nil, signedIn: true, refused: true)?.action == .signInAgain)
    }
}
