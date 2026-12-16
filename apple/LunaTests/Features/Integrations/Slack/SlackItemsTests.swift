import Testing
import Foundation
@testable import Luna
import LunaCore
import LunaDesign
@testable import BuddyEngine

/// What Luna decides of the items the machine sorted: where a row sits (the machine's split), its clock, the order,
/// what the buddy says changed, the words. Items are machine-shaped: each carries the machine's split and due.
struct SlackItemsTests {
    static let t0: Double = 1_800_000_000
    static let now = Date(timeIntervalSince1970: t0 + 3_600)
    static let incidents = SlackChannel(id: "C1", name: "incidents", kind: .channel)
    static let dm = SlackChannel(id: "D1", name: "João Rocha", kind: .dm)
    static let mika = SlackAuthor(id: "UMIKA", name: "Mika Kato", isBot: false)
    static let github = SlackAuthor(id: "B1", name: "GitHub", isBot: true)
    static let settings = SlackSettings()

    static var utc: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    static func ts(_ offset: Double) -> String { String(format: "%.6f", t0 + offset) }

    /// A thing that needs a reply, due `due` seconds after t0 unless it is another split.
    static func item(_ id: String = "T1:C1:1", offset: Double = 0, priority: ChatPriority? = .p2, split: ChatSplit = .needsReply,
                     due: Double? = nil, by: ChatTriageSource = .rules, expectsReply: Bool = true, vip: Bool = false) -> SlackItem {
        var i = SlackItem(id: id, kind: .mention, channel: incidents, author: mika, text: "@higor look", ts: ts(offset),
                          arrivedAt: Date(timeIntervalSince1970: t0 + offset))
        if let priority { i.triage = ChatTriage(priority: priority, category: .question, expectsReply: expectsReply, summary: "look", why: "", by: by) }
        i.machine.split = split
        i.machine.due = due.map { Date(timeIntervalSince1970: t0 + $0) }
        i.machine.isVip = vip
        return i
    }

    // MARK: - Split, clock and order

    @Test func theSplitAndTheClockAreTheMachinesAndOnlyWhileItWaitsOnYou() {
        #expect(SlackItems.split(Self.item(split: .decide)) == .decide)
        #expect(SlackItems.due(Self.item(due: 100)) == Date(timeIntervalSince1970: Self.t0 + 100))
        #expect(SlackItems.due(Self.item(split: .decide, due: 100)) != nil)
        for other in [ChatSplit.waitingOnOthers, .fyi, .snoozed, .done] {
            #expect(SlackItems.due(Self.item(split: other, due: 100)) == nil, "\(other)")
        }
        #expect(SlackItems.isOverdue(Self.item(due: 3_599), now: Self.now))
        #expect(!SlackItems.isOverdue(Self.item(due: 3_601), now: Self.now))
        #expect(!SlackItems.isOverdue(Self.item(due: nil), now: Self.now), "no clock, never overdue")
        #expect(!SlackItems.isOverdue(Self.item(split: .done, due: 10), now: Self.now))
    }

    @Test func settledIsTheRulesDecisionThatNoReplyIsNeeded() {
        #expect(SlackItems.isSettled(Self.item(priority: .p3, split: .fyi, expectsReply: false)))
        #expect(!SlackItems.isSettled(Self.item(priority: .p3, split: .fyi, by: .model, expectsReply: false)), "a model's word is not a rule")
        #expect(!SlackItems.isSettled(Self.item(priority: .p3, split: .fyi, expectsReply: true)))
        #expect(!SlackItems.isSettled(Self.item(priority: nil)), "unsorted")
    }

    @Test func needsAReplyPutsWhatIsOverdueFirstThenPriorityThenTheOldest() {
        let notYet = Self.item("a", offset: 0, priority: .p2, due: 3_600)
        let overdueP1 = Self.item("b", offset: -3_000, priority: .p1, due: -1_200)
        let overdueLater = Self.item("c", offset: 2_000, priority: .p0, due: 2_600)
        let p0 = Self.item("d", offset: 3_500, priority: .p0, due: 4_100)
        let older = Self.item("e", offset: 3_000, priority: .p3, due: 6_600)
        let sorted = SlackItems.sorted([older, p0, overdueLater, notYet, overdueP1], split: .needsReply, now: Self.now)
        #expect(sorted.map(\.id) == ["b", "c", "d", "a", "e"])
        let rest = SlackItems.sorted([Self.item("x", offset: 0, split: .fyi), Self.item("y", offset: 100, split: .fyi)], split: .fyi, now: Self.now)
        #expect(rest.map(\.id) == ["y", "x"], "the rest newest first")
    }

    // MARK: - What the buddy says

    @Test func seenRemembersWhereItSatAndWhetherItWasLate() {
        let late = Self.item("late", due: 100), fine = Self.item("fine", due: 9_000)
        var reopened = Self.item("back")
        reopened.reopenedAt = Self.now
        let seen = SlackItems.seen([late, fine, reopened], now: Self.now)
        #expect(seen["late"] == .init(split: .needsReply, overdue: true, reopenedAt: nil))
        #expect(seen["fine"]?.overdue == false)
        #expect(seen["back"]?.reopenedAt == Self.now)
    }

    @Test func aThreadBackAfterDoneIsSaidOnceAndNotWhileSnoozedOrDone() {
        var item = Self.item("a", priority: .p2)
        item.reopenedAt = Self.now
        let before = SlackItems.seen([Self.item("a", priority: .p2, split: .done)], now: Self.now)
        let said = SlackItems.notices(before: before, after: [item], now: Self.now, settings: Self.settings, calendar: Self.utc)
        #expect(said.map(\.kind) == [.reopened] && said[0].text.hasPrefix("Back from Done: "))
        let again = SlackItems.notices(before: SlackItems.seen([item], now: Self.now), after: [item], now: Self.now, settings: Self.settings, calendar: Self.utc)
        #expect(again.isEmpty, "the same reopening is said once")
        var snoozed = item
        snoozed.machine.split = .snoozed
        #expect(SlackItems.notices(before: before, after: [snoozed], now: Self.now, settings: Self.settings, calendar: Self.utc).isEmpty)
    }

    @Test func anAskGoingPastItsReplyTimeIsSaidOnce() {
        let ask = Self.item("a", priority: .p2, due: 3_000)
        let onTime = SlackItems.seen([Self.item("a", priority: .p2, due: 9_000)], now: Self.now)
        let said = SlackItems.notices(before: onTime, after: [ask], now: Self.now, settings: Self.settings, calendar: Self.utc)
        #expect(said.map(\.kind) == [.overdue] && said[0].text.hasPrefix("Past its reply time: "))
        let late = SlackItems.seen([ask], now: Self.now)
        #expect(SlackItems.notices(before: late, after: [ask], now: Self.now, settings: Self.settings, calendar: Self.utc).isEmpty, "already late: quiet")
    }

    @Test func aNewP0OrP1IsSaidAndAP2IsNot() {
        let none: [String: SlackItems.Seen] = [:]
        let p0 = Self.item("p0", priority: .p0, due: 9_000, vip: true), p1 = Self.item("p1", priority: .p1, due: 9_000)
        let p2 = Self.item("p2", priority: .p2, due: 9_000)
        let said = SlackItems.notices(before: none, after: [p2, p1, p0], now: Self.now, settings: Self.settings, calendar: Self.utc)
        #expect(said.map(\.itemId) == ["p0", "p1"], "most pressing first, a P2 never")
        #expect(said.allSatisfy { $0.kind == .urgent } && said[0].vip && !said[1].vip)
        #expect(said[0].text == "P0 in Slack: #incidents @Mika Kato: look")
        // Already needing a reply at the last look: not new.
        let was = SlackItems.seen([p1], now: Self.now)
        #expect(SlackItems.notices(before: was, after: [p1], now: Self.now, settings: Self.settings, calendar: Self.utc).isEmpty)
        // An FYI that is P0 is not an ask.
        let fyi = Self.item("f", priority: .p0, split: .fyi)
        #expect(SlackItems.notices(before: none, after: [fyi], now: Self.now, settings: Self.settings, calendar: Self.utc).isEmpty)
    }

    @Test func inQuietHoursOnlyP0IsSaid() {
        let night = Self.utc.date(from: DateComponents(year: 2027, month: 1, day: 15, hour: 23))!
        let p0 = Self.item("p0", priority: .p0, due: 9_000), p1 = Self.item("p1", priority: .p1, due: 9_000)
        let said = SlackItems.notices(before: [:], after: [p0, p1], now: night, settings: Self.settings, calendar: Self.utc)
        #expect(said.map(\.itemId) == ["p0"])
        var open = Self.settings
        open.quietHours = nil
        #expect(SlackItems.notices(before: [:], after: [p0, p1], now: night, settings: open, calendar: Self.utc).count == 2)
    }

    // MARK: - Words

    @Test func aLineIsThePlaceTheAuthorAndTheSummaryOrTheFirstLine() {
        #expect(SlackItems.line(Self.item()) == "#incidents @Mika Kato: look")
        var bare = Self.item(priority: nil)
        bare.text = "first line\nsecond"
        #expect(SlackItems.line(bare) == "#incidents @Mika Kato: first line")
        var direct = Self.item()
        direct.channel = Self.dm
        #expect(SlackItems.line(direct).hasPrefix("DM @Mika Kato"))
    }

    @Test func sectionsGroupBySplitSettleAppPostsAndCountOverdue() {
        let ask = Self.item("ask", priority: .p0, due: 3_000)
        let waiting = Self.item("wait", offset: 100, split: .waitingOnOthers)
        let app = Self.item("app", offset: 200, priority: .p3, split: .fyi, expectsReply: false)
        let model = Self.item("fyi", offset: 300, priority: .p3, split: .fyi, by: .model, expectsReply: false)
        let s = SlackItems.sections([ask, waiting, app, model], now: Self.now)
        #expect(s.needsReply.map(\.id) == ["ask"] && s.waitingOnOthers.map(\.id) == ["wait"])
        #expect(s.settled.map(\.id) == ["app"] && s.fyi.map(\.id) == ["fyi"])
        #expect(s.open == 3 && s.overdue == 1)
        #expect(SlackWords.headline(s, settings: Self.settings, now: Self.now, calendar: Self.utc) == "3 open · 1 past its reply time · quiet hours from 20:00")
    }

    @Test func theRowsClockIsTheMachinesDue() {
        #expect(SlackWords.dueRow(Self.item(due: 3_600 - 720), now: Self.now) == "12 m over")
        #expect(SlackWords.dueRow(Self.item(due: 3_600 + 2_460), now: Self.now) == "in 41 m")
        #expect(SlackWords.trailing(Self.item(priority: .p3, split: .fyi, expectsReply: false), now: Self.now) == "no reply needed")
        #expect(SlackWords.trailing(Self.item(split: .waitingOnOthers), now: Self.now) == nil)
    }
}
