import Foundation

/// Where a Teams item lives: a chat (1:1, group, a meeting's) or a channel
/// post with its replies.
struct TeamsPlace: Codable, Equatable, Hashable, Sendable {
    enum Kind: String, Codable, Sendable {
        case oneOnOne, group, meeting, channel
    }

    var kind: Kind
    /// The chat's id; for a channel, the channel's.
    var id: String
    /// A channel's team id; nil for a chat.
    var teamId: String? = nil
    /// A group chat's or meeting's topic, the other person in a 1:1, or
    /// "Platform › incidents". Memory only (a record names the place by id).
    var name: String
    /// People in a chat, as last read; 0 when unknown.
    var members = 0

    var isChat: Bool { kind != .channel }
}

/// Who wrote a message: a person (their Microsoft id) or an app (a bot, a
/// connector, a workflow).
struct TeamsAuthor: Codable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var isApp: Bool
    /// From the chat's members, when they were read: how a VIP is matched by email.
    var email: String? = nil

    /// "RS" for Rafa Souza, "AD" for Azure DevOps.
    var initials: String { ChatName.initials(name) }
    var firstName: String { ChatName.first(name) }
}

/// Teams' own flag on a message (`importance`): Urgent and Important.
enum TeamsFlag: String, Codable, Comparable, Sendable {
    case urgent, important

    /// The study's chip: "! URGENT", "IMPORTANT".
    var label: String { self == .urgent ? "! URGENT" : "IMPORTANT" }
    /// The floor it sets: Urgent is P0, Important at least P1.
    var floor: ChatPriority { self == .urgent ? .p0 : .p1 }

    static func < (a: TeamsFlag, b: TeamsFlag) -> Bool { a == .urgent && b == .important }

    /// Graph's `importance`: `urgent`, `high`; `normal` and anything else is none.
    init?(importance: String?) {
        switch importance?.lowercased() {
        case "urgent": self = .urgent
        case "high": self = .important
        default: return nil
        }
    }
}

/// How an item came in, for the tab's chips (All · Chats · Channels · Meetings).
enum TeamsItemKind: String, Codable, CaseIterable, Sendable {
    case chat, groupChat, meetingChat, channelPost, reaction

    /// The study's words in the row's meta: "group chat", "meeting chat", "post".
    var word: String {
        switch self {
        case .chat: "chat"
        case .groupChat: "group chat"
        case .meetingChat: "meeting chat"
        case .channelPost: "post"
        case .reaction: "reaction"
        }
    }
}

/// The Teams tab's chips.
enum TeamsFilter: String, CaseIterable, Sendable {
    case all, chats, channels, meetings

    var title: String {
        switch self {
        case .all: "All"
        case .chats: "Chats"
        case .channels: "Channels"
        case .meetings: "Meetings"
        }
    }

    func admits(_ item: TeamsItem) -> Bool {
        switch self {
        case .all: true
        case .chats: item.kind == .chat || item.kind == .groupChat
        case .channels: item.kind == .channelPost
        case .meetings: item.kind == .meetingChat
        }
    }
}

/// One message as the pane shows it, in memory only.
struct TeamsMessageView: Equatable, Sendable, Identifiable {
    var id: String
    var author: TeamsAuthor
    var text: String
    var at: Date
    var flag: TeamsFlag? = nil
    /// The channel post a thread hangs under (the pane's "the post").
    var isRoot = false
}

/// One row of the Teams tab: a chat (every message from someone else in it
/// folded together) or a channel post and its replies. Text, context and
/// triage words live in memory; what is kept is its `TeamsItemRecord`.
struct TeamsItem: Equatable, Sendable, Identifiable {
    /// `chat:<chat id>`, `post:<team>:<channel>:<root id>`, `reaction:<chat>:<message>`.
    var id: String
    var kind: TeamsItemKind
    var place: TeamsPlace
    var author: TeamsAuthor
    /// The latest folded message, as plain text (mentions as @name). Memory only.
    var text: String
    /// The latest folded message's id, and when it was written.
    var messageId: String
    var at: Date
    /// A channel post's root message id; nil for a chat.
    var rootId: String? = nil
    /// The root's author, for "Goes under Tomás's post". Memory only.
    var rootAuthor: String? = nil
    var count = 1
    /// Replies under a channel post, as last read.
    var replies = 0
    /// Why it is here: `dm`, `group`, `meeting`, `me`, `tag:<name>`,
    /// `broadcast:channel`, `broadcast:team`, `watch`, `reaction`.
    var matched: [String] = []
    /// The most pressing flag Teams set on what's folded in.
    var flag: TeamsFlag? = nil
    /// Up to three messages before the latest. Memory only.
    var context: [TeamsMessageView] = []
    /// Open in Teams: the message's link (a channel's), else the chat's.
    var webUrl = ""
    var triage: ChatTriage? = nil
    /// The floor from Teams' flag and your rules. Memory only.
    var floor: ChatPriority? = nil
    /// The latest message in it is yours.
    var youReplied = false
    /// Your latest asked something (it ended in "?"): "you asked 1 h ago".
    var youAsked = false
    var arrivedAt: Date
    var doneAt: Date? = nil
    var snoozedUntil: Date? = nil
    var reopenedAt: Date? = nil
    var repliedAt: Date? = nil
    var linkedTicket: UUID? = nil
    /// Read from Teams since launch: a record alone has no words yet.
    var hydrated = true

    var priority: ChatPriority? { triage?.priority ?? floor }
    var overridden: Bool { triage?.overridden ?? false }
}

/// What one item keeps on disk, per Mac: ids, times and your state. Never a
/// word of a message, nor a chat's or channel's name: a relaunch reads them
/// again from Teams.
struct TeamsItemRecord: Codable, Equatable, Sendable {
    var id: String
    var kind: TeamsItemKind
    var placeKind: TeamsPlace.Kind
    var placeId: String
    var teamId: String?
    var authorId: String
    var authorIsApp: Bool
    var messageId: String
    var at: Date
    var rootId: String?
    var count: Int
    var replies: Int
    var matched: [String]
    var flag: TeamsFlag?
    var youReplied: Bool
    var youAsked: Bool
    var arrivedAt: Date
    var doneAt: Date?
    var snoozedUntil: Date?
    var reopenedAt: Date?
    var repliedAt: Date?
    var linkedTicket: UUID?
    var priority: ChatPriority?
    var category: ChatCategory?
    var expectsReply: Bool?
    var triageBy: ChatTriageSource?
    var overridden: Bool

    init(_ item: TeamsItem) {
        id = item.id
        kind = item.kind
        placeKind = item.place.kind
        placeId = item.place.id
        teamId = item.place.teamId
        authorId = item.author.id
        authorIsApp = item.author.isApp
        messageId = item.messageId
        at = item.at
        rootId = item.rootId
        count = item.count
        replies = item.replies
        // A tag's name is a label, but it is the message's: kept by kind only.
        matched = item.matched.map { $0.hasPrefix("tag:") ? "tag" : $0 }
        flag = item.flag
        youReplied = item.youReplied
        youAsked = item.youAsked
        arrivedAt = item.arrivedAt
        doneAt = item.doneAt
        snoozedUntil = item.snoozedUntil
        reopenedAt = item.reopenedAt
        repliedAt = item.repliedAt
        linkedTicket = item.linkedTicket
        priority = item.triage?.priority
        category = item.triage?.category
        expectsReply = item.triage?.expectsReply
        triageBy = item.triage?.by
        overridden = item.triage?.overridden ?? false
    }

    /// The item as known before Teams is read again: ids and state, no words.
    var item: TeamsItem {
        var i = TeamsItem(id: id, kind: kind, place: TeamsPlace(kind: placeKind, id: placeId, teamId: teamId, name: ""),
                          author: TeamsAuthor(id: authorId, name: "", isApp: authorIsApp), text: "", messageId: messageId, at: at,
                          rootId: rootId, count: count, replies: replies, matched: matched, flag: flag, youReplied: youReplied,
                          youAsked: youAsked, arrivedAt: arrivedAt, doneAt: doneAt, snoozedUntil: snoozedUntil, reopenedAt: reopenedAt,
                          repliedAt: repliedAt, linkedTicket: linkedTicket)
        if let priority, let category {
            i.triage = ChatTriage(priority: priority, category: category, expectsReply: expectsReply ?? false, summary: "",
                                  why: overridden ? "set by hand" : "", by: triageBy ?? .rules, overridden: overridden)
        }
        i.hydrated = false
        return i
    }
}

/// Where each read got to, per Mac: each chat's and channel's newest change
/// read, and when each channel was last swept for mentions.
struct TeamsCursors: Codable, Equatable, Sendable {
    /// Chat id → the newest `lastModifiedDateTime` read.
    var chats: [String: Date] = [:]
    /// `team/channel` → the newest reply chain change read.
    var channels: [String: Date] = [:]
    var sweptAt: [String: Date] = [:]
}

/// Everything the Teams inbox keeps on disk: the records and the cursors.
struct TeamsInboxState: Codable, Equatable, Sendable {
    var records: [TeamsItemRecord] = []
    var cursors = TeamsCursors()
}

/// What Make a ticket carries to the board: a title, a description quoting
/// the post or chat and linking it, and the project the place's name points to.
struct TeamsTicketDraft: Equatable, Sendable {
    var itemId: String
    var title: String
    var description: String
    var webUrl: String
    var place: String
    var projectId: UUID?
}
