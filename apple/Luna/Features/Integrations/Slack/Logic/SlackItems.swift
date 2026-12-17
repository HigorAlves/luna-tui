import Foundation

/// The Slack inbox's decisions on what the machine says, pure: where an item
/// sits (its split is the machine's), how a list is ordered, the reply
/// clocks, what the buddy says. Luna folds, rules and sorts nothing itself.
enum SlackItems {
    // MARK: - Where an item sits

    /// Where the machine puts it: needs a reply, waits on others, decide, for
    /// your information, snoozed or done.
    static func split(_ item: SlackItem) -> ChatSplit { item.machine.split }

    /// The study's "settled by your rules": decided by them, no reply needed
    /// (an app's post, a reaction).
    static func isSettled(_ item: SlackItem) -> Bool {
        guard let t = item.triage else { return false }
        return t.by == .rules && !t.expectsReply
    }

    /// When a reply is due, by the machine's clock, while the item still waits on you.
    static func due(_ item: SlackItem) -> Date? {
        let m = item.machine
        return m.split == .needsReply || m.split == .decide ? m.due : nil
    }

    static func isOverdue(_ item: SlackItem, now: Date) -> Bool {
        due(item).map { $0 < now } ?? false
    }

    /// Needs a reply and Decide: past their time first (the earliest due),
    /// then by priority (unsorted last), then the oldest. The rest newest first.
    static func sorted(_ items: [SlackItem], split: ChatSplit, now: Date) -> [SlackItem] {
        guard split == .needsReply || split == .decide else {
            return items.sorted { a, b in a.ts == b.ts ? a.id < b.id : SlackTs.isNewer(a.ts, than: b.ts) }
        }
        return items.sorted { a, b in
            let da = due(a), db = due(b)
            let oa = da.map { $0 < now } ?? false, ob = db.map { $0 < now } ?? false
            if oa != ob { return oa }
            if oa, let da, let db, da != db { return da < db }
            let ra = a.priority?.rank ?? 9, rb = b.priority?.rank ?? 9
            if ra != rb { return ra < rb }
            if a.ts != b.ts { return SlackTs.isNewer(b.ts, than: a.ts) }
            return a.id < b.id
        }
    }

    /// The inbox as the study draws it: its groups, each in its order.
    struct Sections: Equatable, Sendable {
        var needsReply: [SlackItem] = []
        var waitingOnOthers: [SlackItem] = []
        var decide: [SlackItem] = []
        /// For your information, the settled left out.
        var fyi: [SlackItem] = []
        /// Settled by the rules: app posts and reactions.
        var settled: [SlackItem] = []
        var snoozed: [SlackItem] = []
        var done: [SlackItem] = []
        /// Past their reply time.
        var overdue = 0

        /// Everything that isn't done, snoozed or settled.
        var open: Int { needsReply.count + waitingOnOthers.count + decide.count + fyi.count }

        /// The groups shown, in the study's order, each with its items.
        var groups: [(ChatSplit, [SlackItem])] {
            [(.needsReply, needsReply), (.decide, decide), (.waitingOnOthers, waitingOnOthers), (.fyi, fyi)].filter { !$0.1.isEmpty }
        }

        static func == (a: Sections, b: Sections) -> Bool {
            a.needsReply == b.needsReply && a.waitingOnOthers == b.waitingOnOthers && a.decide == b.decide && a.fyi == b.fyi
                && a.settled == b.settled && a.snoozed == b.snoozed && a.done == b.done && a.overdue == b.overdue
        }
    }

    static func sections(_ items: [SlackItem], now: Date) -> Sections {
        var s = Sections()
        var by: [ChatSplit: [SlackItem]] = [:]
        for item in items { by[split(item), default: []].append(item) }
        let sort = { (k: ChatSplit) in sorted(by[k] ?? [], split: k, now: now) }
        s.needsReply = sort(.needsReply)
        s.waitingOnOthers = sort(.waitingOnOthers)
        s.decide = sort(.decide)
        let fyi = sort(.fyi)
        s.fyi = fyi.filter { !isSettled($0) }
        s.settled = fyi.filter(isSettled)
        s.snoozed = (by[.snoozed] ?? []).sorted { ($0.snoozedUntil ?? .distantPast) < ($1.snoozedUntil ?? .distantPast) }
        s.done = (by[.done] ?? []).sorted { ($0.doneAt ?? $0.date) > ($1.doneAt ?? $1.date) }
        s.overdue = (s.needsReply + s.decide).filter { isOverdue($0, now: now) }.count
        return s
    }

    // MARK: - What the buddy says

    typealias Notice = ChatNotice

    /// What the last look saw of an item: where it sat, whether it was past
    /// its time, when it last came back. The next look says what changed.
    struct Seen: Equatable, Sendable {
        var split: ChatSplit
        var overdue: Bool
        var reopenedAt: Date?
    }

    static func seen(_ items: [SlackItem], now: Date) -> [String: Seen] {
        Dictionary(items.map { ($0.id, Seen(split: split($0), overdue: isOverdue($0, now: now), reopenedAt: $0.reopenedAt)) },
                   uniquingKeysWith: { a, _ in a })
    }

    /// What changed worth saying since the last look: a thread back after
    /// Done, an ask going past its reply time, a P0 or P1 entering Needs a
    /// reply or Decide. In quiet hours, P0 only. Most pressing first.
    static func notices(before: [String: Seen], after: [SlackItem], now: Date, settings: SlackSettings,
                        calendar: Calendar = .current) -> [Notice] {
        let quiet = settings.quietHours?.contains(now, calendar: calendar) ?? false
        var out: [Notice] = []
        for item in after {
            let was = before[item.id]
            let s = split(item)
            let p = item.priority
            let vip = item.machine.isVip
            if let r = item.reopenedAt, s != .done, s != .snoozed, was?.reopenedAt != r {
                out.append(Notice(itemId: item.id, kind: .reopened, priority: p, text: "Back from Done: " + line(item), vip: vip))
            } else if let was, isOverdue(item, now: now), !was.overdue {
                out.append(Notice(itemId: item.id, kind: .overdue, priority: p, text: "Past its reply time: " + line(item), vip: vip))
            } else if let p, p <= .p1, s == .needsReply || s == .decide, was.map({ $0.split != .needsReply && $0.split != .decide }) ?? true {
                out.append(Notice(itemId: item.id, kind: .urgent, priority: p, text: "\(p.label) in Slack: " + line(item), vip: vip))
            }
        }
        return out.filter { !quiet || $0.priority == .p0 }.sorted {
            ($0.priority?.rank ?? 9, -$0.kind.rawValue, $0.itemId) < ($1.priority?.rank ?? 9, -$1.kind.rawValue, $1.itemId)
        }
    }

    /// "#incidents @Mika Kato: beta.14 crashes on wake".
    static func line(_ item: SlackItem, summaryMax: Int = 90) -> String {
        let summary = item.triage?.summary.isEmpty == false ? item.triage!.summary : ChatItems.firstLine(item.text, max: summaryMax)
        return "\(SlackWords.place(item.channel)) @\(item.author.name): \(summary)"
    }

    // MARK: - Quoting

    /// A ticket's first title: the summary, else the message's first line.
    static func ticketTitle(_ item: SlackItem) -> String {
        let summary = item.triage?.summary ?? ""
        return ChatItems.firstLine(summary.isEmpty ? item.text : summary)
    }

    /// The thread as words for a session's agent: where it came from and its link, the context, then the message, quoted.
    static func quoted(_ item: SlackItem) -> String {
        let place = item.channel.isDirect ? "DM with @\(item.channel.name)" : "#\(item.channel.name)"
        func quote(_ name: String, _ text: String) -> String { "> @\(name): " + text.replacingOccurrences(of: "\n", with: "\n> ") }
        var lines = ["From Slack: @\(item.author.name) in \(place)" + (item.permalink.isEmpty ? "" : " · \(item.permalink)"), ""]
        let context = item.context.map { quote($0.author.name, $0.text) }
        if !context.isEmpty { lines += context + [">"] }
        lines.append(quote(item.author.name, item.text))
        return lines.joined(separator: "\n")
    }
}

/// What Slack's surfaces say, pure: the reply clocks, the rows' meta, the headline.
enum SlackWords {
    /// The row's clock: "12 m over", "in 41 m"; nil without one.
    static func dueRow(_ item: SlackItem, now: Date) -> String? {
        guard let due = SlackItems.due(item) else { return nil }
        return due < now ? "\(ChatWords.span(now.timeIntervalSince(due))) over" : "in \(ChatWords.span(due.timeIntervalSince(now)))"
    }

    /// What the row's right side says: its clock, or "no reply needed".
    static func trailing(_ item: SlackItem, now: Date) -> String? {
        if let clock = dueRow(item, now: now) { return clock }
        if SlackItems.isSettled(item) { return "no reply needed" }
        return nil
    }

    /// "#incidents", "DM", "group DM".
    static func place(_ c: SlackChannel) -> String {
        switch c.kind {
        case .dm: "DM"
        case .mpim: "group DM"
        case .channel, .group: "#\(c.name)"
        }
    }

    /// The row's meta: "#incidents · thread · 3 mentions", "DM", "thread
    /// you're in", "app post · settled by rule".
    static func meta(_ item: SlackItem) -> String {
        if SlackItems.isSettled(item) {
            return item.kind == .reaction ? "\(place(item.channel)) · reaction" : "app post · settled by rule"
        }
        if SlackItems.split(item) == .waitingOnOthers && !item.channel.isDirect { return "thread you're in" }
        var parts = [place(item.channel)]
        if item.threadTs != nil || item.replies > 0 { parts.append("thread") }
        if item.count > 1 { parts.append(item.matched.contains("me") ? "\(item.count) mentions" : "\(item.count) messages") }
        return parts.joined(separator: " · ")
    }

    /// The pane's "Why P0: the word "crashes" is on your always-P0 list · Mika is a VIP".
    static func why(_ item: SlackItem) -> String? {
        guard let t = item.triage, !t.why.isEmpty else { return nil }
        return "Why \(t.priority.label): \(t.why)"
    }

    /// "quiet hours from 20:00", "quiet hours until 08:00"; nil without any.
    static func quiet(_ settings: SlackSettings, now: Date, calendar: Calendar = .current) -> String? {
        guard let q = settings.quietHours, q.start != q.end else { return nil }
        return q.contains(now, calendar: calendar) ? "quiet hours until \(ChatQuietHours.clock(q.end))"
                                                  : "quiet hours from \(ChatQuietHours.clock(q.start))"
    }

    /// The Inbox's header: "4 open · 2 past their reply time · quiet hours from 20:00".
    static func headline(_ s: SlackItems.Sections, settings: SlackSettings, now: Date, calendar: Calendar = .current) -> String {
        var parts = [s.open == 0 ? "Nothing open" : "\(s.open) open"]
        if s.overdue > 0 { parts.append("\(s.overdue) past \(s.overdue == 1 ? "its" : "their") reply time") }
        if let q = quiet(settings, now: now, calendar: calendar) { parts.append(q) }
        return parts.joined(separator: " · ")
    }
}
