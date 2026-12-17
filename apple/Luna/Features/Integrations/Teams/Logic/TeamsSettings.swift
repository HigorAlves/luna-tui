import Foundation
import LunaCore

/// Who signed in to Microsoft Teams, once `/me` answered: their Microsoft
/// (Entra) id, name, email and organization.
struct TeamsAccount: Codable, Equatable, Sendable {
    var userId: String
    var name: String
    /// `mail`, else `userPrincipalName`: what the study shows ("higor@acme.com").
    var email: String
    var tenantId: String
    /// "Acme": the organization's name, else the email's domain.
    var tenantName: String
}

/// A channel picked from the teams you're in. Only its team's and channel's
/// ids are kept on disk; "Platform › incidents" is read again from Teams
/// (`/me/joinedTeams`, `/teams/{id}/channels`) and held in memory, so a
/// relaunch knows the channel by id until the names come back. Two refs are
/// the same channel whatever names they carry.
struct TeamsChannelRef: Codable, Hashable, Identifiable, Sendable {
    var teamId: String
    var channelId: String
    /// The team's and channel's names, in memory only; empty until read.
    var team: String
    var channel: String

    init(teamId: String, channelId: String, team: String = "", channel: String = "") {
        self.teamId = teamId
        self.channelId = channelId
        self.team = team
        self.channel = channel
    }

    var id: String { "\(teamId)/\(channelId)" }
    /// Its names are known (read from Teams since launch).
    var named: Bool { !channel.isEmpty }
    /// "Platform › incidents"; "a channel" until its names are read.
    var label: String {
        guard named else { return "a channel" }
        return team.isEmpty ? channel : "\(team) › \(channel)"
    }

    static func == (a: TeamsChannelRef, b: TeamsChannelRef) -> Bool { a.teamId == b.teamId && a.channelId == b.channelId }
    func hash(into h: inout Hasher) { h.combine(teamId); h.combine(channelId) }

    private enum CodingKeys: String, CodingKey { case teamId, channelId }

    /// Names an older build kept are read past and dropped at the next save.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(teamId: try c.decode(String.self, forKey: .teamId), channelId: try c.decode(String.self, forKey: .channelId))
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(teamId, forKey: .teamId)
        try c.encode(channelId, forKey: .channelId)
    }
}

/// What Luna may do in Teams: the study's "What Luna may do" list, each one
/// a Microsoft Graph delegated permission.
enum TeamsPermission: String, CaseIterable, Codable, Sendable {
    case chatRead, channelRead, people, presence, send, markRead

    /// The scopes it is, as Microsoft spells them.
    var scopes: [String] {
        switch self {
        case .chatRead: ["Chat.Read"]
        case .channelRead: ["ChannelMessage.Read.All"]
        case .people: ["User.ReadBasic.All"]
        case .presence: ["Presence.Read"]
        case .send: ["ChatMessage.Send", "ChannelMessage.Send"]
        case .markRead: ["Chat.ReadWrite"]
        }
    }

    /// The row's words.
    var title: String {
        switch self {
        case .chatRead: "Read your chats and meeting chats"
        case .channelRead: "Read messages in channels you follow"
        case .people: "Know who wrote a channel post, for VIPs by email"
        case .presence: "See your Teams status, for quiet"
        case .send: "Send a reply as you, only when you press Reply"
        case .markRead: "Mark as read in Teams"
        }
    }

    /// The row's second line: the scopes, and the study's note.
    var caption: String {
        let names = scopes.joined(separator: " · ")
        switch self {
        case .channelRead: return "\(names) · your admin approves it"
        case .markRead: return "\(names) · optional, asked when you turn it on"
        default: return names
        }
    }

    /// Needs an admin's yes in most organizations (Microsoft's "Admin consent required").
    var needsAdmin: Bool { self == .channelRead }
}

/// Settings → Chat → Microsoft Teams, as one JSON value per Mac in defaults.
/// The two tokens are never here, only in the Keychain (`accessTokenItem`,
/// `refreshTokenItem`).
struct TeamsSettings: Codable, Equatable, Sendable {
    /// Frozen Keychain item names: renaming one orphans the sign-in.
    static let accessTokenItem = "teams-access-token"
    static let refreshTokenItem = "teams-refresh-token"

    /// Luna's own app registration with Microsoft, once it exists: the one
    /// place its client ID goes. Empty until then, and the Client ID you
    /// enter in Settings is used instead.
    static let lunaClientId = ""
    /// Work and school accounts of any organization: personal Microsoft
    /// accounts have no Teams Graph API.
    static let defaultTenant = "organizations"

    /// What sign-in always asks for: who you are, a refresh token, your
    /// chats, your status, replies, the teams and channels you're in (for
    /// picking the ones to follow), and people's basic profiles (a channel
    /// post's author's email, for VIPs). None needs an admin's yes
    /// (learn.microsoft.com's permissions reference, checked 2026-11-02).
    static let baseScopes = ["offline_access", "User.Read", "Chat.Read", "Presence.Read",
                             "ChatMessage.Send", "ChannelMessage.Send", "Team.ReadBasic.All", "Channel.ReadBasic.All",
                             "User.ReadBasic.All"]

    /// The intervals Read every offers, in minutes.
    static let readIntervals = [1, 2, 5, 10, 15]

    /// The header's switch: off, nothing is read and the inbox's tab rests.
    var enabled = true
    /// The Client ID you registered in Azure; empty uses Luna's own (`lunaClientId`).
    var clientId = ""
    /// Your organization's tenant id or domain; empty is `organizations`.
    var tenant = ""
    var account: TeamsAccount? = nil
    /// The scopes Microsoft granted with the last token, as it spelled them.
    var granted: [String] = []
    /// The scopes the last sign-in asked for: renewal asks for these again (never more).
    var asked: [String] = []
    /// When the access token runs out; renewed a minute before.
    var tokenExpires: Date? = nil
    /// Channels answered 403 (no admin consent yet): "Waiting on admin".
    var channelsRefused = false

    var readEveryMinutes = 1

    // Watch
    /// 1:1 and group chats: every message from someone else comes in.
    var chats = true
    /// Chats of meetings you were in.
    var meetingChats = true
    /// You, and tags you're in, in every chat and every channel Luna reads.
    var mentions = true
    /// @channel and @team, only in channels you watch.
    var broadcasts = false
    /// Channels whose every post comes in: the ones you follow (by id on disk).
    var channels: [TeamsChannelRef] = []
    /// Read in as settled, never asking you: no reply needed (by id on disk).
    var muted: [TeamsChannelRef] = []
    /// The study's "bots and connectors" token in Muted: an app's post is settled.
    var muteApps = true

    // Priority
    /// Teams' own Urgent (P0) and Important (at least P1), before any rule.
    var useFlags = true
    /// The rules in force: `ChatRulesStore`'s value, set when the inbox starts and kept there by every edit; never coded here.
    var rules = ChatRules()
    /// Quiet hours: only P0 notices in them.
    var quietHours: ChatQuietHours? = .standard
    /// While Teams says Busy or Do not disturb, only P1 and up are said.
    var quietWithPresence = true
    /// Apple's on-device model sorts what the rules don't decide.
    var sortTheRest = false
    /// Done also marks the chat read in Teams (needs `Chat.ReadWrite`).
    var markRead = false

    init() {}

    private enum CodingKeys: String, CodingKey {
        case enabled, clientId, tenant, account, granted, asked, tokenExpires, channelsRefused, readEveryMinutes
        case chats, meetingChats, mentions, broadcasts, channels, muted, muteApps
        case useFlags, quietHours, quietWithPresence, sortTheRest, markRead
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ k: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: k)) ?? nil) ?? fallback }
        enabled = get(.enabled, true)
        clientId = get(.clientId, "")
        tenant = get(.tenant, "")
        account = try? c.decodeIfPresent(TeamsAccount.self, forKey: .account)
        granted = get(.granted, [String]())
        asked = get(.asked, [String]())
        tokenExpires = try? c.decodeIfPresent(Date.self, forKey: .tokenExpires)
        channelsRefused = get(.channelsRefused, false)
        readEveryMinutes = max(1, get(.readEveryMinutes, 1))
        chats = get(.chats, true)
        meetingChats = get(.meetingChats, true)
        mentions = get(.mentions, true)
        broadcasts = get(.broadcasts, false)
        channels = get(.channels, [TeamsChannelRef]())
        muted = get(.muted, [TeamsChannelRef]())
        muteApps = get(.muteApps, true)
        useFlags = get(.useFlags, true)
        if c.contains(.quietHours) { quietHours = try? c.decodeIfPresent(ChatQuietHours.self, forKey: .quietHours) }
        quietWithPresence = get(.quietWithPresence, true)
        sortTheRest = get(.sortTheRest, false)
        markRead = get(.markRead, false)
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(clientId, forKey: .clientId)
        try c.encode(tenant, forKey: .tenant)
        try c.encodeIfPresent(account, forKey: .account)
        try c.encode(granted, forKey: .granted)
        try c.encode(asked, forKey: .asked)
        try c.encodeIfPresent(tokenExpires, forKey: .tokenExpires)
        try c.encode(channelsRefused, forKey: .channelsRefused)
        try c.encode(readEveryMinutes, forKey: .readEveryMinutes)
        try c.encode(chats, forKey: .chats)
        try c.encode(meetingChats, forKey: .meetingChats)
        try c.encode(mentions, forKey: .mentions)
        try c.encode(broadcasts, forKey: .broadcasts)
        try c.encode(channels, forKey: .channels)
        try c.encode(muted, forKey: .muted)
        try c.encode(muteApps, forKey: .muteApps)
        try c.encode(useFlags, forKey: .useFlags)
        if let quietHours { try c.encode(quietHours, forKey: .quietHours) } else { try c.encodeNil(forKey: .quietHours) }
        try c.encode(quietWithPresence, forKey: .quietWithPresence)
        try c.encode(sortTheRest, forKey: .sortTheRest)
        try c.encode(markRead, forKey: .markRead)
    }

    /// The client ID sign-in uses: yours, else Luna's own.
    var effectiveClientId: String {
        let mine = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        return mine.isEmpty ? Self.lunaClientId : mine
    }

    /// The tenant sign-in asks: yours, else any organization's.
    var effectiveTenant: String {
        let mine = tenant.trimmingCharacters(in: .whitespacesAndNewlines)
        return mine.isEmpty ? Self.defaultTenant : mine
    }

    /// What sign-in asks for: the base, plus Chat.ReadWrite once Mark read
    /// is on, plus ChannelMessage.Read.All when channels are to be read.
    func scopes(channels: Bool) -> [String] {
        var all = Self.baseScopes
        if channels { all += TeamsPermission.channelRead.scopes }
        if markRead { all += TeamsPermission.markRead.scopes }
        return all
    }

    /// Microsoft granted it with the last token.
    func has(_ p: TeamsPermission) -> Bool {
        let held = Set(granted.map { $0.lowercased() })
        return p.scopes.allSatisfy { held.contains($0.lowercased()) }
    }

    /// The study's pill: granted, waiting on an admin, or off (not asked).
    enum Grant: Equatable, Sendable { case granted, waiting, off }

    func grant(_ p: TeamsPermission) -> Grant {
        switch p {
        case .channelRead: return has(p) && !channelsRefused ? .granted : .waiting
        case .markRead: return markRead && has(p) ? .granted : (markRead ? .waiting : .off)
        // Added after the first sign-ins: off until the next one asks for it.
        case .people: return has(p) || granted.isEmpty ? .granted : .off
        default: return has(p) || granted.isEmpty ? .granted : .waiting
        }
    }

    /// Seconds between two reads.
    var interval: TimeInterval { TimeInterval(max(1, readEveryMinutes) * 60) }

    func replySeconds(_ p: ChatPriority) -> TimeInterval? { rules.replySeconds(p) }

    func isWatched(team: String, channel: String) -> Bool { channels.contains { $0.teamId == team && $0.channelId == channel } }
    func isMuted(team: String, channel: String) -> Bool { muted.contains { $0.teamId == team && $0.channelId == channel } }
}
