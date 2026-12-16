import Foundation

/// Your status in Teams (`/me/presence`'s `availability`), for quiet.
struct TeamsPresence: Equatable, Sendable {
    var availability: String

    /// Busy, in a call or meeting, presenting, focusing, Do not disturb:
    /// only P1 and up are said while it lasts.
    var isBusy: Bool {
        ["Busy", "BusyIdle", "DoNotDisturb", "InACall", "InAMeeting", "Presenting", "Focusing"].contains(availability)
    }

    /// After "you're": "Busy", "on Do not disturb", "in a meeting".
    var phrase: String {
        switch availability {
        case "DoNotDisturb": "on Do not disturb"
        case "InACall": "in a call"
        case "InAMeeting": "in a meeting"
        case "Presenting": "presenting"
        case "Focusing": "focusing"
        default: words
        }
    }

    /// "Busy", "Do not disturb", "Available".
    var words: String {
        switch availability {
        case "Available", "AvailableIdle": "Available"
        case "Away": "Away"
        case "BeRightBack": "Be right back"
        case "Busy", "BusyIdle": "Busy"
        case "DoNotDisturb": "Do not disturb"
        case "InACall": "In a call"
        case "InAMeeting": "In a meeting"
        case "Presenting": "Presenting"
        case "Focusing": "Focusing"
        case "Offline": "Offline"
        default: "Unknown"
        }
    }
}

/// The Teams inbox's rules, pure, as Slack's (`SlackItems`) with Teams'
/// differences: a chat is one row and a channel post with its replies is
/// one row (several mentions fold in; a new reply after Done brings it
/// back); Teams' own Urgent and Important come before your rules; quiet is
/// quiet hours and your Busy or Do not disturb in Teams.
enum TeamsItems {
    /// An FYI nobody touched for this long is done.
    static let fyiDoneAfter: TimeInterval = ChatItems.fyiDoneAfter
    /// Done items stay this long, then go.
    static let keepDone: TimeInterval = ChatItems.keepDone
    /// The first read of a chat or channel looks back this far.
    static let firstLookback: TimeInterval = 86_400

    static func chatId(_ chat: String) -> String { "chat:\(chat)" }
    static func postId(team: String, channel: String, root: String) -> String { "post:\(team):\(channel):\(root)" }
    static func reactionId(chat: String, message: String) -> String { "reaction:\(chat):\(message)" }

    // MARK: - Folding

    /// A message the read found for you, before it is folded in.
    struct Incoming: Equatable, Sendable {
        var id: String
        var kind: TeamsItemKind
        var place: TeamsPlace
        var author: TeamsAuthor
        var text: String
        var messageId: String
        var at: Date
        var rootId: String? = nil
        var rootAuthor: String? = nil
        var context: [TeamsMessageView] = []
        var webUrl = ""
        var matched: [String]
        var flag: TeamsFlag? = nil
        var replies = 0
    }

    struct Folded: Equatable, Sendable {
        var item: TeamsItem
        var retriage: Bool
    }

    /// A new item; or one more message in the chat's or post's item (count
    /// up, the latest words win, the reasons and flags merged), which brings
    /// a Done item back. A message already folded only fills in the words
    /// of an item known from its record.
    static func fold(_ existing: TeamsItem?, _ m: Incoming, now: Date) -> Folded {
        guard var item = existing else {
            return Folded(item: TeamsItem(id: m.id, kind: m.kind, place: m.place, author: m.author, text: m.text, messageId: m.messageId,
                                          at: m.at, rootId: m.rootId, rootAuthor: m.rootAuthor, count: 1, replies: m.replies,
                                          matched: m.matched, flag: m.flag, context: m.context, webUrl: m.webUrl, arrivedAt: now),
                          retriage: true)
        }
        item.matched = union(item.matched, m.matched)
        guard m.at > item.at, m.messageId != item.messageId else {
            guard !item.hydrated, m.messageId == item.messageId else { return Folded(item: item, retriage: false) }
            hydrate(&item, from: m)
            return Folded(item: item, retriage: true)
        }
        hydrate(&item, from: m)
        item.messageId = m.messageId
        item.at = m.at
        item.flag = min(item.flag, m.flag)
        item.replies = max(item.replies, m.replies)
        item.count += 1
        item.youReplied = false
        item.youAsked = false
        if item.doneAt != nil {
            item.doneAt = nil
            item.reopenedAt = now
            item.snoozedUntil = nil
        }
        return Folded(item: item, retriage: true)
    }

    private static func min(_ a: TeamsFlag?, _ b: TeamsFlag?) -> TeamsFlag? {
        guard let a else { return b }
        guard let b else { return a }
        return Swift.min(a, b)
    }

    private static func hydrate(_ item: inout TeamsItem, from m: Incoming) {
        item.text = m.text
        item.author = m.author
        item.place = m.place
        if item.rootId == nil { item.rootId = m.rootId }
        if m.rootAuthor != nil { item.rootAuthor = m.rootAuthor }
        if !m.webUrl.isEmpty { item.webUrl = m.webUrl }
        if !m.context.isEmpty || item.hydrated { item.context = m.context }
        if let f = m.flag { item.flag = min(item.flag, f) }
        item.hydrated = true
    }

    /// The chat or post moved without a new ask: your message marks it
    /// answered ("you replied", "you asked"); someone else's after yours
    /// clears that, and brings a Done item back.
    struct Movement: Equatable, Sendable {
        var replies: Int
        var latestIsYours: Bool
        var latestAt: Date? = nil
        /// Your latest ended in a question.
        var asked = false
    }

    static func touch(_ item: TeamsItem, _ m: Movement, now: Date) -> Folded {
        var next = item
        let moved = m.replies != item.replies || m.latestIsYours != item.youReplied || (m.latestIsYours && m.asked != item.youAsked)
        guard moved else { return Folded(item: next, retriage: false) }
        next.replies = m.replies
        next.youReplied = m.latestIsYours
        next.youAsked = m.latestIsYours && m.asked
        if m.latestIsYours, let at = m.latestAt, next.repliedAt.map({ $0 < at }) ?? true { next.repliedAt = at }
        if item.doneAt != nil && !m.latestIsYours && m.replies > item.replies {
            next.doneAt = nil
            next.reopenedAt = now
            next.snoozedUntil = nil
        }
        return Folded(item: next, retriage: !m.latestIsYours)
    }

    private static func union(_ a: [String], _ b: [String]) -> [String] {
        var seen = Set<String>()
        return (a + b).filter { seen.insert($0).inserted }
    }

    // MARK: - Where an item sits (Slack's splits, one Done)

    static func split(_ item: TeamsItem, now: Date) -> ChatSplit {
        if item.doneAt != nil { return .done }
        if let until = item.snoozedUntil, until > now { return .snoozed }
        if item.triage?.expectsReply == true && !item.youReplied { return .needsReply }
        if item.youReplied { return .waitingOnOthers }
        if let c = item.triage?.category, c == .blocker || c == .decision { return .decide }
        if now.timeIntervalSince(item.at) >= fyiDoneAfter { return .done }
        return .fyi
    }

    /// The study's "settled by your rules": bots, connectors, muted channels, reactions.
    static func isSettled(_ item: TeamsItem) -> Bool {
        guard let t = item.triage else { return false }
        return t.by == .rules && !t.expectsReply
    }

    /// When a reply is due: the latest message plus the priority's clock. Computed when shown.
    static func due(_ item: TeamsItem, now: Date, settings: TeamsSettings) -> Date? {
        guard let t = item.triage, t.expectsReply, !item.youReplied, item.doneAt == nil else { return nil }
        if let until = item.snoozedUntil, until > now { return nil }
        guard let seconds = settings.replySeconds(t.priority) else { return nil }
        return item.at.addingTimeInterval(seconds)
    }

    static func isOverdue(_ item: TeamsItem, now: Date, settings: TeamsSettings) -> Bool {
        due(item, now: now, settings: settings).map { $0 < now } ?? false
    }

    /// Needs a reply and Decide: past their time first, then by priority, then
    /// the oldest. The rest newest first.
    static func sorted(_ items: [TeamsItem], split: ChatSplit, now: Date, settings: TeamsSettings) -> [TeamsItem] {
        guard split == .needsReply || split == .decide else {
            return items.sorted { a, b in a.at == b.at ? a.id < b.id : a.at > b.at }
        }
        return items.sorted { a, b in
            let da = due(a, now: now, settings: settings), db = due(b, now: now, settings: settings)
            let oa = da.map { $0 < now } ?? false, ob = db.map { $0 < now } ?? false
            if oa != ob { return oa }
            if oa, let da, let db, da != db { return da < db }
            let ra = a.priority?.rank ?? 9, rb = b.priority?.rank ?? 9
            if ra != rb { return ra < rb }
            if a.at != b.at { return a.at < b.at }
            return a.id < b.id
        }
    }

    /// The tab as the study draws it, for one chip (All · Chats · Channels · Meetings).
    struct Sections: Equatable, Sendable {
        var needsReply: [TeamsItem] = []
        var waitingOnOthers: [TeamsItem] = []
        var decide: [TeamsItem] = []
        var fyi: [TeamsItem] = []
        /// Settled by your rules: bots, connectors, muted channels, reactions.
        var settled: [TeamsItem] = []
        var snoozed: [TeamsItem] = []
        var done: [TeamsItem] = []
        var overdue = 0
        /// Open and marked Urgent in Teams.
        var urgent = 0
        /// Open items under each chip: "Chats 2 · Channels 1 · Meetings 1".
        var counts: [TeamsFilter: Int] = [:]

        var open: Int { needsReply.count + waitingOnOthers.count + decide.count + fyi.count }

        var groups: [(ChatSplit, [TeamsItem])] {
            [(.needsReply, needsReply), (.decide, decide), (.waitingOnOthers, waitingOnOthers), (.fyi, fyi)].filter { !$0.1.isEmpty }
        }

        static func == (a: Sections, b: Sections) -> Bool {
            a.needsReply == b.needsReply && a.waitingOnOthers == b.waitingOnOthers && a.decide == b.decide && a.fyi == b.fyi
                && a.settled == b.settled && a.snoozed == b.snoozed && a.done == b.done && a.overdue == b.overdue
                && a.urgent == b.urgent && a.counts == b.counts
        }
    }

    static func sections(_ items: [TeamsItem], filter: TeamsFilter = .all, now: Date, settings: TeamsSettings) -> Sections {
        var s = Sections()
        let open = items.filter { i in
            let sp = split(i, now: now)
            return sp != .done && sp != .snoozed && !isSettled(i)
        }
        for f in TeamsFilter.allCases { s.counts[f] = open.filter(f.admits).count }
        var by: [ChatSplit: [TeamsItem]] = [:]
        for item in items where filter.admits(item) { by[split(item, now: now), default: []].append(item) }
        let sort = { (k: ChatSplit) in sorted(by[k] ?? [], split: k, now: now, settings: settings) }
        s.needsReply = sort(.needsReply)
        s.waitingOnOthers = sort(.waitingOnOthers)
        s.decide = sort(.decide)
        let fyi = sort(.fyi)
        s.fyi = fyi.filter { !isSettled($0) }
        s.settled = fyi.filter(isSettled)
        s.snoozed = (by[.snoozed] ?? []).sorted { ($0.snoozedUntil ?? .distantPast) < ($1.snoozedUntil ?? .distantPast) }
        s.done = (by[.done] ?? []).sorted { ($0.doneAt ?? $0.at) > ($1.doneAt ?? $1.at) }
        s.overdue = (s.needsReply + s.decide).filter { isOverdue($0, now: now, settings: settings) }.count
        s.urgent = (s.needsReply + s.decide + s.waitingOnOthers + s.fyi).filter { $0.flag == .urgent }.count
        return s
    }

    // MARK: - Your rules

    /// What the rules see of one message.
    struct RuleInput: Equatable, Sendable {
        var author: TeamsAuthor
        var text: String
        var place: TeamsPlace
        var kind: TeamsItemKind
        /// You, or a tag (in a channel you watch).
        var mentionsMe: Bool
        var tag: String? = nil
        var flag: TeamsFlag? = nil
        var isOwn: Bool
        var muted = false
    }

    enum Verdict: Equatable, Sendable {
        case drop
        case keep(floor: ChatPriority?, triage: ChatTriage?, reasons: [String])
    }

    static func isVip(_ author: TeamsAuthor, rules: ChatRules) -> Bool {
        rules.vips.contains { $0.matches(teamsId: author.id, email: author.email) }
    }

    /// Teams' own flag first (switchable), then the always-P0 words and your
    /// VIPs; a reaction, a muted channel and an app's post settled; a chat
    /// from a person, a mention of you (or a tag) or a flagged message
    /// expects a reply (P2 or its floor). The rest is unsorted, for the
    /// model or for no one.
    static func rules(_ m: RuleInput, settings: TeamsSettings) -> Verdict {
        if m.isOwn { return .drop }
        var floor: ChatPriority?
        var reasons: [String] = []
        if settings.useFlags, let flag = m.flag, !m.author.isApp || m.mentionsMe {
            floor = flag.floor
            reasons.append("\(m.author.firstName) marked it \(flag == .urgent ? "Urgent" : "Important") in Teams")
        }
        if let word = ChatItems.p0Word(in: m.text, words: settings.rules.alwaysP0) {
            floor = .p0
            reasons.append("\"\(word)\" is on your always-P0 list")
        }
        if isVip(m.author, rules: settings.rules) {
            floor = ChatPriority.higher(floor, .p1)
            reasons.append("\(m.author.firstName) is a VIP")
        }
        let summary = ChatItems.firstLine(m.text)
        func settled(_ category: ChatCategory, _ why: String) -> Verdict {
            .keep(floor: floor, triage: ChatTriage(priority: floor ?? .p3, category: category, expectsReply: false, summary: summary,
                                                   why: (reasons + [why]).joined(separator: " · "), by: .rules), reasons: reasons)
        }
        if m.kind == .reaction { return settled(.social, "a reaction on your message") }
        if m.muted { return settled(.fyi, "a muted channel") }
        if m.author.isApp && settings.muteApps && !m.mentionsMe { return settled(.automated, "posted by an app") }
        let flagged = settings.useFlags && m.flag != nil
        let asks = !m.author.isApp && (m.place.kind == .oneOnOne || m.mentionsMe || flagged)
        guard asks else { return .keep(floor: floor, triage: nil, reasons: reasons) }
        let because = m.place.kind == .oneOnOne ? "a chat from \(m.author.firstName)"
            : m.tag.map { "\(m.author.firstName) mentioned @\($0)" } ?? "\(m.author.firstName) mentioned you"
        return .keep(floor: floor, triage: ChatTriage(priority: floor ?? .p2, category: .question, expectsReply: true, summary: summary,
                                                      why: (reasons.isEmpty ? [because] : reasons).joined(separator: " · "), by: .rules),
                     reasons: reasons)
    }

    /// The keys a message trips: you (`me`), a tag (`tag:<name>`), a
    /// broadcast in a watched channel (`broadcast:channel`, `broadcast:team`).
    static func matches(_ mentions: [TeamsMention], me: String, watched: Bool, settings: TeamsSettings) -> [String] {
        var keys: [String] = []
        if settings.mentions {
            if mentions.contains(where: { $0.userId == me }) { keys.append("me") }
            // A tag's members need an admin's TeamworkTag.Read: a tag counts where you watch.
            if watched, let tag = mentions.first(where: { $0.tag != nil })?.tag { keys.append("tag:\(tag)") }
        }
        if watched, settings.broadcasts {
            for kind in ["channel", "team"] where mentions.contains(where: { $0.conversation == kind }) { keys.append("broadcast:\(kind)") }
        }
        return keys
    }

    // MARK: - What the buddy says

    struct Seen: Equatable, Sendable {
        var split: ChatSplit
        var overdue: Bool
        var reopenedAt: Date?
    }

    static func seen(_ items: [TeamsItem], now: Date, settings: TeamsSettings) -> [String: Seen] {
        Dictionary(items.map { ($0.id, Seen(split: split($0, now: now), overdue: isOverdue($0, now: now, settings: settings),
                                           reopenedAt: $0.reopenedAt)) }, uniquingKeysWith: { a, _ in a })
    }

    /// The highest notice said now: quiet hours P0 only; Busy or Do not
    /// disturb in Teams (with the switch on) P1 and up; else everything.
    static func threshold(now: Date, settings: TeamsSettings, presence: TeamsPresence?, calendar: Calendar = .current) -> ChatPriority? {
        if settings.quietHours?.contains(now, calendar: calendar) == true { return .p0 }
        if settings.quietWithPresence, presence?.isBusy == true { return .p1 }
        return nil
    }

    /// What changed worth saying: a chat or post back after Done, an ask past
    /// its reply time, a P0 or P1 needing you. Quiet holds the rest.
    static func notices(before: [String: Seen], after: [TeamsItem], now: Date, settings: TeamsSettings, presence: TeamsPresence?,
                        calendar: Calendar = .current) -> [ChatNotice] {
        let limit = threshold(now: now, settings: settings, presence: presence, calendar: calendar)
        var out: [ChatNotice] = []
        for item in after where item.hydrated {
            let was = before[item.id]
            let s = split(item, now: now)
            let p = item.priority
            let vip = isVip(item.author, rules: settings.rules)
            if let r = item.reopenedAt, s != .done, s != .snoozed, was?.reopenedAt != r {
                out.append(.init(itemId: item.id, kind: .reopened, priority: p, text: "Back from Done: " + line(item), vip: vip))
            } else if let was, isOverdue(item, now: now, settings: settings), !was.overdue {
                out.append(.init(itemId: item.id, kind: .overdue, priority: p, text: "Past its reply time: " + line(item), vip: vip))
            } else if let p, p <= .p1, s == .needsReply || s == .decide, was.map({ $0.split != .needsReply && $0.split != .decide }) ?? true {
                out.append(.init(itemId: item.id, kind: .urgent, priority: p, text: "\(p.label) in Teams: " + line(item), vip: vip))
            }
        }
        return out.filter { n in limit.map { l in (n.priority?.rank ?? 9) <= l.rank } ?? true }.sorted {
            ($0.priority?.rank ?? 9, -$0.kind.rawValue, $0.itemId) < ($1.priority?.rank ?? 9, -$1.kind.rawValue, $1.itemId)
        }
    }

    /// "Platform › incidents @Rafa Souza: wake crash is in the beta.14 crash reports too".
    static func line(_ item: TeamsItem, summaryMax: Int = 90) -> String {
        let summary = item.triage?.summary.isEmpty == false ? item.triage!.summary : ChatItems.firstLine(item.text, max: summaryMax)
        return "\(TeamsWords.place(item.place)) @\(item.author.name): \(summary)"
    }

    // MARK: - Make a ticket

    /// The ticket Make a ticket proposes: the summary or the first line as
    /// the title; where it came from, linked, and the post or chat quoted.
    static func ticketDraft(_ item: TeamsItem, projects: [BoardProject] = []) -> TeamsTicketDraft {
        let summary = item.triage?.summary ?? ""
        let title = summary.isEmpty ? ChatItems.firstLine(item.text) : ChatItems.firstLine(summary)
        let place = TeamsWords.place(item.place)
        func quote(_ name: String, _ text: String) -> String { "> @\(name): " + text.replacingOccurrences(of: "\n", with: "\n> ") }
        var lines = ["From Teams: @\(item.author.name) in \(place)" + (item.webUrl.isEmpty ? "" : " · \(item.webUrl)"), ""]
        let context = item.context.map { quote($0.author.name, $0.text) }
        if !context.isEmpty { lines += context + [">"] }
        lines.append(quote(item.author.name, item.text))
        let project = item.place.kind == .oneOnOne ? nil : ChatItems.project(for: item.place.name, in: projects)
        return TeamsTicketDraft(itemId: item.id, title: title, description: lines.joined(separator: "\n"), webUrl: item.webUrl,
                                place: place, projectId: project)
    }
}

/// What Teams' surfaces say, pure: the rows' meta and clocks, the tab's
/// headline, the Settings card, the sidebar's line.
enum TeamsWords {
    static func span(_ seconds: TimeInterval) -> String { ChatWords.span(seconds) }

    /// "40 s ago" under a minute, else "3 m ago", "2 h ago".
    static func ago(_ seconds: TimeInterval) -> String {
        seconds < 60 ? "\(max(0, Int(seconds))) s ago" : "\(span(seconds)) ago"
    }

    /// "Platform › incidents", "Release sync", "Tomás Lima".
    static func place(_ p: TeamsPlace) -> String { p.name.isEmpty ? (p.kind == .channel ? "a channel" : "a chat") : p.name }

    /// The row's meta, as the study writes it: "Release sync · group chat ·
    /// 5 people", "Platform › incidents · post · 4 replies", "Platform ›
    /// releases · @Mobile team", "connector post · settled by rule".
    static func meta(_ item: TeamsItem, now: Date) -> String {
        if TeamsItems.isSettled(item) {
            if item.kind == .reaction { return "\(place(item.place)) · reaction" }
            if item.triage?.category == .automated { return item.place.kind == .channel ? "connector post · settled by rule" : "app message · settled by rule" }
            return "\(place(item.place)) · muted"
        }
        switch item.kind {
        case .chat:
            return "chat"
        case .groupChat:
            return [place(item.place), "group chat", item.place.members > 0 ? "\(item.place.members) people" : nil]
                .compactMap { $0 }.joined(separator: " · ")
        case .meetingChat:
            return "\(place(item.place)) · meeting chat"
        case .reaction:
            return "\(place(item.place)) · reaction"
        case .channelPost:
            if let tag = item.matched.first(where: { $0.hasPrefix("tag:") }) { return "\(place(item.place)) · @\(tag.dropFirst(4))" }
            if item.matched.contains("me") && !item.matched.contains("watch") { return "\(place(item.place)) · @mention" }
            var parts = [place(item.place), "post"]
            if item.replies > 0 { parts.append(item.replies == 1 ? "1 reply" : "\(item.replies) replies") }
            return parts.joined(separator: " · ")
        }
    }

    /// The pane's head: "channel post · 4 replies", "group chat · 5 people".
    static func kindLine(_ item: TeamsItem) -> String {
        switch item.kind {
        case .channelPost: "channel post" + (item.replies > 0 ? " · \(item.replies == 1 ? "1 reply" : "\(item.replies) replies")" : "")
        case .groupChat: "group chat" + (item.place.members > 0 ? " · \(item.place.members) people" : "")
        case .meetingChat: "meeting chat"
        case .chat: "chat"
        case .reaction: "reaction"
        }
    }

    /// The row's clock: "3 m over", "in 48 m".
    static func dueRow(_ item: TeamsItem, now: Date, settings: TeamsSettings) -> String? {
        guard let due = TeamsItems.due(item, now: now, settings: settings) else { return nil }
        return due < now ? "\(span(now.timeIntervalSince(due))) over" : "in \(span(due.timeIntervalSince(now)))"
    }

    /// The row's right side: its clock, "you asked 1 h ago", "you replied 2 h ago", "no reply needed".
    static func trailing(_ item: TeamsItem, now: Date, settings: TeamsSettings) -> String? {
        if let clock = dueRow(item, now: now, settings: settings) { return clock }
        if item.youReplied, let at = item.repliedAt { return "you \(item.youAsked ? "asked" : "replied") \(span(now.timeIntervalSince(at))) ago" }
        if TeamsItems.isSettled(item) { return "no reply needed" }
        return nil
    }

    /// "Why P0: Rafa marked it Urgent in Teams · "crash" is on your always-P0 list".
    static func why(_ item: TeamsItem) -> String? {
        guard let t = item.triage, !t.why.isEmpty else { return nil }
        return "Why \(t.priority.label): \(t.why)"
    }

    /// Where a reply goes: "Goes under Tomás's post, not as a new one".
    static func replyPlace(_ item: TeamsItem) -> String {
        guard item.kind == .channelPost else { return "Goes in the chat" }
        let who = item.rootAuthor.map { $0.split(separator: " ").first.map(String.init) ?? $0 }
        return "Goes under \(who.map { "\($0)'s" } ?? "the") post, not as a new one"
    }

    /// The reply box's placeholder: "Reply to the post as you…", "Reply in Teams as you…".
    static func replyPrompt(_ item: TeamsItem) -> String {
        item.kind == .channelPost ? "Reply to the post as you…" : "Reply in Teams as you…"
    }

    /// The quiet phrase: "quiet hours until 08:00", "you're Busy in Teams, so P1 and up".
    static func quiet(_ settings: TeamsSettings, presence: TeamsPresence?, now: Date, calendar: Calendar = .current) -> String? {
        if let q = settings.quietHours, q.start != q.end, q.contains(now, calendar: calendar) {
            return "quiet hours until \(ChatQuietHours.clock(q.end))"
        }
        if settings.quietWithPresence, let p = presence, p.isBusy { return "you're \(p.phrase) in Teams, so P1 and up" }
        return nil
    }

    /// The tab's header: "4 open · 1 marked Urgent · you're Busy in Teams, so P1 and up".
    static func headline(_ s: TeamsItems.Sections, settings: TeamsSettings, presence: TeamsPresence?, now: Date,
                         calendar: Calendar = .current) -> String {
        var parts = [s.open == 0 ? "Nothing open" : "\(s.open) open"]
        if s.urgent > 0 { parts.append("\(s.urgent) marked Urgent") }
        if s.overdue > 0 { parts.append("\(s.overdue) past \(s.overdue == 1 ? "its" : "their") reply time") }
        if let q = quiet(settings, presence: presence, now: now, calendar: calendar) { parts.append(q) }
        return parts.joined(separator: " · ")
    }

    /// Settings' "Open in the Inbox": "4 · 1 urgent".
    static func openLine(_ s: TeamsItems.Sections) -> String {
        s.urgent > 0 ? "\(s.open) · \(s.urgent) urgent" : "\(s.open)"
    }

    /// Settings' "Last read": "40 s ago · 3 new", "Not yet".
    static func lastRead(_ at: Date?, new: Int, now: Date) -> String {
        guard let at else { return "Not yet" }
        return ago(now.timeIntervalSince(at)) + (new > 0 ? " · \(new) new" : "")
    }

    /// Settings' "Your status in Teams": "Busy · P1 and up", "Available".
    static func status(_ presence: TeamsPresence?, settings: TeamsSettings) -> String {
        guard let p = presence else { return settings.has(.presence) ? "Not read yet" : "Not shared" }
        return settings.quietWithPresence && p.isBusy ? "\(p.words) · P1 and up" : p.words
    }

    /// Settings' "Channels": "Waiting on admin", "3 followed", "None followed".
    static func channels(_ settings: TeamsSettings) -> String {
        if settings.grant(.channelRead) == .waiting { return "Waiting on admin" }
        return settings.channels.isEmpty ? "None followed" : "\(settings.channels.count) followed"
    }

    /// Settings' note under Watch: how soon each thing is found. Followed
    /// channels every read; @mentions elsewhere within the sweep's round
    /// (`TeamsInbox.sweepMinutes`, from the channels you're in when known);
    /// reactions only when their chat has a new message, as Luna reads a
    /// chat again only once its newest message moved.
    static func watchNote(_ settings: TeamsSettings, channelCount: Int) -> String {
        var parts = ["Channels you follow are read at every read."]
        if settings.mentions {
            let others = max(0, channelCount - settings.channels.count)
            let minutes = others == 0 ? Int(TeamsInbox.sweepCycle / 60) : TeamsInbox.sweepMinutes(others: others, interval: settings.interval)
            parts.append("@mentions of you in the others are found within about \(minutes) min.")
        }
        if settings.chats { parts.append("Reactions to your messages show when that chat next has a message.") }
        return parts.joined(separator: " ")
    }

    /// The window's sidebar: "Teams read 40 s ago · Acme".
    static func sidebar(lastRead: Date?, account: TeamsAccount?, now: Date) -> String {
        let when = lastRead.map { "read \(ago(now.timeIntervalSince($0)))" } ?? "not read yet"
        return "Teams \(when)" + (account.map { $0.tenantName.isEmpty ? "" : " · \($0.tenantName)" } ?? "")
    }

    /// The admin request "Copy the request" puts on the clipboard: Luna, the
    /// one permission, why, and where an admin grants it.
    static func adminRequest(_ settings: TeamsSettings) -> String {
        let org = settings.account?.tenantName.isEmpty == false ? settings.account!.tenantName : "our organization"
        let who = settings.account.map { " (\($0.email))" } ?? ""
        return """
        Hi, could you approve one Microsoft Graph permission for Luna, a Mac app I use\(who)?

        Permission: ChannelMessage.Read.All (delegated, read as me)
        App: Luna, client ID \(settings.effectiveClientId.isEmpty ? "(the one I registered)" : settings.effectiveClientId)
        Why: to read the posts in the Teams channels I follow, so they show in Luna's inbox. Luna reads only what I can already read, keeps no message text, and sends nothing without my click.

        Where: Microsoft Entra admin center → Enterprise applications → Luna → Permissions → Grant admin consent for \(org).
        """
    }
}
