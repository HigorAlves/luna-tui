import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// One container for everything Luna keeps, at a path of its own: the direct
/// build is not sandboxed, and SwiftData's `default.store` there is shared
/// with every other unsandboxed app.
@MainActor
@Suite(.serialized)
struct LunaStoreTests {

    /// Folders left by earlier runs, removed once before this process opens
    /// its first store. A test never deletes its own: a ModelContainer has no
    /// close, so SQLite may still hold the file when the test ends, and
    /// unlinking an open database is what "vnode unlinked while in use" warns of.
    private static let sweptEarlierRuns: Void = {
        let tmp = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tmp.path(percentEncoded: false))) ?? []
        for name in names where name.hasPrefix("LunaStoreTests-") {
            try? FileManager.default.removeItem(at: tmp.appending(path: name))
        }
    }()

    private func tempURL() -> URL {
        Self.sweptEarlierRuns
        return FileManager.default.temporaryDirectory
            .appending(path: "LunaStoreTests-\(UUID().uuidString)/Luna.store")
    }

    @Test func theStoreLivesInLunasApplicationSupportFolder() {
        #expect(LunaStore.url.path(percentEncoded: false).hasSuffix("Library/Application Support/Luna/Luna.store"))
    }

    @Test func anInMemoryStoreOpensOnTheVersionedSchema() throws {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        #expect(store.container.schema == Schema(versionedSchema: LunaSchemaCurrent.self))
        #expect(store.container.configurations.allSatisfy { $0.isStoredInMemoryOnly })
        #expect(store.mode == .local(.testHost))
    }

    /// Write with Luna added two models: a store from before opens on the new
    /// schema with its focus history intact, never moved aside.
    @Test func aVersionOneStoreMigratesKeepingItsRecords() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let v1 = Schema(versionedSchema: LunaSchemaV1.self)
            let old = try ModelContainer(for: v1, configurations: ModelConfiguration(schema: v1, url: url, cloudKitDatabase: .none))
            let context = ModelContext(old)
            context.insert(FocusSessionRecord(deviceId: "mac", day: "2026-10-01", minutes: 25))
            try context.save()
        }
        let store = try LunaStore(mode: .local(.testHost), url: url)
        #expect(try store.mainContext.fetch(FetchDescriptor<FocusSessionRecord>()).map(\.minutes) == [25])
        store.mainContext.insert(WritingPatternRecord(deviceId: "mac", day: "2026-10-01", rule: "since or for",
                                                      kind: "grammar", count: 1))
        try store.mainContext.save()
        #expect(try store.mainContext.fetch(FetchDescriptor<WritingPatternRecord>()).count == 1)
    }

    /// Desks added two models: a store from Write with Luna's schema opens on
    /// the new one with its focus and writing records intact.
    @Test func aVersionTwoStoreMigratesKeepingItsRecords() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let v2 = Schema(versionedSchema: LunaSchemaV2.self)
            let old = try ModelContainer(for: v2, configurations: ModelConfiguration(schema: v2, url: url, cloudKitDatabase: .none))
            let context = ModelContext(old)
            context.insert(FocusSessionRecord(deviceId: "mac", day: "2026-10-01", minutes: 25))
            context.insert(WritingPatternRecord(deviceId: "mac", day: "2026-10-01", rule: "since or for",
                                                kind: "grammar", count: 2))
            context.insert(WritingActivityRecord(deviceId: "mac", day: "2026-10-01"))
            try context.save()
        }
        let store = try LunaStore(mode: .local(.testHost), url: url)
        #expect(store.container.schema == Schema(versionedSchema: LunaSchemaCurrent.self))
        #expect(try store.mainContext.fetch(FetchDescriptor<FocusSessionRecord>()).map(\.minutes) == [25])
        #expect(try store.mainContext.fetch(FetchDescriptor<WritingPatternRecord>()).map(\.count) == [2])
        #expect(try store.mainContext.fetchCount(FetchDescriptor<WritingActivityRecord>()) == 1)
        store.mainContext.insert(DeskRecord(name: "Coding", slot: 1, displayShape: "1512x982@0,0"))
        try store.mainContext.save()
        #expect(try store.mainContext.fetch(FetchDescriptor<DeskRecord>()).map(\.name) == ["Coding"])
    }

    /// The board added two models: a store from Snapping 2's schema opens on
    /// the new one with its desks and focus intact, and takes board records.
    @Test func aVersionThreeStoreMigratesAndTakesTheBoard() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let v3 = Schema(versionedSchema: LunaSchemaV3.self)
            let old = try ModelContainer(for: v3, configurations: ModelConfiguration(schema: v3, url: url, cloudKitDatabase: .none))
            let context = ModelContext(old)
            context.insert(FocusSessionRecord(deviceId: "mac", day: "2026-10-01", minutes: 25))
            context.insert(DeskRecord(name: "Coding", slot: 1, displayShape: "1512x982@0,0"))
            try context.save()
        }
        let store = try LunaStore(mode: .local(.testHost), url: url)
        #expect(store.container.schema == Schema(versionedSchema: LunaSchemaCurrent.self))
        #expect(try store.mainContext.fetch(FetchDescriptor<DeskRecord>()).map(\.name) == ["Coding"])
        #expect(try store.mainContext.fetch(FetchDescriptor<FocusSessionRecord>()).map(\.minutes) == [25])
        store.mainContext.insert(BoardTaskRecord(payload: Data("{}".utf8)))
        store.mainContext.insert(BoardStateRecord(payload: Data("{}".utf8)))
        try store.mainContext.save()
        #expect(try store.mainContext.fetchCount(FetchDescriptor<BoardTaskRecord>()) == 1)
    }

    /// CloudKit's rules hold for the board's records: every attribute has a
    /// default or is optional, and nothing is unique.
    @Test func theBoardsRecordsFollowCloudKitsRules() {
        for entity in Schema([BoardTaskRecord.self, BoardStateRecord.self]).entities {
            for attribute in entity.attributes {
                #expect(attribute.defaultValue != nil || attribute.isOptional, "\(entity.name).\(attribute.name)")
                #expect(!attribute.isUnique, "\(entity.name).\(attribute.name)")
            }
        }
    }

    /// A desk owns its windows: they are saved with it and go when it goes.
    @Test func aDeskKeepsItsWindowsAndTakesThemWithIt() throws {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let context = store.mainContext
        let desk = DeskRecord(name: "Coding", slot: 1, displayShape: "1512x982@0,0")
        context.insert(desk)
        let window = DeskWindowRecord(bundleId: "com.apple.dt.Xcode", appName: "Xcode", orderInApp: 0,
                                      displayIndex: 0, x: 0, y: 0, w: 0.5, h: 1)
        context.insert(window)
        window.desk = desk
        try context.save()
        #expect(try context.fetch(FetchDescriptor<DeskRecord>()).first?.windows?.map(\.appName) == ["Xcode"])

        context.delete(desk)
        try context.save()
        #expect(try context.fetchCount(FetchDescriptor<DeskWindowRecord>()) == 0)
    }

    /// CloudKit's rules: a record made with no arguments is complete.
    @Test func deskRecordsAreAllDefaulted() {
        let desk = DeskRecord()
        #expect(desk.name == "" && desk.slot == 0 && desk.displayShape == "")
        #expect(desk.openMissingApps == false && desk.offerOnConnect == false)
        let window = DeskWindowRecord()
        #expect(window.bundleId == "" && window.orderInApp == 0 && window.w == 0 && window.desk == nil)
    }

    @Test func aRecordSavedInOneContextIsReadFromAnother() throws {
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        let writer = ModelContext(store.container)
        writer.insert(FocusSessionRecord(deviceId: "mac", day: "2026-01-01", endedAt: .now, minutes: 25))
        try writer.save()

        let read = try ModelContext(store.container).fetch(FetchDescriptor<FocusSessionRecord>())
        #expect(read.map(\.minutes) == [25])
    }

    @Test func anOnDiskStoreKeepsItsRecordsAcrossOpens() throws {
        let url = tempURL()
        do {
            let store = try LunaStore(mode: .local(.notEntitled), url: url)
            store.container.mainContext.insert(FocusSessionRecord(deviceId: "mac", day: "2026-01-01", minutes: 10))
            try store.container.mainContext.save()
        }
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))
        let again = try LunaStore(mode: .local(.notEntitled), url: url)
        #expect(try again.container.mainContext.fetchCount(FetchDescriptor<FocusSessionRecord>()) == 1)
    }

    /// Losing the store is bad; refusing to launch over it would be worse.
    @Test func aStoreThatWillNotOpenIsMovedAsideForAFreshOne() throws {
        let url = tempURL()
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: url)

        let store = LunaStore.open(mode: .local(.notEntitled), url: url)
        #expect(!store.inMemory)
        #expect(try store.container.mainContext.fetchCount(FetchDescriptor<FocusSessionRecord>()) == 0)
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        #expect(names.contains { $0.hasPrefix("Luna.store.broken-") }, "the old file is kept, renamed")
    }

    /// Saved chats added a model: a store from the board's schema opens on the
    /// new one with its tasks intact, and keeps sessions.
    @Test func aVersionFourStoreMigratesAndTakesSessions() throws {
        let url = tempURL()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            let v4 = Schema(versionedSchema: LunaSchemaV4.self)
            let old = try ModelContainer(for: v4, configurations: ModelConfiguration(schema: v4, url: url, cloudKitDatabase: .none))
            let context = ModelContext(old)
            context.insert(BoardTaskRecord(payload: Data("{}".utf8)))
            try context.save()
        }
        let store = try LunaStore(mode: .local(.testHost), url: url)
        #expect(store.container.schema == Schema(versionedSchema: LunaSchemaV5.self))
        #expect(try store.mainContext.fetchCount(FetchDescriptor<BoardTaskRecord>()) == 1)
        store.mainContext.insert(AgentSessionRecord(payload: Data("{}".utf8)))
        try store.mainContext.save()
        #expect(try store.mainContext.fetchCount(FetchDescriptor<AgentSessionRecord>()) == 1)
    }
}
