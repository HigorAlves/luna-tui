import Foundation

/// One value of the machine's as Luna shows it: the server's, with the user's changes that are on
/// their way on top. Pure, in memory only: a change is shown while its request is out, never kept to
/// be sent later. A change ends by its own answer, 409 or failure; until then it stays on top of
/// whatever the server says, the echo of itself included, so it sets what it changes and never adds
/// to it (as `TicketPatch.apply` does). What a person wrote and the machine wouldn't take because it
/// moved (409 `stale_seq`) isn't dropped: it waits in `conflicts`, to be sent again or let go.
public struct Mirror<Value: Sendable>: Sendable {
    /// What a person wrote, by field.
    public typealias Changes = [String: WireValue]

    /// A change, by the id its request carries. `changes` is the text in it, when it is an edit of fields.
    public struct Edit: Sendable {
        public let id: String
        public let changes: Changes
        let apply: @Sendable (inout Value, Changes) -> Void

        /// `apply` sets the fields it is handed.
        public init(id: String, changes: Changes, setting apply: @escaping @Sendable (inout Value, Changes) -> Void) {
            self.id = id
            self.changes = changes
            self.apply = apply
        }

        public init(id: String, changes: Changes = [:], _ apply: @escaping @Sendable (inout Value) -> Void) {
            self.init(id: id, changes: changes) { value, _ in apply(&value) }
        }
    }

    /// An edit the machine didn't take because its field is another one now: the user's text, as they wrote it.
    public struct Conflict: Equatable, Sendable, Identifiable {
        public let id: String
        public let changes: Changes
        private let edit: Edit?

        public init(id: String, changes: Changes) { (self.id, self.changes, edit) = (id, changes, nil) }
        fileprivate init(_ edit: Edit, changes: Changes? = nil) { (id, self.changes, self.edit) = (edit.id, changes ?? edit.changes, edit) }
        fileprivate func less(_ fields: some Sequence<String>) -> Conflict? {
            let rest = changes.filter { !Set(fields).contains($0.key) }
            return rest.isEmpty ? nil : edit.map { Conflict($0, changes: rest) } ?? Conflict(id: id, changes: rest)
        }

        /// The edit to send again (its `changes` are the request's body), on the mirror's version as it is now.
        public var resending: Edit { Edit(id: id, changes: changes) { [edit] value, changes in edit?.apply(&value, changes) } }

        public static func == (a: Conflict, b: Conflict) -> Bool { a.id == b.id && a.changes == b.changes }
    }

    /// A value of the server's at its version.
    public struct Versioned: Sendable {
        public let value: Value
        public let version: Int
        public init(_ value: Value, version: Int) { (self.value, self.version) = (value, version) }
    }

    private struct Intent: Sendable {
        let edit: Edit
        /// It was sent again from a conflict: failing, it is one again.
        let wasConflict: Bool
    }

    /// The value as the server last said it; nil before it has, or once it is gone.
    public private(set) var server: Value?
    /// The server's version of it (a task's seq).
    public private(set) var version: Int?
    /// What the user wrote that the machine's own value stands in the way of, oldest first.
    public private(set) var conflicts: [Conflict] = []
    private var intents: [Intent] = []

    public init() {}

    /// What to draw.
    public var visible: Value? {
        guard var value = server else { return nil }
        for intent in intents { intent.edit.apply(&value, intent.edit.changes) }
        return value
    }

    /// Whether a change is on its way.
    public var isPending: Bool { !intents.isEmpty }

    /// The user's text waiting on a field; nil when none does.
    public func conflict(on field: String) -> Conflict? { conflicts.last { $0.changes[field] != nil } }

    /// Nothing of it is held: no value, no version, no change and no text.
    var isEmpty: Bool { server == nil && version == nil && intents.isEmpty && conflicts.isEmpty }

    // MARK: The server's word

    /// The server's value, by the stream or a read, under what is pending; an older one is old news.
    public mutating func heard(_ value: Value, version: Int) {
        guard version >= self.version ?? version else { return }
        adopt(value, version: version)
    }

    /// A list read's: whatever the number held, its own is the one that counts (another database's begin
    /// again). A list asked for before something was heard is `MirrorBook.adopt`'s to tell.
    public mutating func adopt(_ value: Value, version: Int) {
        server = value
        self.version = version
    }

    /// The server's value is gone: nothing is shown and nothing is pending. Text on its way is kept as
    /// conflicted, since only the person lets it go.
    public mutating func gone(version: Int) {
        guard version >= self.version ?? version else { return }
        leave()
        self.version = version
    }

    /// Off a list that was read whole: the same, with no number of its own.
    mutating func leave() {
        for intent in intents { keep(intent.edit) }
        intents = []
        server = nil
        version = nil
    }

    // MARK: The user's changes (`Mirror.send` calls these in the right order)

    /// Shows a change as its request goes out. Nothing to change yet: nothing is shown.
    public mutating func intend(_ edit: Edit) {
        guard server != nil else { return }
        let was = intents.first { $0.edit.id == edit.id }?.wasConflict ?? conflicts.contains { $0.id == edit.id }
        conflicts.removeAll { $0.id == edit.id }
        intents.removeAll { $0.edit.id == edit.id }
        intents.append(Intent(edit: edit, wasConflict: was))
    }

    public mutating func intend(_ id: String, changes: Changes = [:], _ apply: @escaping @Sendable (inout Value) -> Void) {
        intend(Edit(id: id, changes: changes, apply))
    }

    /// The request's answer: the server's now, with the other changes still on top. A person's text
    /// waiting on the fields it set is settled by it.
    public mutating func answered(_ id: String, with value: Value, version: Int) {
        taken(id)
        heard(value, version: version)
    }

    /// The request was taken, and its answer carries no value.
    public mutating func taken(_ id: String) {
        let edit = end(id)?.edit
        conflicts = conflicts.compactMap { $0.id == id ? nil : edit.map(\.changes.keys).map($0.less) ?? $0 }
    }

    /// A 409: the server's value is adopted when the answer carries it, and text in the change waits as
    /// conflicted. A change with no text is dropped.
    public mutating func conflicted(_ id: String, with value: Value, version: Int) {
        conflicted(id)
        heard(value, version: version)
    }

    public mutating func conflicted(_ id: String) {
        if let intent = end(id) { keep(intent.edit) }
    }

    /// The request failed: its change is taken back; one sent again from a conflict is one again.
    public mutating func failed(_ id: String) {
        if let intent = end(id), intent.wasConflict { keep(intent.edit) }
    }

    /// Shows conflicted text again as its request goes out: the version to send it on. Nil when there is
    /// none, or nothing to set it on.
    public mutating func resend(_ id: String) -> Int? {
        guard server != nil, let conflict = conflicts.first(where: { $0.id == id }) else { return nil }
        intend(conflict.resending)
        return version
    }

    /// The person lets their text go.
    public mutating func dismiss(_ id: String) { conflicts.removeAll { $0.id == id } }

    private mutating func end(_ id: String) -> Intent? {
        defer { intents.removeAll { $0.edit.id == id } }
        return intents.first { $0.edit.id == id }
    }

    private mutating func keep(_ edit: Edit) {
        guard !edit.changes.isEmpty else { return }
        conflicts.removeAll { $0.id == edit.id }
        conflicts.append(Conflict(edit))
    }
}

// MARK: - One call

extension Mirror {
    /// Shows `edit` on the mirror at `path`, sends it and always ends it, on every path out (an answer,
    /// a refusal, a cancellation): nothing is left pending. `request` answers the server's value, or nil
    /// when the answer carries none. `current` reads a 409 `stale_seq`'s item; the text is then in
    /// `conflicts`. Whatever went wrong is thrown, for its words.
    public static func send<Owner: AnyObject>(
        _ edit: Edit, on owner: Owner, _ path: ReferenceWritableKeyPath<Owner, Mirror>,
        isolation: isolated (any Actor)? = #isolation,
        current: (WireValue) -> Versioned? = { _ in nil },
        _ request: () async throws -> Versioned?
    ) async throws {
        var end: (inout Mirror) -> Void = { $0.failed(edit.id) }
        owner[keyPath: path].intend(edit)
        defer { end(&owner[keyPath: path]) }
        do {
            let answer = try await request()
            end = { mirror in
                if let answer { mirror.answered(edit.id, with: answer.value, version: answer.version) } else { mirror.taken(edit.id) }
            }
        } catch let error as MachineError {
            if case .staleSeq(let item) = error.refusal {
                let now = item.flatMap(current)
                end = { mirror in
                    if let now { mirror.conflicted(edit.id, with: now.value, version: now.version) } else { mirror.conflicted(edit.id) }
                }
            }
            throw error
        }
    }

    /// The same, the 409's item read as a wire type.
    public static func send<Owner: AnyObject, Wire: Decodable>(
        _ edit: Edit, on owner: Owner, _ path: ReferenceWritableKeyPath<Owner, Mirror>,
        isolation: isolated (any Actor)? = #isolation,
        current: (Wire) -> Versioned?,
        _ request: () async throws -> Versioned?
    ) async throws {
        try await send(edit, on: owner, path, isolation: isolation, current: { (item: WireValue) in (try? item.decoded(as: Wire.self)).flatMap(current) }, request)
    }
}
