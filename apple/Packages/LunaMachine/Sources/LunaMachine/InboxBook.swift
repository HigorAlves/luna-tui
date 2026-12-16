import Foundation

// What a client keeps of the machine's inbox: the list as last read, the marks on their way over it, and which
// notices were heard. Pure.

/// The machine's list with a person's marks on top. One mark per item at a time: the rev says which came first.
public struct InboxBook: Equatable, Sendable {
    private var items: [MachineInbox.Item] = []
    private var pending: [String: (mark: InboxMark, at: Date)] = [:]
    /// Moved by each answer: a list asked before it is older than it.
    public private(set) var mark = 0
    public private(set) var unreadable = 0

    public init() {}

    public static func == (a: InboxBook, b: InboxBook) -> Bool {
        a.items == b.items && a.mark == b.mark && a.unreadable == b.unreadable && a.pending.mapValues(\.mark) == b.pending.mapValues(\.mark)
    }

    /// A list read; false when a mark landed since it was asked.
    @discardableResult
    public mutating func adopt(_ inbox: MachineInbox, askedAt: Int) -> Bool {
        guard askedAt == mark else { return false }
        items = inbox.items.enumerated().sorted { a, b in
            let x = a.element.since ?? .distantFuture, y = b.element.since ?? .distantFuture
            return (x, a.offset) < (y, b.offset)
        }.map(\.element)
        unreadable = inbox.unreadable
        return true
    }

    /// Shown at once; what the machine answers ends it.
    public mutating func intend(_ mark: InboxMark, on key: String, now: Date) { pending[key] = (mark, now) }

    public mutating func kept(_ item: MachineInbox.Item) {
        pending[item.key] = nil
        mark += 1
        replace(item)
    }

    /// Taken back; `current` is the item as a 409 says it is.
    public mutating func refused(_ key: String, current: MachineInbox.Item?) {
        pending[key] = nil
        guard let current else { return }
        mark += 1
        replace(current)
    }

    private mutating func replace(_ item: MachineInbox.Item) {
        if let i = items.firstIndex(where: { $0.key == item.key }) { items[i] = item }
    }

    public func isPending(_ key: String) -> Bool { pending[key] != nil }

    /// The machine's own, with nothing on top: what a mark is made on.
    public func item(_ key: String) -> MachineInbox.Item? { items.first { $0.key == key } }

    /// Everything that waits, oldest first, less what is done or snoozed.
    public func shown(_ now: Date) -> [MachineInbox.Item] {
        items.map { item in
            guard let mine = pending[item.key] else { return item }
            var shown = item
            mine.mark.apply(&shown, now: mine.at)
            return shown
        }.filter { !$0.isHidden(now) }
    }

    /// The next moment a snooze ends by itself.
    public func wakes(after now: Date) -> Date? {
        items.compactMap { $0.doneAt == nil ? $0.snoozedUntil : nil }.filter { $0 > now }.min()
    }
}

/// Which notices were heard, kept on this Mac: each is said once, and never what already waited the first time.
public struct NoticeLedger: Codable, Equatable, Sendable {
    /// The last one heard: several of one moment are never skipped.
    public struct Cursor: Codable, Equatable, Sendable {
        public let at: String
        public let id: String
        public init(at: String, id: String) { (self.at, self.id) = (at, id) }
    }

    public static let remembered = 500
    public private(set) var cursor: Cursor?
    /// Ids heard, the last of them.
    public private(set) var said: [String] = []
    /// Nothing was ever heard here: what waits is heard and not said.
    public private(set) var isFirst = true

    public init() {}

    /// A page, oldest first: what is to be said of it.
    public mutating func take(_ page: [MachineNotice]) -> [MachineNotice] {
        let first = isFirst, known = Set(said)
        if let last = page.last(where: { $0.at != nil }), let at = last.at { cursor = Cursor(at: at, id: last.id) }
        let new = page.filter { !known.contains($0.id) }
        said = (said + new.map(\.id)).suffix(Self.remembered)
        return first ? [] : new.filter { $0.seenAt == nil && $0.kind != .unknown }
    }

    /// The last page was read.
    public mutating func caughtUp() { isFirst = false }

    /// One about each item, the one that presses most, where it came.
    public static func oneEach(_ notices: [MachineNotice]) -> [MachineNotice] {
        var at: [String: Int] = [:], out: [MachineNotice] = []
        for notice in notices {
            if let i = at[notice.itemKey] {
                if notice.kind.weight >= out[i].kind.weight { out[i] = notice }
            } else {
                at[notice.itemKey] = out.count
                out.append(notice)
            }
        }
        return out
    }
}

extension MachineNotice {
    /// The inbox's key of what it is about.
    public var itemKey: String { "\(ref.entity):\(ref.id)" }
}

extension MachineNotice.Kind {
    /// What presses most.
    public var weight: Int {
        switch self {
        case .escalated: 7
        case .needsYou: 6
        case .gateOverdue: 5
        case .slack: 4
        case .pr: 3
        case .stageOverdue, .paused: 2
        case .jiraMoved: 1
        case .unknown: 0
        }
    }
}

extension MachineDigest {
    public var isEmpty: Bool { ordered.isEmpty }
    /// As it is drawn: what needs you first.
    public var ordered: [Group] { [Name.needsYou, .shipped, .escalated, .closed].compactMap { name in groups.first { $0.group == name && !$0.taskIds.isEmpty } } }
    public func count(_ name: Name) -> Int { groups.first { $0.group == name }?.taskIds.count ?? 0 }

    /// "2 shipped · 3 need you · 1 gave up"; nil when nothing changed.
    public var line: String? {
        let parts = [(count(.shipped), "shipped"), (count(.needsYou), count(.needsYou) == 1 ? "needs you" : "need you"), (count(.escalated), "gave up"), (count(.closed), "closed")]
            .filter { $0.0 > 0 }.map { "\($0.0) \($0.1)" }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
