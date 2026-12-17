import Foundation
import Testing
@testable import LunaMachine

private final class MemoryStore: OutboxStore, @unchecked Sendable {
    var data: Data?
    var fails = false
    var saves = 0
    init(_ text: String? = nil) { data = text.map { Data($0.utf8) } }
    func load() throws -> Data? { data }
    func save(_ data: Data) throws {
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        self.data = data
        saves += 1
    }
    var aside: [Data] = []
    func setAside(_ data: Data) throws -> String {
        if fails { throw CocoaError(.fileWriteOutOfSpace) }
        aside.append(data)
        return "aside-\(aside.count)"
    }
}

@Suite struct OutboxTests {
    private let now = Date(timeIntervalSince1970: 1_000_000)

    @Test func anEntryKeepsItsKeyAcrossALaunch() throws {
        let store = MemoryStore()
        let box = try Outbox(store: store)
        let key = try box.add(.focus, happenedAt: now - 60, payload: ["minutes": 25], now: now)
        #expect(!key.isEmpty)
        let again = try Outbox(store: store)
        #expect(again.next?.key == key && again.next?.kind == .focus && again.next?.payload == ["minutes": 25])
        #expect(again.next?.happenedAt == now - 60)
        try again.delivered(key)
        #expect(again.next == nil)
        #expect(try Outbox(store: store).pending.isEmpty)
    }

    @Test func theSameKeyIsOneEntry() throws {
        let box = try Outbox(store: MemoryStore())
        try box.add(.sessionReport, key: "s1", happenedAt: now, payload: "first", now: now)
        try box.add(.sessionReport, key: "s1", happenedAt: now, payload: "first", now: now)
        #expect(box.pending.count == 1)
        // The machine would answer the second body with the first's: it isn't the same thing that happened.
        #expect(throws: Outbox.Refused.keyTaken) { try box.add(.sessionReport, key: "s1", happenedAt: now, payload: "other", now: now) }
        #expect(throws: Outbox.Refused.badKey) { try box.add(.focus, key: "", happenedAt: now, payload: nil, now: now) }
        #expect(throws: Outbox.Refused.badKey) { try box.add(.focus, key: String(repeating: "k", count: 201), happenedAt: now, payload: nil, now: now) }
    }

    @Test func onlyWhatAlreadyHappenedGoesIn() throws {
        let box = try Outbox(store: MemoryStore())
        #expect(throws: Outbox.Refused.notHappened) { try box.add(.focus, happenedAt: now + 60, payload: nil, now: now) }
        #expect(throws: Outbox.Refused.notHappened) { try box.add(.unknown, happenedAt: now, payload: nil, now: now) }
        #expect(box.pending.isEmpty)
        // Nothing a person asks to be done has a kind here.
        #expect(Outbox.Kind.allCases == [.focus, .sessionReport, .unknown])
    }

    @Test func theyGoInOrderAndARefusedOneLeavesTheRest() throws {
        let box = try Outbox(store: MemoryStore())
        try box.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        try box.add(.focus, key: "b", happenedAt: now, payload: nil, now: now)
        try box.failed("a")
        #expect(box.next?.key == "a" && box.next?.tries == 1)
        try box.refused("a")
        #expect(box.next?.key == "b")
    }

    @Test func whatThisBuildCantReadIsKeptAndNeverSent() throws {
        let store = MemoryStore(#"[{"key":"n","kind":"gossip","happenedAt":1,"payload":{"x":1}},{"oops":true},{"key":"f","kind":"focus","happenedAt":2,"payload":null}]"#)
        let box = try Outbox(store: store)
        #expect(box.pending.map(\.key) == ["f"] && box.next?.key == "f")
        try box.delivered("f")
        #expect(box.next == nil)
        let kept = try JSONDecoder().decode(WireValue.self, from: try #require(store.data))
        #expect(kept == .array([.object(["key": "n", "kind": "gossip", "happenedAt": 1, "payload": .object(["x": 1])]), .object(["oops": true])]))
    }

    @Test(arguments: ["not json", #"{"a":1}"#, #"[{"key":"a","#])
    func aStoreThatCantBeReadIsSetAsideSaidAndStartedOver(_ text: String) throws {
        let store = MemoryStore(text)
        let box = try Outbox(store: store)
        #expect(box.pending.isEmpty && box.setAside == "aside-1" && store.aside == [Data(text.utf8)])
        try box.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        let again = try Outbox(store: store)
        #expect(again.pending.map(\.key) == ["a"] && again.setAside == nil)
    }

    /// It can't be set aside: nothing is written over it.
    @Test func whatCantBeSetAsideIsLeftAsItIs() {
        let store = MemoryStore("not json")
        store.fails = true
        #expect(throws: CocoaError.self) { try Outbox(store: store) }
        #expect(store.data == Data("not json".utf8))
    }

    @Test func anEmptyFileHoldsNothing() throws {
        let store = MemoryStore("")
        let box = try Outbox(store: store)
        #expect(box.pending.isEmpty && box.setAside == nil && store.aside.isEmpty)
    }

    /// A number no build can hold: that element alone is out, and the file as it was is set aside.
    @Test func oneBadElementLeavesTheOthers() throws {
        let store = MemoryStore(#"[{"key":"f","kind":"focus","happenedAt":2,"payload":null},{"n":1e999},{"key":"g","kind":"focus","happenedAt":3,"payload":1}]"#)
        let before = try #require(store.data)
        let box = try Outbox(store: store)
        #expect(box.pending.map(\.key) == ["f", "g"] && box.setAside == "aside-1" && store.aside == [before])
        #expect(try Outbox(store: store).setAside == nil)
    }

    @Test func aWholeDoubleIsTheSameEntryAfterALaunch() throws {
        let store = MemoryStore()
        let box = try Outbox(store: store)
        try box.add(.focus, key: "a", happenedAt: now, payload: ["minutes": .double(25.0)], now: now)
        let again = try Outbox(store: store)
        try again.add(.focus, key: "a", happenedAt: now, payload: ["minutes": .double(25.0)], now: now)
        #expect(again.pending.count == 1)
    }

    @Test func aBigNumberInWhatIsKeptStaysAsItWas() throws {
        let store = MemoryStore(#"[{"n":18446744073709551615}]"#)
        let box = try Outbox(store: store)
        try box.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        #expect(String(decoding: try #require(store.data), as: UTF8.self).contains("18446744073709551615"))
    }

    @Test func whatIsOnlyKeptTakesNoPlaceAndHasItsOwnLimit() throws {
        let store = MemoryStore(#"[{"n":1},{"n":2},{"n":3}]"#)
        let box = try Outbox(store: store, limit: 1, keptLimit: 3)
        try box.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        #expect(box.pending.count == 1 && box.setAside == nil)
        // Past it the newest stay, and the whole is set aside first.
        let full = try Outbox(store: store, limit: 1, keptLimit: 2)
        #expect(full.setAside == "aside-1" && full.pending.map(\.key) == ["a"])
        #expect(String(decoding: try #require(store.data), as: UTF8.self).contains(#"{"n":1}"#) == false)
        #expect(String(decoding: try #require(store.data), as: UTF8.self).contains(#"{"n":3}"#))
    }

    @Test func aFileThatCantBeReadIsMovedAsideAndNeverDeleted() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileOutboxStore(url: folder.appending(path: "outbox.json"))
        for text in ["broken one", "broken two"] {
            try Data(text.utf8).write(to: store.url)
            let name = try #require(try Outbox(store: store).setAside)
            #expect(name.hasPrefix("outbox.json.unreadable-"))
            #expect(try String(contentsOf: folder.appending(path: name), encoding: .utf8) == text)
            let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: name).path)[.posixPermissions] as? Int
            #expect(mode == 0o600)
        }
        // Two in the same second are two files; what is left in place is a sound, empty outbox.
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("unreadable") }.count == 2)
        #expect(try Outbox(store: store).setAside == nil)
    }

    @Test func aWriteThatFailsChangesNothing() throws {
        let store = MemoryStore()
        let box = try Outbox(store: store)
        try box.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        store.fails = true
        #expect(throws: (any Error).self) { try box.add(.focus, key: "b", happenedAt: now, payload: nil, now: now) }
        #expect(throws: (any Error).self) { try box.delivered("a") }
        #expect(box.pending.map(\.key) == ["a"])
    }

    @Test func aFullOneRefusesRatherThanForgets() throws {
        let box = try Outbox(store: MemoryStore(), limit: 1)
        try box.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        #expect(throws: Outbox.Refused.full) { try box.add(.focus, key: "b", happenedAt: now, payload: nil, now: now) }
    }

    @Test func aFileStoreKeepsItForItsUserOnly() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = FileOutboxStore(url: folder.appending(path: "outbox.json"))
        #expect(try store.load() == nil)
        var box: Outbox? = try Outbox(store: store)
        try box?.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        box = nil
        box = try Outbox(store: store)
        #expect(box?.pending.map(\.key) == ["a"])
        try box?.add(.focus, key: "b", happenedAt: now, payload: nil, now: now)
        let mode = try FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    // MARK: One owner

    private func folder() -> URL { FileManager.default.temporaryDirectory.appending(path: UUID().uuidString) }

    /// Two over one file would each write what the other never had: the second is refused, and writes nothing.
    @Test func aFileHasOneOwner() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "outbox.json")
        let first = try Outbox(store: FileOutboxStore(url: url))
        try first.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        let before = try Data(contentsOf: url)
        #expect(throws: Outbox.Refused.owned) { try Outbox(store: FileOutboxStore(url: url)) }
        // Another spelling of the same file is the same file.
        #expect(throws: Outbox.Refused.owned) { try Outbox(store: FileOutboxStore(url: folder.appending(path: "./outbox.json"))) }
        #expect(try Data(contentsOf: url) == before)
        try first.add(.focus, key: "b", happenedAt: now, payload: nil, now: now)
        #expect(first.pending.map(\.key) == ["a", "b"])
        // Another file is another outbox.
        _ = try Outbox(store: FileOutboxStore(url: folder.appending(path: "other.json")))
    }

    @Test func anOwnerThatGoesLeavesItToTheNext() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "outbox.json")
        var first: Outbox? = try Outbox(store: FileOutboxStore(url: url))
        try first?.add(.focus, key: "a", happenedAt: now, payload: nil, now: now)
        first = nil
        let next = try Outbox(store: FileOutboxStore(url: url))
        #expect(next.pending.map(\.key) == ["a"])
        let mode = try FileManager.default.attributesOfItem(atPath: folder.appending(path: ".outbox.json.owner").path)[.posixPermissions] as? Int
        #expect(mode == 0o600)
    }

    /// A refused one, and one whose file can't be read, hold nothing.
    @Test func aRefusalKeepsNoHold() throws {
        let folder = folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "outbox.json")
        var first: Outbox? = try Outbox(store: FileOutboxStore(url: url))
        #expect(first != nil)
        #expect(throws: Outbox.Refused.owned) { try Outbox(store: FileOutboxStore(url: url)) }
        first = nil
        _ = try Outbox(store: FileOutboxStore(url: url))
    }
}
