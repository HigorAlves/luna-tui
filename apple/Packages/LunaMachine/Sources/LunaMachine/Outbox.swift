import Foundation

/// Where an outbox is kept: a file in the app, memory in tests.
public protocol OutboxStore: Sendable {
    /// What was saved; nil when nothing was yet.
    func load() throws -> Data?
    func save(_ data: Data) throws
    /// Keeps a copy of what can't be read, apart and never deleted; answers its name.
    func setAside(_ data: Data) throws -> String
    /// Takes the store for one owner, before anything is read: what is answered is held while it is the
    /// owner's. Throws `Outbox.Refused.owned` while another has it, in this process or any other.
    func claim() throws -> AnyObject?
}

extension OutboxStore {
    /// A store no one else can reach.
    public func claim() throws -> AnyObject? { nil }
}

/// What already happened and the machine hasn't heard yet: focus minutes, a session's report. Never
/// something to be done: an action while the machine is down is refused, not queued, so there is no
/// kind for one. Each entry carries the idempotency key its request sends, the same across a retry
/// and a relaunch. It holds and orders; the caller does the sending. A store has one owner: an outbox
/// is shared, never copied (so it stays with whoever made it), and a second one over the same file is refused.
public final class Outbox {
    public enum Kind: String, LenientEnum, CaseIterable { case focus, sessionReport = "session_report", unknown }

    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public let key: String
        public let kind: Kind
        public let happenedAt: Date
        public let payload: WireValue
        public fileprivate(set) var tries: Int
        public var id: String { key }

        enum CodingKeys: String, CodingKey { case key, kind, happenedAt, payload, tries }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            key = try c.decode(String.self, forKey: .key)
            kind = try c.decode(Kind.self, forKey: .kind)
            happenedAt = try c.decode(Date.self, forKey: .happenedAt)
            payload = try c.decode(WireValue.self, forKey: .payload)
            tries = (try? c.decodeIfPresent(Int.self, forKey: .tries)) ?? 0
        }

        fileprivate init(key: String, kind: Kind, happenedAt: Date, payload: WireValue) {
            self.key = key
            self.kind = kind
            self.happenedAt = happenedAt
            self.payload = payload
            tries = 0
        }
    }

    public enum Refused: Error, Equatable, Sendable {
        /// In the future, or no kind of thing that happens.
        case notHappened
        /// The key names another entry.
        case keyTaken
        /// The machine takes keys of 1 to 200 characters.
        case badKey
        case full
        /// Another outbox has this file, here or in another Luna.
        case owned
    }

    /// A stored element: one this build sends, or one it only keeps (a newer build's).
    private enum Element: Sendable {
        case entry(Entry)
        case kept(WireValue)

        var isKept: Bool { if case .kept = self { true } else { false } }
    }

    private let store: any OutboxStore
    /// The store, taken; let go with this.
    private let hold: AnyObject?
    private let limit: Int
    private var elements: [Element]
    /// What was stored couldn't be read, or not all of it: the name it was set aside under, to be said.
    public let setAside: String?

    /// `keptLimit` is how many elements of a newer build's are kept; they take no place of `limit`.
    public init(store: any OutboxStore, limit: Int = 500, keptLimit: Int = 500) throws {
        self.store = store
        self.limit = limit
        hold = try store.claim()
        let data = try store.load() ?? Data()
        let stored = data.isEmpty ? [] : try? JSONDecoder().decode([Stored].self, from: data)
        var read = (stored ?? []).compactMap(\.value).map(Self.element)
        let spare = read.filter(\.isKept).count - keptLimit
        if spare > 0 {
            var drop = spare
            read.removeAll { element in
                guard element.isKept, drop > 0 else { return false }
                drop -= 1
                return true
            }
        }
        elements = read
        // Not all of it is held: the file as it was is kept apart before anything is written over it.
        guard read.count != stored?.count else { setAside = nil; return }
        setAside = try store.setAside(data)
        try store.save(Self.data(read))
    }

    /// One stored element; nil when it holds what no value can (a number out of range).
    private struct Stored: Decodable {
        let value: WireValue?
        init(from decoder: Decoder) throws { value = try? WireValue(from: decoder) }
    }

    private static func element(_ value: WireValue) -> Element {
        guard let data = try? encoder.encode(value), let entry = try? decoder.decode(Entry.self, from: data), entry.kind != .unknown else { return .kept(value) }
        return .entry(entry)
    }

    private static func data(_ elements: [Element]) throws -> Data {
        try encoder.encode(elements.map { element in
            switch element {
            case .kept(let value): value
            case .entry(let entry): try JSONDecoder().decode(WireValue.self, from: encoder.encode(entry))
            }
        })
    }

    /// What waits to be sent, in order.
    public var pending: [Entry] {
        elements.compactMap { if case .entry(let entry) = $0 { entry } else { nil } }
    }

    /// The one to send next.
    public var next: Entry? { pending.first }

    /// Keeps what happened; answers its key. The same entry again is the same entry.
    @discardableResult
    public func add(_ kind: Kind, key: String = UUID().uuidString, happenedAt: Date, payload: WireValue, now: Date = Date()) throws -> String {
        guard kind != .unknown, happenedAt <= now else { throw Refused.notHappened }
        guard (1...200).contains(key.count) else { throw Refused.badKey }
        if let held = pending.first(where: { $0.key == key }) {
            guard held.kind == kind, held.payload == payload else { throw Refused.keyTaken }
            return key
        }
        guard pending.count < limit else { throw Refused.full }
        try change { $0.append(.entry(Entry(key: key, kind: kind, happenedAt: happenedAt, payload: payload))) }
        return key
    }

    /// The machine has it.
    public func delivered(_ key: String) throws { try remove(key) }

    /// The machine will never take it: let go, so the rest can be sent.
    public func refused(_ key: String) throws { try remove(key) }

    /// It didn't go; it stays first, to be tried again.
    public func failed(_ key: String) throws {
        try change { elements in
            elements = elements.map { element in
                guard case .entry(var entry) = element, entry.key == key else { return element }
                entry.tries += 1
                return .entry(entry)
            }
        }
    }

    private func remove(_ key: String) throws {
        try change { $0.removeAll { if case .entry(let entry) = $0 { entry.key == key } else { false } } }
    }

    /// Saved first: what is held is never more than what is stored.
    private func change(_ edit: (inout [Element]) -> Void) throws {
        var edited = elements
        edit(&edited)
        try store.save(Self.data(edited))
        elements = edited
    }

    private static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .secondsSince1970
        e.outputFormatting = .sortedKeys
        return e
    }

    private static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .secondsSince1970
        return d
    }
}

/// An outbox in one file, readable by its user only, replaced whole at each change.
public struct FileOutboxStore: OutboxStore {
    public let url: URL

    public init(url: URL) { self.url = url }

    public func load() throws -> Data? {
        do { return try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    public func save(_ data: Data) throws {
        let fresh = folder.appending(path: ".\(url.lastPathComponent).\(UUID().uuidString)")
        try write(data, to: fresh)
        // rename(2) puts it in place whole, permissions and all.
        guard rename(fresh.path, url.path) == 0 else {
            let failure = errno
            try? FileManager.default.removeItem(at: fresh)
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        syncFolder()
    }

    public func setAside(_ data: Data) throws -> String {
        let stamp = Date().formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .current))
        let base = "\(url.lastPathComponent).unreadable-\(stamp)"
        for name in [base] + (2...100).map({ "\(base)-\($0)" }) {
            do { try write(data, to: folder.appending(path: name)) }
            catch let error as POSIXError where error.code == .EEXIST { continue }
            syncFolder()
            return name
        }
        throw POSIXError(.EEXIST)
    }

    /// The lock beside the file, which is replaced at each change and so can't carry one itself.
    public func claim() throws -> AnyObject? {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(folder.appending(path: ".\(url.lastPathComponent).owner").path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        // Held by the open file, not the process: a second one in this process is refused as any other's
        // is, and it ends with the process however it ends.
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let failure = errno
            Darwin.close(descriptor)
            if failure == EWOULDBLOCK { throw Outbox.Refused.owned }
            throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO)
        }
        return FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    private var folder: URL { url.deletingLastPathComponent() }

    /// A new file, its user's only, on the disk before this answers; never over another.
    private func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let descriptor = Darwin.open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    /// The rename itself, on the disk.
    private func syncFolder() {
        let descriptor = Darwin.open(folder.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return }
        _ = fsync(descriptor)
        Darwin.close(descriptor)
    }
}
