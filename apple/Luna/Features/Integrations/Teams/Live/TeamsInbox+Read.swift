import Foundation
import LunaCore
import Observation
import AppKit

// One read of `TeamsInbox`: `gather` and what it fills.
@MainActor
extension TeamsInbox {
    struct Gathered {
        var changed: [String: TeamsItem] = [:]
        var base: [String: TeamsItem?] = [:]
        var pending: Set<String> = []
        var new: Set<String> = []
    }

    /// Your presence; every chat's newest message in one request, and the
    /// messages of each chat that moved; the channels you follow (posts with
    /// their replies), and the others round-robin for mentions of you
    /// (`sweepSize`); a few items known only by id filled; folded, through
    /// your rules, then written. Nothing moves until it
    /// is written: a failure midway leaves the next read to find the same.
    func gather(_ client: TeamsClient, me: TeamsAccount, force: Bool) async throws {
        let start = clock()
        var g = Gathered()
        polls += 1
        var moved = cursors
        let firstLook = start.addingTimeInterval(-TeamsItems.firstLookback)
        let s = settings

        func current(_ id: String) -> TeamsItem? {
            if let c = g.changed[id] { return c }
            let stored = items[id]
            if g.base[id] == nil { g.base[id] = .some(stored) }
            return stored
        }

        func ingest(_ m: TeamsItems.Incoming, mentionsMe: Bool, tag: String?, muted: Bool) {
            let verdict = TeamsItems.rules(TeamsItems.RuleInput(author: m.author, text: m.text, place: m.place, kind: m.kind,
                                                               mentionsMe: mentionsMe, tag: tag, flag: m.flag,
                                                               isOwn: m.author.id == me.userId, muted: muted), settings: s)
            guard case .keep(let floor, let triage, _) = verdict else { return }
            let existing = current(m.id)
            var folded = TeamsItems.fold(existing, m, now: start)
            folded.item.floor = floor
            if folded.retriage {
                let previous = existing?.triage
                folded.item.triage = triage.map { ChatItems.keepOverride(previous, $0) } ?? (previous?.overridden == true ? previous : nil)
                g.pending.insert(m.id)
                if existing == nil || (existing?.doneAt != nil && folded.item.doneAt == nil) { g.new.insert(m.id) }
            }
            if folded.item != existing { g.changed[m.id] = folded.item }
        }

        func movement(_ id: String, _ mv: TeamsItems.Movement) {
            guard let item = current(id) else { return }
            let touched = TeamsItems.touch(item, mv, now: start)
            if touched.retriage { g.pending.insert(id) }
            if touched.item != item { g.changed[id] = touched.item }
        }

        func view(_ m: TeamsMessage, root: Bool = false) -> TeamsMessageView {
            TeamsMessageView(id: m.id, author: m.author, text: m.text, at: m.created, flag: m.flag, isRoot: root)
        }

        // 0. Your status, for quiet.
        if s.quietWithPresence, s.has(.presence) {
            do { presence = TeamsPresence(availability: try await client.presence()) } catch let e as TeamsError {
                if case .throttled = e { throw e }
                if case .signInNeeded = e { throw e }
            }
        }

        // 1. Chats: one request for every chat's newest message, then the ones that moved.
        let chats = try await client.chats()
        for chat in chats {
            let kind: TeamsItemKind = switch chat.kind {
            case .oneOnOne: .chat
            case .meeting: .meetingChat
            default: .groupChat
            }
            let allowed = chat.kind == .meeting ? s.meetingChats : s.chats
            guard allowed || s.mentions else { continue }
            let id = TeamsItems.chatId(chat.id)
            let stale = items[id].map { !$0.hydrated } ?? false
            let cursor = moved.chats[chat.id] ?? firstLook
            guard stale || (chat.lastMessageAt.map { $0 > cursor } ?? false) else { continue }
            let messages = try await client.chatMessages(chat.id, since: stale ? nil : cursor, top: stale ? 10 : 50)
            var newest = moved.chats[chat.id] ?? firstLook
            var people: [TeamsMember]? = nil
            func roster() async -> [TeamsMember] {
                if let people { return people }
                let found = await membersOf(chat.id, client)
                people = found
                return found
            }
            for (i, m) in messages.enumerated() {
                if m.modified > newest { newest = m.modified }
                if m.author.id == me.userId {
                    // A reaction on your message from someone else, newer than the last read.
                    for r in m.reactions where r.userId != me.userId && r.at > cursor && s.chats {
                        let who = await roster().first { $0.userId == r.userId }
                        let author = TeamsAuthor(id: r.userId, name: who?.name ?? "Someone", isApp: false, email: who?.email)
                        let place = await chatPlace(chat, me: me, roster: await roster())
                        ingest(TeamsItems.Incoming(id: TeamsItems.reactionId(chat: chat.id, message: m.id), kind: .reaction, place: place,
                                                   author: author, text: "\(r.type) on your message from @\(author.name)", messageId: m.id,
                                                   at: r.at, webUrl: chat.webUrl, matched: ["reaction"]),
                               mentionsMe: false, tag: nil, muted: false)
                    }
                    continue
                }
                guard stale || m.created > cursor || m.modified > cursor else { continue }
                let keys = TeamsItems.matches(m.mentions, me: me.userId, watched: false, settings: s)
                guard allowed || keys.contains("me") else { continue }
                let crew = await roster()
                var author = m.author
                author.email = crew.first { $0.userId == author.id }?.email
                if author.name.isEmpty { author.name = crew.first { $0.userId == author.id }?.name ?? "Someone" }
                let base = chat.kind == .oneOnOne ? "dm" : chat.kind == .meeting ? "meeting" : "group"
                let context = messages[max(0, i - 3)..<i].map { view($0) }
                ingest(TeamsItems.Incoming(id: id, kind: kind, place: await chatPlace(chat, me: me, roster: crew), author: author,
                                           text: m.text, messageId: m.id, at: m.created, context: Array(context),
                                           webUrl: chat.webUrl, matched: (allowed ? [base] : []) + keys, flag: m.flag),
                       mentionsMe: keys.contains("me"), tag: nil, muted: false)
            }
            if let latest = messages.last, latest.author.id == me.userId {
                movement(id, TeamsItems.Movement(replies: current(id)?.replies ?? 0, latestIsYours: true, latestAt: latest.created,
                                                 asked: latest.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")))
            }
            if let last = chat.lastMessageAt, last > newest { newest = last }
            moved.chats[chat.id] = newest
        }

        // 2. Channels you follow: every post and reply; the others, round-robin, for mentions of you.
        let readChannels = !s.channelsRefused || force
        if readChannels {
            let wantsNames = s.channels.contains { !$0.named } || s.muted.contains { !$0.named }
                || items.values.contains { !$0.hydrated && $0.kind == .channelPost }
            if wantsNames || s.mentions { nameChannels(try? await channelList(client)) }
            var targets: [(ref: TeamsChannelRef, watched: Bool)] = s.channels.map { (named($0), true) }
            if s.mentions {
                let followed = Set(s.channels.map(\.id))
                let others = (teams?.value ?? []).filter { !followed.contains($0.id) && (channelFailures[$0.id] ?? 0) < Self.channelGiveUp }
                    .sorted { (moved.sweptAt[$0.id] ?? .distantPast, $0.id) < (moved.sweptAt[$1.id] ?? .distantPast, $1.id) }
                targets += others.prefix(Self.sweepSize(others: others.count, interval: s.interval)).map { ($0, false) }
            }
            channelLoop: for (ref, watchedChannel) in targets {
                let posts: [TeamsMessage]
                do {
                    posts = try await client.channelPosts(team: ref.teamId, channel: ref.channelId)
                } catch TeamsError.forbidden {
                    guard settings.has(.channelRead) else {
                        // No admin consent for ChannelMessage.Read.All yet: "Waiting on admin".
                        if !settings.channelsRefused { log("Teams: channels wait on your admin (403)") }
                        settings.channelsRefused = true
                        saveSettings()
                        break channelLoop
                    }
                    // Granted, so only this channel is closed to you (a private one, a team you left).
                    channelFailures[ref.id, default: 0] += 1
                    log("Teams: one channel answered 403 (\(channelFailures[ref.id] ?? 0) in a row); skipped")
                    continue
                } catch is TeamsNotFound {
                    channelFailures[ref.id, default: 0] += 1
                    log("Teams: one channel is gone (404); skipped")
                    continue
                }
                channelFailures[ref.id] = nil
                if settings.channelsRefused {
                    settings.channelsRefused = false
                    saveSettings()
                }
                moved.sweptAt[ref.id] = start
                let cursor = moved.channels[ref.id] ?? firstLook
                var newest = cursor
                let place = TeamsPlace(kind: .channel, id: ref.channelId, teamId: ref.teamId, name: ref.named ? ref.label : "")
                let muted = s.isMuted(team: ref.teamId, channel: ref.channelId)
                for post in posts {
                    let thread = [post] + post.replies
                    let chain = thread.map(\.modified).max() ?? post.modified
                    if chain > newest { newest = chain }
                    let id = TeamsItems.postId(team: ref.teamId, channel: ref.channelId, root: post.id)
                    let stale = items[id].map { !$0.hydrated } ?? false
                    guard chain > cursor || stale else { continue }
                    let rootAuthor = post.author.name
                    for (i, m) in thread.enumerated() where m.author.id != me.userId && (stale || m.created > cursor || m.modified > cursor) {
                        let keys = TeamsItems.matches(m.mentions, me: me.userId, watched: watchedChannel, settings: s)
                        let inThread = current(id) != nil || thread.contains { $0.author.id == me.userId }
                        guard watchedChannel || !keys.filter({ $0 == "me" }).isEmpty || inThread else { continue }
                        let context = thread[max(0, i - 3)..<i].map { view($0, root: $0.id == post.id) }
                        var author = m.author
                        author.email = await email(of: author, client)
                        ingest(TeamsItems.Incoming(id: id, kind: .channelPost, place: place, author: author, text: m.text,
                                                   messageId: m.id, at: m.created, rootId: post.id, rootAuthor: rootAuthor,
                                                   context: Array(context), webUrl: post.webUrl ?? m.webUrl ?? "",
                                                   matched: (watchedChannel ? ["watch"] : []) + keys, flag: m.flag,
                                                   replies: post.replyCount),
                               mentionsMe: keys.contains("me") || keys.contains { $0.hasPrefix("tag:") },
                               tag: keys.first { $0.hasPrefix("tag:") }.map { String($0.dropFirst(4)) }, muted: muted)
                    }
                    if current(id) != nil, let latest = thread.max(by: { $0.created < $1.created }) {
                        movement(id, TeamsItems.Movement(replies: post.replyCount, latestIsYours: latest.author.id == me.userId,
                                                         latestAt: latest.created,
                                                         asked: latest.text.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix("?")))
                    }
                }
                moved.channels[ref.id] = newest
            }
        }

        // 3. Items a relaunch knows only by id, that neither step read again
        // (an older post, a channel no longer followed, a quiet chat): filled
        // straight from Teams, the newest few a read. Gone (404), or still
        // unfilled after a few tries, they are forgotten.
        var dropped: Set<String> = []
        // Done ones wait: their chat or post moving brings them back filled.
        let unfilled = items.values.filter { $0.doneAt == nil && !$0.hydrated && current($0.id)?.hydrated != true }
            .filter { $0.kind != .channelPost || readChannels }
            .sorted { ($0.at, $0.id) > ($1.at, $1.id) }
            .prefix(Self.fillBudget)
        for item in unfilled {
            fillTried.insert(item.id)
            do {
                guard let m = try await fill(item, client: client, chats: chats, me: me) else {
                    dropped.insert(item.id)
                    continue
                }
                ingest(m.incoming, mentionsMe: m.mentionsMe, tag: nil, muted: m.muted)
                if current(item.id)?.hydrated == true { fillFailures[item.id] = nil } else { fillFailures[item.id, default: 0] += 1 }
            } catch is TeamsNotFound {
                dropped.insert(item.id)
            } catch let e as TeamsError {
                switch e {
                case .throttled, .signInNeeded: throw e
                case .forbidden, .failed: fillFailures[item.id, default: 0] += 1
                }
            }
            if (fillFailures[item.id] ?? 0) >= Self.fillGiveUp { dropped.insert(item.id) }
        }
        if !dropped.isEmpty { log("Teams: forgot \(dropped.count) item\(dropped.count == 1 ? "" : "s") Teams no longer has") }

        // 4. Written: what you did to an item while the read ran outlives it.
        for (id, polled) in g.changed where !dropped.contains(id) {
            let base = g.base[id] ?? nil
            items[id] = Self.merge(polled, base: base, current: items[id])
        }
        for id in dropped {
            items[id] = nil
            fillFailures[id] = nil
            fillTried.remove(id)
        }
        cursors = moved
        lastReadNew = g.new.count
        save()
        pendingSort = g.pending
        recompute(notify: true)
    }

    /// The read's item, with what you did since it first looked kept.
    nonisolated static func merge(_ polled: TeamsItem, base: TeamsItem?, current: TeamsItem?) -> TeamsItem {
        guard let current, current != base else { return polled }
        var m = polled
        m.doneAt = current.doneAt
        m.snoozedUntil = current.snoozedUntil
        m.reopenedAt = current.doneAt == nil ? polled.reopenedAt : current.reopenedAt
        m.linkedTicket = current.linkedTicket
        m.youReplied = current.youReplied || polled.youReplied
        if let a = current.repliedAt, m.repliedAt.map({ $0 < a }) ?? true { m.repliedAt = a }
        if let t = current.triage, t.overridden { m.triage = ChatItems.keepOverride(t, polled.triage ?? t) }
        return m
    }

    /// A chat's place: its topic, else the others' names; how many people.
    func chatPlace(_ chat: TeamsChat, me: TeamsAccount, roster: [TeamsMember]) async -> TeamsPlace {
        let others = roster.filter { $0.userId != me.userId }
        let name = chat.topic.flatMap { $0.isEmpty ? nil : $0 }
            ?? (chat.kind == .oneOnOne ? others.first?.name : others.prefix(3).map(\.name).joined(separator: ", "))
            ?? ""
        return TeamsPlace(kind: chat.kind, id: chat.id, name: name, members: roster.count)
    }

    /// What a direct read of an unfilled item hands `ingest`: its own
    /// message's words (or, when Teams no longer has that one, the newest by
    /// someone else), at its own id and time, so it fills without counting
    /// as new. nil: the post or chat is gone.
    struct Filled {
        var incoming: TeamsItems.Incoming
        var mentionsMe: Bool
        var muted: Bool
    }

    func fill(_ item: TeamsItem, client: TeamsClient, chats: [TeamsChat], me: TeamsAccount) async throws -> Filled? {
        let mentionsMe = item.matched.contains("me") || item.matched.contains("tag")
        func words(_ thread: [TeamsMessage]) -> TeamsMessage? {
            thread.first { $0.id == item.messageId } ?? thread.last { $0.author.id != me.userId }
        }
        func views(_ thread: [TeamsMessage], before m: TeamsMessage, root: String? = nil) -> [TeamsMessageView] {
            guard let i = thread.firstIndex(where: { $0.id == m.id }) else { return [] }
            return thread[max(0, i - 3)..<i].map { TeamsMessageView(id: $0.id, author: $0.author, text: $0.text, at: $0.created, flag: $0.flag,
                                                                    isRoot: $0.id == root) }
        }
        switch item.kind {
        case .channelPost:
            guard let team = item.place.teamId, let root = item.rootId,
                  let post = try await client.channelPost(team: team, channel: item.place.id, id: root) else { return nil }
            let replies = try await client.replies(team: team, channel: item.place.id, id: root)
            let thread = [post] + replies
            guard let m = words(thread) else { throw TeamsError.failed("nothing to fill it from") }
            var author = m.author
            author.email = await email(of: author, client)
            let ref = named(TeamsChannelRef(teamId: team, channelId: item.place.id))
            let place = TeamsPlace(kind: .channel, id: item.place.id, teamId: team, name: ref.named ? ref.label : "")
            return Filled(incoming: TeamsItems.Incoming(id: item.id, kind: .channelPost, place: place, author: author, text: m.text,
                                                        messageId: item.messageId, at: item.at, rootId: root, rootAuthor: post.author.name,
                                                        context: views(thread, before: m, root: root), webUrl: post.webUrl ?? m.webUrl ?? "",
                                                        matched: item.matched, flag: m.flag, replies: replies.count),
                          mentionsMe: mentionsMe, muted: settings.isMuted(team: team, channel: item.place.id))
        case .chat, .groupChat, .meetingChat, .reaction:
            let chatId = item.place.id
            let chat: TeamsChat
            if let listed = chats.first(where: { $0.id == chatId }) { chat = listed } else {
                guard let found = try await client.chat(chatId) else { return nil }
                chat = found
            }
            let messages = try await client.chatMessages(chatId, since: nil, top: 20, pages: 1)
            let crew = await membersOf(chatId, client)
            let place = await chatPlace(chat, me: me, roster: crew)
            if item.kind == .reaction {
                // "👍 on your message from @Rafa": your message, and their reaction on it.
                guard let mine = messages.first(where: { $0.id == item.messageId }),
                      let r = mine.reactions.first(where: { $0.userId == item.author.id }) else { throw TeamsError.failed("nothing to fill it from") }
                let who = crew.first { $0.userId == r.userId }
                let author = TeamsAuthor(id: r.userId, name: who?.name ?? "Someone", isApp: false, email: who?.email)
                return Filled(incoming: TeamsItems.Incoming(id: item.id, kind: .reaction, place: place, author: author,
                                                            text: "\(r.type) on your message from @\(author.name)", messageId: item.messageId,
                                                            at: item.at, webUrl: chat.webUrl, matched: item.matched),
                              mentionsMe: false, muted: false)
            }
            guard let m = words(messages) else { throw TeamsError.failed("nothing to fill it from") }
            var author = m.author
            author.email = crew.first { $0.userId == author.id }?.email
            if author.name.isEmpty { author.name = crew.first { $0.userId == author.id }?.name ?? "Someone" }
            return Filled(incoming: TeamsItems.Incoming(id: item.id, kind: item.kind, place: place, author: author, text: m.text,
                                                        messageId: item.messageId, at: item.at, context: views(messages, before: m),
                                                        webUrl: chat.webUrl, matched: item.matched, flag: m.flag),
                          mentionsMe: mentionsMe, muted: false)
        }
    }

    /// A person's email, for VIPs picked by email: the chats' members seen
    /// first, else (with User.ReadBasic.All granted) `/users/{id}`, once
    /// per person per launch. Asked only while a VIP has an email Teams'
    /// id alone wouldn't match.
    func email(of author: TeamsAuthor, _ client: TeamsClient) async -> String? {
        if let e = author.email { return e }
        guard !author.isApp else { return nil }
        if let known = emails[author.id] { return known }
        let vips = settings.rules.vips
        guard vips.contains(where: { $0.email != nil }), !vips.contains(where: { $0.teamsId == author.id }),
              settings.has(.people) else { return nil }
        do {
            let found = try await client.userEmail(author.id)
            emails[author.id] = .some(found)
            if let found { learnEmails([TeamsMember(userId: author.id, name: author.name, email: found)]) }
            return found
        } catch let e as TeamsError {
            if case .throttled = e { return nil }
            emails[author.id] = .some(nil)
            return nil
        } catch {
            emails[author.id] = .some(nil)
            return nil
        }
    }

    /// How many of `others` channels one read sweeps: enough that each is
    /// read about once a `sweepCycle`, `sweepBudget` at most. 0 with none.
    nonisolated static func sweepSize(others: Int, interval: TimeInterval) -> Int {
        guard others > 0 else { return 0 }
        return min(sweepBudget, others, max(1, Int((Double(others) * interval / sweepCycle).rounded(.up))))
    }

    /// Minutes until every channel you don't follow was looked through once.
    nonisolated static func sweepMinutes(others: Int, interval: TimeInterval) -> Int {
        let per = sweepSize(others: others, interval: interval)
        guard per > 0 else { return Int(sweepCycle / 60) }
        let reads = (others + per - 1) / per
        return max(Int(interval / 60), Int((Double(reads) * interval / 60).rounded(.up)))
    }

    /// A channel with the names Teams gave it since launch (memory only).
    func named(_ ref: TeamsChannelRef) -> TeamsChannelRef {
        guard !ref.named, let known = teams?.value.first(where: { $0 == ref }) else { return ref }
        return known
    }

    /// Your followed and muted channels get their names back from the
    /// listing (only their ids are on disk).
    func nameChannels(_ listing: [TeamsChannelRef]?) {
        guard let listing, !listing.isEmpty else { return }
        func fill(_ list: [TeamsChannelRef]) -> [TeamsChannelRef] { list.map { r in r.named ? r : (listing.first { $0 == r } ?? r) } }
        let channels = fill(settings.channels), muted = fill(settings.muted)
        if channels.map(\.label) != settings.channels.map(\.label) { settings.channels = channels }
        if muted.map(\.label) != settings.muted.map(\.label) { settings.muted = muted }
    }

    /// A chat's people, read once an hour at most; their emails match VIPs.
    func membersOf(_ chatId: String, _ client: TeamsClient) async -> [TeamsMember] {
        if let m = members[chatId], clock().timeIntervalSince(m.at) < Self.listingTTL { return m.value }
        guard let found = try? await client.members(chatId) else { return members[chatId]?.value ?? [] }
        members[chatId] = (clock(), found)
        for m in found { if let e = m.email { emails[m.userId] = .some(e) } }
        learnEmails(found)
        return found
    }

    /// A VIP picked by their Microsoft id gets their email once Teams says
    /// it.
    func learnEmails(_ found: [TeamsMember]) {
        let missing = Set(rules.rules.vips.filter { $0.email == nil }.compactMap(\.teamsId))
        let known = found.filter { missing.contains($0.userId) && $0.email != nil }
        guard !known.isEmpty else { return }
        rules.edit { r in for m in known { r.learnEmail(teamsId: m.userId, email: m.email) } }
    }

    /// Every channel of the teams you're in, cached for an hour.
    func channelList(_ client: TeamsClient) async throws -> [TeamsChannelRef] {
        if let t = teams, clock().timeIntervalSince(t.at) < Self.listingTTL { return t.value }
        var all: [TeamsChannelRef] = []
        for team in try await client.joinedTeams() {
            for c in try await client.channels(team: team.id) {
                all.append(TeamsChannelRef(teamId: team.id, channelId: c.id, team: team.name, channel: c.name))
            }
        }
        teams = (clock(), all)
        return all
    }

    /// The people in your chats, for the VIP picker: the 25 newest chats' members.
    func loadPeople() async {
        guard isSetUp else { return }
        do {
            let client = client()
            var found: [String: TeamsMember] = [:]
            for chat in try await client.chats(pages: 1).prefix(25) {
                for m in await membersOf(chat.id, client) where m.userId != settings.account?.userId { found[m.userId] = m }
            }
            people = found.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        } catch { take(error) }
    }

    /// Your teams' channels, for Channels and Muted.
    func loadChannels(refresh: Bool = false) async {
        guard isSetUp else { return }
        if refresh { teams = nil }
        do {
            let listing = try await channelList(client())
            nameChannels(listing)
            channelChoices = listing.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
        } catch { take(error) }
    }

    /// Sort the rest: what the rules didn't settle goes to Apple's on-device
    /// model with the switch on, raised to the rules' floor, never moving a
    /// priority you set.
    func sortTheRest(me: TeamsAccount) async {
        let ids = pendingSort
        pendingSort = []
        guard settings.sortTheRest else { return }
        let inputs = ids.compactMap { items[$0] }.filter { $0.hydrated && !TeamsItems.isSettled($0) && $0.doneAt == nil }
            .sorted { $0.id < $1.id }
            .map { ChatSortInput(id: $0.id, place: "\(TeamsWords.place($0.place)) (\($0.kind.word))", author: $0.author.name,
                                 isBot: $0.author.isApp, text: $0.text, context: $0.context.map { "@\($0.author.name): \($0.text)" },
                                 mentionsYou: $0.matched.contains("me")) }
        guard !inputs.isEmpty else { return }
        let verdicts: [String: ChatSortVerdict]
        do { verdicts = try await sorter.sort(inputs, me: me.name) } catch {
            log("Teams: not sorted: \(TeamsLog.words(error))")
            return
        }
        for (id, v) in verdicts {
            guard var item = items[id] else { continue }
            let t = ChatTriage(priority: v.priority, category: v.category, expectsReply: v.expectsReply, summary: v.summary,
                               why: v.why, by: .model, draft: v.draft)
            item.triage = ChatItems.withFloor(ChatItems.keepOverride(item.triage, t), item.floor)
            items[id] = item
        }
        save()
        recompute(notify: true)
    }
}
