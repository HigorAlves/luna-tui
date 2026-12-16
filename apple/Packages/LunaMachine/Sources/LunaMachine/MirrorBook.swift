import Foundation

/// The machine's values of one kind by id, as a list read and the stream say them, each with the
/// user's changes on top (`Mirror`). Pure. Answers, lists and the stream come in any order: a list
/// replaces what was held when it was asked for, and nothing heard since.
public struct MirrorBook<Value: Sendable>: Sendable {
    private var mirrors: [String: Mirror<Value>] = [:]
    /// When each last changed here, in `mark`s.
    private var changed: [String: Int] = [:]
    /// Now, for a list about to be asked.
    public private(set) var mark = 0

    public init() {}

    /// What to draw, by id.
    public var visible: [String: Value] { mirrors.compactMapValues(\.visible) }
    /// Nothing is held, what is gone and text that waits included.
    public var isEmpty: Bool { mirrors.isEmpty }
    /// Those that are there.
    public var ids: Set<String> { Set(mirrors.filter { $0.value.server != nil }.keys) }
    /// Text a person wrote that waits, by what it is on; what is gone included.
    public var conflicts: [(id: String, conflict: Mirror<Value>.Conflict)] {
        // Nearly always none: only those with one are put in order.
        mirrors.filter { !$0.value.conflicts.isEmpty }.sorted { $0.key < $1.key }.flatMap { id, mirror in mirror.conflicts.map { (id, $0) } }
    }

    /// One of them, for `Mirror.send(_:on:_:)`: `\.book["t1"]`.
    public subscript(id: String) -> Mirror<Value> {
        get { mirrors[id] ?? Mirror() }
        set {
            if newValue.version != mirrors[id]?.version || (newValue.server == nil) != (mirrors[id]?.server == nil) { stamp(id) }
            mirrors[id] = newValue.isEmpty ? nil : newValue
        }
    }

    /// The stream's word, or a read of one.
    public mutating func heard(_ id: String, _ value: Value, version: Int) {
        stamp(id)
        mirrors[id, default: Mirror()].heard(value, version: version)
    }

    /// It is gone, as of `version`: what is older doesn't bring it back.
    public mutating func gone(_ id: String, version: Int) {
        stamp(id)
        mirrors[id, default: Mirror()].gone(version: version)
    }

    /// The machine's whole list, asked for at `askedAt` (`mark` just before): what isn't in it goes, and
    /// its numbers are the ones that count, except for what changed since it was asked. Edits on their
    /// way and text that waits stay.
    public mutating func adopt(_ list: [(id: String, value: Value, version: Int)], askedAt: Int) {
        let since = Set(changed.filter { $0.value > askedAt }.keys)
        let listed = Set(list.map(\.id))
        for id in mirrors.keys where !since.contains(id) && !listed.contains(id) { mirrors[id]?.leave() }
        for row in list {
            if since.contains(row.id) { mirrors[row.id, default: Mirror()].heard(row.value, version: row.version) }
            else { mirrors[row.id, default: Mirror()].adopt(row.value, version: row.version) }
        }
        mirrors = mirrors.filter { !$0.value.isEmpty }
        changed = changed.filter { since.contains($0.key) }
    }

    /// As if nothing was ever read; `mark` goes on, so a list asked before can't be taken for a new one.
    public mutating func forget() {
        mirrors = [:]
        changed = [:]
        mark += 1
    }

    private mutating func stamp(_ id: String) {
        mark += 1
        changed[id] = mark
    }
}
