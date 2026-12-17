import Foundation
import LunaDesign

/// One visit to the Inbox, from its opening to its closing: the queue as the
/// stories bar draws it (what was answered stays, green), which card is up,
/// and what you did, for Inbox zero's line. Pure: the queue's entries go in
/// with each question, so a body never waits for a sync to be right.
///
/// Closing forgets what was answered and keeps the place: esc, then the
/// notch opening again, comes back to the same card (docs/design/island/
/// island-redesign.html, "Inbox").
struct InboxVisit: Equatable {

    /// What an answer was, for the line Inbox zero says.
    enum Outcome: String, CaseIterable, Sendable {
        case allowed, denied, answered, approved, started, passed, handed, snoozed, done
    }

    /// One segment of the bar: an entry still waiting, or one answered.
    struct Row: Equatable {
        let id: String
        let hex: String
        let answered: Bool
    }

    /// Every id this visit has shown, in the queue's order.
    private(set) var order: [String] = []
    /// Each id's kind colour, kept for those answered once they leave the queue.
    private var hexes: [String: String] = [:]
    private(set) var answered: [String: Outcome] = [:]
    /// The card up, by id: it keeps its place as others come and go.
    private(set) var current: String? = nil
    /// Where the card up stood, for when it leaves without an answer.
    private var anchor = 0
    private(set) var startedAt: Date? = nil
    private(set) var lastAnswerAt: Date? = nil

    // MARK: - Reading

    /// The bar's rows: the visit's ids in order (those answered kept, those
    /// gone unanswered dropped), then entries new to it.
    func rows(_ entries: [InboxQueue.Entry]) -> [Row] {
        let live = Dictionary(entries.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out: [Row] = []
        var seen = Set<String>()
        for id in order {
            if answered[id] != nil {
                out.append(Row(id: id, hex: hexes[id] ?? "#FFFFFF", answered: true))
                seen.insert(id)
            } else if let e = live[id] {
                out.append(Row(id: id, hex: e.kind.hex, answered: false))
                seen.insert(id)
            }
        }
        for e in entries where !seen.contains(e.id) {
            out.append(Row(id: e.id, hex: e.kind.hex, answered: false))
        }
        return out
    }

    /// The row the card shows: the current one while it waits, else the next
    /// waiting after where it stood, else the first waiting. Nil when nothing waits.
    func currentIndex(_ rows: [Row]) -> Int? {
        let waiting = rows.indices.filter { !rows[$0].answered }
        guard !waiting.isEmpty else { return nil }
        if let c = current, let i = rows.firstIndex(where: { $0.id == c }) {
            if !rows[i].answered { return i }
            return waiting.first { $0 > i } ?? waiting.first
        }
        return waiting.first { $0 >= anchor } ?? waiting.last
    }

    /// The entry up, from the queue.
    func currentEntry(_ entries: [InboxQueue.Entry]) -> InboxQueue.Entry? {
        let rows = rows(entries)
        guard let i = currentIndex(rows) else { return nil }
        return entries.first { $0.id == rows[i].id }
    }

    /// The stories bar's segments, and which is current.
    func bar(_ entries: [InboxQueue.Entry]) -> (segments: [NotchStoriesBar.Segment], current: Int) {
        let rows = rows(entries)
        return (rows.map { NotchStoriesBar.Segment(hex: $0.hex, answered: $0.answered) }, currentIndex(rows) ?? max(rows.count - 1, 0))
    }

    /// "2 of 4": the card's place among every row, answered ones included.
    func position(_ entries: [InboxQueue.Entry]) -> (index: Int, count: Int) {
        let rows = rows(entries)
        return (currentIndex(rows) ?? max(rows.count - 1, 0), rows.count)
    }

    /// Everything shown this visit was answered, and nothing new waits.
    func isZero(_ entries: [InboxQueue.Entry]) -> Bool {
        let rows = rows(entries)
        return !answered.isEmpty && !rows.isEmpty && rows.allSatisfy(\.answered)
    }

    // MARK: - Moving

    /// The visit catches up with the queue: its rows become its order, the
    /// card up stays the one it was.
    mutating func sync(_ entries: [InboxQueue.Entry], now: Date = Date()) {
        if startedAt == nil, !entries.isEmpty { startedAt = now }
        let rows = rows(entries)
        for e in entries { hexes[e.id] = e.kind.hex }
        order = rows.map(\.id)
        settle(rows)
    }

    /// ← →: the next card waiting that way, stopping at the ends.
    mutating func step(_ delta: Int, _ entries: [InboxQueue.Entry]) {
        let rows = rows(entries)
        guard let i = currentIndex(rows), delta != 0 else { return }
        var j = i + delta
        while rows.indices.contains(j), rows[j].answered { j += delta }
        guard rows.indices.contains(j) else { return }
        current = rows[j].id
        anchor = j
    }

    /// ⇥: the next card waiting, round to the first; this one stays in the queue.
    mutating func skip(_ entries: [InboxQueue.Entry]) {
        let rows = rows(entries)
        guard let i = currentIndex(rows) else { return }
        let after = rows.indices.filter { $0 > i && !rows[$0].answered }
        let before = rows.indices.filter { $0 < i && !rows[$0].answered }
        guard let j = after.first ?? before.first else { return }
        current = rows[j].id
        anchor = j
    }

    /// Puts a card up: the notch opening unasked shows what blocks an agent.
    mutating func show(_ id: String, _ entries: [InboxQueue.Entry]) {
        let rows = rows(entries)
        guard let i = rows.firstIndex(where: { $0.id == id }), !rows[i].answered else { return }
        current = id
        anchor = i
    }

    /// An answer: the entry turns green and the next waiting comes up.
    mutating func record(_ id: String, _ outcome: Outcome, _ entries: [InboxQueue.Entry], now: Date = Date()) {
        if startedAt == nil { startedAt = now }
        if let e = entries.first(where: { $0.id == id }) { hexes[id] = e.kind.hex }
        if !order.contains(id) { order = rows(entries).map(\.id) }
        answered[id] = outcome
        lastAnswerAt = now
        let rows = rows(entries)
        settle(rows)
    }

    /// The island closed: the answers are forgotten, the place is kept.
    mutating func end() {
        order = order.filter { answered[$0] == nil }
        answered = [:]
        startedAt = nil
        lastAnswerAt = nil
    }

    private mutating func settle(_ rows: [Row]) {
        if let i = currentIndex(rows) {
            current = rows[i].id
            anchor = i
        }
    }

    // MARK: - Inbox zero's words

    /// "All four answered. Nothing waits on you."
    nonisolated static func headline(answered n: Int) -> String {
        let words = ["", "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten"]
        let lead = switch n {
        case 1: "Answered."
        case 2: "Both answered."
        case 3...10: "All \(words[n]) answered."
        default: "All \(n) answered."
        }
        return "\(lead) Nothing waits on you."
    }

    /// "2 allowed · 1 plan approved · 1 handed to an agent · in 3 m".
    nonisolated static func summary(_ outcomes: [Outcome], took: TimeInterval?) -> String {
        let n = { (o: Outcome) in outcomes.filter { $0 == o }.count }
        let plans = n(.approved) + n(.started)
        var parts: [String] = []
        if n(.allowed) > 0 { parts.append("\(n(.allowed)) allowed") }
        if n(.denied) > 0 { parts.append("\(n(.denied)) denied") }
        if n(.answered) > 0 { parts.append("\(n(.answered)) answered") }
        if plans > 0 { parts.append("\(plans) plan\(plans == 1 ? "" : "s") approved") }
        if n(.started) > 0 { parts.append("\(n(.started)) started") }
        if n(.passed) > 0 { parts.append("\(n(.passed)) looked right") }
        if n(.handed) > 0 { parts.append("\(n(.handed)) handed to \(n(.handed) == 1 ? "an agent" : "agents")") }
        if n(.snoozed) > 0 { parts.append("\(n(.snoozed)) snoozed") }
        if n(.done) > 0 { parts.append("\(n(.done)) done") }
        if let took { parts.append("in \(InboxQueue.age(.distantPast, now: Date.distantPast.addingTimeInterval(max(1, took))))") }
        return parts.joined(separator: " · ")
    }

    /// "Closing in 3 s · next: Standup in 12 m".
    nonisolated static func closing(in seconds: Int, next: String?) -> String {
        let lead = seconds > 0 ? "Closing in \(seconds) s" : "Closing"
        return next.map { "\(lead) · next: \($0)" } ?? lead
    }

    /// "Standup in 12 m": the next event, while it is today's.
    nonisolated static func next(title: String, startsIn: TimeInterval) -> String {
        startsIn <= 0 ? "\(title), now" : "\(title) in \(Inbox.span(startsIn))"
    }

    /// What this visit's answers were, oldest first.
    var outcomes: [Outcome] { order.compactMap { answered[$0] } }

    /// How long the answers took, from the visit's start to the last.
    var took: TimeInterval? {
        guard let s = startedAt, let e = lastAnswerAt else { return nil }
        return e.timeIntervalSince(s)
    }
}
