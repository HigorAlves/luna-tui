import Foundation
import LunaCore
import Observation
import AppKit
import BuddyEngine

/// Microsoft Teams for the rest of Luna: the sign-in, your chats, meeting
/// chats, @mentions and the channels you follow, folded into items and
/// sorted by Teams' own flags, your rules, and (with
/// Sort the rest on) Apple's on-device model; what you do to them.
///
/// One loop once you're signed in, as Slack's runs: a read on start, then
/// one every Read every (a minute) after the previous finished, and a
/// minute's tick between with no Teams call. Teams asking Luna to slow
/// down is waited out as long as it says; then reads come every 5 min
/// until one passes with no 429. Nothing is read while the Mac sleeps:
/// the loop stops on sleep and one catch-up read comes on wake (both
/// heard from NSWorkspace, never polled). No loop at all until you sign
/// in, none in the test host, none once Teams refused the sign-in until
/// you sign in again (or Read now tries it once more). A read that fails
/// otherwise (offline, Microsoft's 5xx, a renewal that couldn't reach
/// Microsoft) is tried again later, sooner first, never more than every 5
/// min apart. Teams pushes only to a public server, so there is no live
/// channel: Read now asks at once.
///
/// Message text, context, summaries and drafts live in memory; what is kept
/// per Mac (`TeamsInboxState`) is ids, times, your state and the cursors.
/// Luna's log gets ids, kinds, counts and status codes, never a word of a
/// message, a name or an email (`TeamsLog`).
@MainActor
@Observable
final class TeamsInbox {
    static let shared: TeamsInbox = {
        let inbox = TeamsInbox(defaults: HookServer.isTestHost ? nil : .standard, live: !HookServer.isTestHost)
        inbox.onNotices = { TeamsSay.shared.say($0) }
        return inbox
    }()

    enum State: Equatable, Sendable {
        case notSetUp
        case connected
        /// Teams refused the sign-in, or a read failed: its words.
        case failed(String)
    }

    /// Where Sign in is.
    enum SignIn: Equatable, Sendable {
        case asking
        /// The code to type on Microsoft's page.
        case code(TeamsDeviceCode)
        case failed(String)
    }

    /// The study's "then 5 min until it's quiet again".
    nonisolated static let slowInterval: TimeInterval = 300
    /// Channels you don't follow are looked through for mentions of you,
    /// round-robin, so each is read about once in this long...
    nonisolated static let sweepCycle: TimeInterval = 900
    /// ...and never more than this many in one read (Graph lets an app read
    /// 20 channels' messages a second in a tenant, one a second per channel;
    /// Luna's reads are one after another, well under either).
    nonisolated static let sweepBudget = 10
    /// A channel refused (403) or gone this many reads in a row leaves the sweep until relaunch.
    nonisolated static let channelGiveUp = 3
    /// Items known only by their record (a relaunch) filled straight from Teams, this many a read.
    nonisolated static let fillBudget = 5
    /// An item that couldn't be filled this many times is forgotten...
    nonisolated static let fillGiveUp = 3
    /// ...as is one older than this that a read tried and couldn't fill.
    nonisolated static let unfilledLimit: TimeInterval = 7 * 86_400
    /// The teams and channels you're in, and a chat's people, are read again after this long.
    nonisolated static let listingTTL: TimeInterval = 3_600
    /// A token is renewed this long before it runs out.
    nonisolated static let renewAhead: TimeInterval = 60

    var settings: TeamsSettings
    var state: State = .notSetUp
    var signIn: SignIn?
    var hasTokens: Bool
    var items: [String: TeamsItem] = [:]
    var sections = TeamsItems.Sections()
    var now: Date
    var lastRead: Date?
    /// Items that came in or came back with the last read: "3 new".
    var lastReadNew = 0
    var reading = false
    var problem: String?
    /// Resting after Teams said slow down, until then.
    var backOffUntil: Date?
    /// A read saw a 429: reads come every 5 min until one passes without.
    var slow = false
    /// Microsoft refused the sign-in (a second 401 after renewing, a refresh
    /// token or client it won't take): no loop, whatever the settings, until
    /// a new sign-in or Read now.
    var refused = false
    var presence: TeamsPresence?
    /// The Mac is asleep: nothing is read.
    var asleep = false
    /// For the VIP picker and the channel pickers, read when Settings asks.
    var people: [TeamsMember] = []
    var channelChoices: [TeamsChannelRef] = []

    @ObservationIgnored var onNotices: @MainActor ([ChatNotice]) -> Void = { _ in }
    /// Luna's log (`~/Library/Logs/Luna/nb.log`); tests capture it. Only `TeamsLog`'s words go in.
    @ObservationIgnored var log: @MainActor (String) -> Void
    @ObservationIgnored var savedState: Data?
    /// The rules: VIPs, always-P0 words and reply clocks.
    @ObservationIgnored let rules: ChatRulesStore

    @ObservationIgnored let defaults: UserDefaults?
    @ObservationIgnored let keychain: KeychainStore
    @ObservationIgnored let live: Bool
    @ObservationIgnored let transport: TeamsTransport
    @ObservationIgnored let sleep: @Sendable (Duration) async -> Void
    @ObservationIgnored let sorter: ChatSorting
    @ObservationIgnored let clock: @MainActor () -> Date
    @ObservationIgnored let calendar: Calendar
    @ObservationIgnored var loop: Task<Void, Never>?
    @ObservationIgnored var signingIn: Task<Void, Never>?
    @ObservationIgnored var renewing: Task<String, Error>?
    @ObservationIgnored var heldAccess: String?
    @ObservationIgnored var heldRefresh: String?
    @ObservationIgnored var nextPoll: Date = .distantPast
    @ObservationIgnored var cursors: TeamsCursors
    @ObservationIgnored var members: [String: (at: Date, value: [TeamsMember])] = [:]
    @ObservationIgnored var teams: (at: Date, value: [TeamsChannelRef])?
    @ObservationIgnored var polls = 0
    @ObservationIgnored var polling: Task<Bool, Never>?
    @ObservationIgnored var seen: [String: TeamsItems.Seen] = [:]
    @ObservationIgnored var pendingSort: Set<String> = []
    @ObservationIgnored var power: [NSObjectProtocol] = []
    /// Reads that failed in a row (not a slow-down): the next waits longer.
    @ObservationIgnored var failures = 0
    /// A channel's 403s and 404s in a row, by `team/channel`.
    @ObservationIgnored var channelFailures: [String: Int] = [:]
    /// Tries to fill an item known only by its record, by item id.
    @ObservationIgnored var fillFailures: [String: Int] = [:]
    @ObservationIgnored var fillTried: Set<String> = []
    /// People's emails by Microsoft id, from chats' members and `/users`
    /// (nil: asked, none). In memory only; how a VIP picked by email is
    /// found in a channel post.
    @ObservationIgnored var emails: [String: String?] = [:]

    static let settingsKey = Preference.teams.rawValue
    static let stateKey = Preference.teamsInbox.rawValue

    /// `defaults` nil: held in memory only (`restoring` is a relaunch in a
    /// test). `live` false: never reads by itself and hears no sleep or wake.
    /// The `integrations.teams` flag; tests hand in their own.
    @ObservationIgnored let isEnabled: @MainActor () -> Bool
    @ObservationIgnored let flags: FeatureFlags

    init(defaults: UserDefaults?, keychain: KeychainStore = .shared, live: Bool,
         transport: TeamsTransport = .live,
         sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
         sorter: ChatSorting = AppleChatSorter(tool: "Microsoft Teams"),
         clock: @escaping @MainActor () -> Date = { Date() },
         calendar: Calendar = .current,
         restoring: Data? = nil,
         rules: ChatRulesStore? = nil,
         log: (@MainActor (String) -> Void)? = nil,
         flags: FeatureFlags = .shared,
         enabled: (@MainActor () -> Bool)? = nil) {
        self.flags = flags
        self.isEnabled = enabled ?? { flags.isOn(.integrationsTeams) }
        self.defaults = defaults
        self.log = log ?? { HookServer.writeLog($0) }
        let store = rules ?? (defaults == nil ? ChatRulesStore(defaults: nil) : .shared)
        self.rules = store
        self.keychain = keychain
        self.live = live
        self.transport = transport
        self.sleep = sleep
        self.sorter = sorter
        self.clock = clock
        self.calendar = calendar
        now = clock()
        var s = defaults?.data(forKey: Self.settingsKey).flatMap { try? JSONDecoder().decode(TeamsSettings.self, from: $0) } ?? TeamsSettings()
        s.rules = store.rules
        settings = s
        let saved = (defaults?.data(forKey: Self.stateKey) ?? restoring).flatMap { try? JSONDecoder().decode(TeamsInboxState.self, from: $0) } ?? TeamsInboxState()
        cursors = saved.cursors
        items = Dictionary(saved.records.map { ($0.id, $0.item) }, uniquingKeysWith: { a, _ in a })
        hasTokens = defaults != nil && !(keychain.get(TeamsSettings.refreshTokenItem) ?? keychain.get(TeamsSettings.accessTokenItem) ?? "").isEmpty
        seen = TeamsItems.seen(Array(items.values), now: now, settings: settings)
        if hasTokens, settings.account != nil { state = .connected }
    }


    // MARK: - The minute

    func tick() {
        let at = clock()
        var changed = false
        for (id, item) in items where item.doneAt == nil && item.hydrated && TeamsItems.split(item, now: at) == .done {
            items[id]?.doneAt = at
            changed = true
        }
        for (id, item) in items where item.doneAt.map({ at.timeIntervalSince($0) > TeamsItems.keepDone }) ?? false {
            items[id] = nil
            changed = true
        }
        // Known only by its record, tried and still not filled, a week old: forgotten.
        for (id, item) in items where !item.hydrated && fillTried.contains(id) && at.timeIntervalSince(item.at) > Self.unfilledLimit {
            items[id] = nil
            fillTried.remove(id)
            changed = true
        }
        if changed { save() }
        recompute(notify: true)
    }

    func recompute(notify: Bool) {
        let at = clock()
        now = at
        let shown = Array(items.values.filter(\.hydrated))
        let next = TeamsItems.sections(shown, now: at, settings: settings)
        if next != sections { sections = next }
        if notify {
            let said = TeamsItems.notices(before: seen, after: shown, now: at, settings: settings, presence: presence, calendar: calendar)
            if !said.isEmpty { onNotices(said) }
        }
        seen = TeamsItems.seen(Array(items.values), now: at, settings: settings)
    }

    /// The tab's groups for one chip.
    func sections(_ filter: TeamsFilter) -> TeamsItems.Sections {
        filter == .all ? sections : TeamsItems.sections(Array(items.values.filter(\.hydrated)), filter: filter, now: now, settings: settings)
    }

    /// Writes ids, times, your state and the cursors; never text.
    func save() {
        let state = TeamsInboxState(records: items.values.sorted { $0.id < $1.id }.map(TeamsItemRecord.init), cursors: cursors)
        let data = try? JSONEncoder().encode(state)
        savedState = data
        defaults?.set(data, forKey: Self.stateKey)
    }

    // MARK: - What you do (each only from your click)
    // MARK: - Words

    /// "Inbox · Teams"'s line: "4 open · 1 marked Urgent · you're Busy in Teams, so P1 and up".
    var headline: String { TeamsWords.headline(sections, settings: settings, presence: presence, now: now, calendar: calendar) }
    /// The window sidebar's "Teams read 40 s ago · Acme".
    var sidebarLine: String { TeamsWords.sidebar(lastRead: lastRead, account: settings.account, now: now) }

    #if DEBUG
    /// Snapshots: the thread pane's messages, as a read would have brought them.
    @ObservationIgnored var previewThreads: [String: [TeamsMessageView]] = [:]

    /// Tests: signed in with these tokens, as a sign-in would leave it, without asking Microsoft.
    func adopt(_ tokens: TeamsTokens, account: TeamsAccount?, asked: [String] = TeamsSettings.baseScopes) {
        keep(tokens)
        settings.asked = asked
        settings.account = account
        saveSettings()
        if account != nil { state = .connected }
    }

    /// Tests and snapshots: what a read and a sign-in would have left.
    func preview(state: State, signedIn: Bool, items: [TeamsItem] = [], presence: TeamsPresence? = nil, lastRead: Date? = nil,
                 lastReadNew: Int = 0, people: [TeamsMember] = [], channels: [TeamsChannelRef] = [], signIn: SignIn? = nil) {
        self.state = state
        hasTokens = signedIn
        self.items = Dictionary(items.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        self.presence = presence
        self.lastRead = lastRead
        self.lastReadNew = lastReadNew
        self.people = people
        channelChoices = channels
        self.signIn = signIn
        recompute(notify: false)
    }
    #endif
}
