import Foundation
import LunaCore
import Observation
import AppKit

// What you do in `TeamsInbox`, each only from your click.
@MainActor
extension TeamsInbox {
    /// Sends your reply as you: in the chat, or under the post (never a
    /// new post). Then the item is done, answered by you.
    func reply(_ id: String, text: String) async throws {
        guard let item = items[id], isSetUp else { throw TeamsError.signInNeeded("Teams isn't signed in.") }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        let client = client()
        let html = TeamsText.html(words)
        switch item.kind {
        case .channelPost:
            guard let team = item.place.teamId, let root = item.rootId else { throw TeamsError.failed("This post can't be answered from Luna.") }
            try await client.reply(team: team, channel: item.place.id, post: root, html: html)
        default:
            try await client.send(chat: item.place.id, html: html)
        }
        let at = clock()
        update(id) {
            $0.doneAt = at
            $0.youReplied = true
            $0.youAsked = words.hasSuffix("?")
            $0.repliedAt = at
            $0.snoozedUntil = nil
        }
    }

    /// Done; with Mark read on (and Chat.ReadWrite granted), the chat is marked read in Teams too.
    func done(_ id: String) async {
        guard let item = items[id], item.doneAt == nil else { return }
        let at = clock()
        update(id) { $0.doneAt = at; $0.snoozedUntil = nil }
        guard settings.markRead, settings.has(.markRead), item.place.isChat, let a = settings.account, !a.tenantId.isEmpty else { return }
        do { try await client().markRead(chat: item.place.id, userId: a.userId, tenantId: a.tenantId) } catch {
            log("Teams: markChatReadForUser failed: \(TeamsLog.words(error))")
        }
    }

    func undoDone(_ id: String) { update(id) { $0.doneAt = nil; $0.reopenedAt = nil } }

    /// Snoozed until then (`ChatItems.snoozeOptions`, Slack's); nil wakes it.
    func snooze(_ id: String, until: Date?) { update(id) { $0.snoozedUntil = until } }

    func setPriority(_ id: String, _ p: ChatPriority) {
        update(id) { item in
            if var t = item.triage {
                t.priority = p
                t.overridden = true
                t.by = .you
                item.triage = t
            } else {
                item.triage = ChatTriage(priority: p, category: .fyi, expectsReply: false, summary: ChatItems.firstLine(item.text),
                                         why: "set by hand", by: .you, overridden: true)
            }
        }
    }

    func webURL(_ id: String) -> URL? { items[id].flatMap { URL(string: $0.webUrl) } }

    /// Open in Teams ↗: the message's link (a chat's own when Teams gives none).
    func openInTeams(_ id: String) {
        guard !HookServer.isTestHost, let url = webURL(id) else { return }
        NSWorkspace.shared.open(url)
    }

    func makeTicketDraft(_ id: String, projects: [BoardProject] = [], ticketExists: (UUID) -> Bool = { _ in false }) -> TeamsTicketDraft? {
        guard let item = items[id] else { return nil }
        if let t = item.linkedTicket, ticketExists(t) { return nil }
        return TeamsItems.ticketDraft(item, projects: projects)
    }

    func linked(_ id: String, ticket: UUID?) { update(id) { $0.linkedTicket = ticket } }

    /// The post and its replies, or the chat's latest messages, for the
    /// pane: read when shown, never kept.
    func thread(_ id: String) async throws -> [TeamsMessageView] {
        #if DEBUG
        if let shown = previewThreads[id] { return shown }
        #endif
        guard let item = items[id], isSetUp else { return [] }
        let client = client()
        switch item.kind {
        case .channelPost:
            guard let team = item.place.teamId, let root = item.rootId else { return [] }
            let post = try await client.channelPost(team: team, channel: item.place.id, id: root)
            let replies = try await client.replies(team: team, channel: item.place.id, id: root)
            return (post.map { [TeamsMessageView(id: $0.id, author: $0.author, text: $0.text, at: $0.created, flag: $0.flag, isRoot: true)] } ?? [])
                + replies.map { TeamsMessageView(id: $0.id, author: $0.author, text: $0.text, at: $0.created, flag: $0.flag) }
        default:
            return try await client.chatMessages(item.place.id, since: nil, top: 20, pages: 1)
                .map { TeamsMessageView(id: $0.id, author: $0.author, text: $0.text, at: $0.created, flag: $0.flag) }
        }
    }

    func item(_ id: String) -> TeamsItem? { items[id] }

    func update(_ id: String, _ change: (inout TeamsItem) -> Void) {
        guard var item = items[id] else { return }
        change(&item)
        guard item != items[id] else { return }
        items[id] = item
        save()
        recompute(notify: false)
    }
}
