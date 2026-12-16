import Testing
import Foundation
import SwiftData
@testable import Luna
import LunaCore
import LunaDesign

/// Earlier builds kept focus history in `focus.json`. It moves into the store
/// once, and an import cut short (records saved, file not yet renamed) must
/// not count a day twice when the next launch runs it again.
@MainActor
@Suite(.serialized)
struct LegacyImportTests {

    private struct Fixture {
        let folder: URL
        let file: URL
        let context: ModelContext

        var records: [FocusSessionRecord] {
            ((try? context.fetch(FetchDescriptor<FocusSessionRecord>(sortBy: [SortDescriptor(\.day)]))) ?? [])
        }

        func exists(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: folder.appending(path: name).path(percentEncoded: false))
        }
    }

    private func fixture(_ contents: String?) throws -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appending(path: "LegacyImportTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "focus.json")
        if let contents { try Data(contents.utf8).write(to: file) }
        let store = try LunaStore(mode: .local(.testHost), inMemory: true)
        return Fixture(folder: folder, file: file, context: ModelContext(store.container))
    }

    private let threeDays = """
    {"days":[{"date":"2026-01-01","minutes":50,"sessions":2},
             {"date":"2026-01-02","minutes":25,"sessions":1},
             {"date":"2026-01-03","minutes":75,"sessions":3}]}
    """

    @Test func eachDayBecomesOneRecordAndTheFileIsSetAside() throws {
        let f = try fixture(threeDays)
        defer { try? FileManager.default.removeItem(at: f.folder) }

        #expect(LegacyImport.importFocus(from: f.file, into: f.context, device: "mac") == 3)
        #expect(f.records.map(\.day) == ["2026-01-01", "2026-01-02", "2026-01-03"])
        #expect(f.records.map(\.minutes) == [50, 25, 75])
        #expect(f.records.map(\.count) == [2, 1, 3])
        #expect(f.records.allSatisfy { $0.deviceId == "mac" })
        #expect(!f.exists("focus.json"))
        #expect(f.exists("focus.json.imported"))
    }

    @Test func importingTwiceWritesNothingTheSecondTime() throws {
        let f = try fixture(threeDays)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        LegacyImport.importFocus(from: f.file, into: f.context, device: "mac")
        #expect(LegacyImport.importFocus(from: f.file, into: f.context, device: "mac") == 0)
        #expect(f.records.count == 3)
    }

    /// The records were saved but Luna quit before the rename.
    @Test func anImportCutShortAddsNoDuplicates() throws {
        let f = try fixture(threeDays)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        LegacyImport.importFocus(from: f.file, into: f.context, device: "mac")
        try FileManager.default.moveItem(at: f.folder.appending(path: "focus.json.imported"), to: f.file)

        #expect(LegacyImport.importFocus(from: f.file, into: f.context, device: "mac") == 0)
        #expect(f.records.count == 3)
        #expect(f.exists("focus.json.imported"), "and the file is set aside this time")
    }

    @Test func recordIdsComeFromTheDeviceAndTheDay() {
        let id = LegacyImport.recordID(device: "mac", day: "2026-01-01")
        #expect(id == LegacyImport.recordID(device: "mac", day: "2026-01-01"))
        #expect(id != LegacyImport.recordID(device: "mac", day: "2026-01-02"))
        #expect(id != LegacyImport.recordID(device: "other", day: "2026-01-01"))
        #expect(id.uuidString.dropFirst(14).first == "8", "a version 8 (custom hash) UUID")
    }

    /// Losing a focus history is annoying; refusing to launch over it would be worse.
    @Test func aCorruptFileImportsNothingAndIsLeftAlone() throws {
        let f = try fixture("not json at all")
        defer { try? FileManager.default.removeItem(at: f.folder) }
        #expect(LegacyImport.importFocus(from: f.file, into: f.context, device: "mac") == 0)
        #expect(f.records.isEmpty)
        #expect(f.exists("focus.json"))
    }

    @Test func noFileImportsNothing() throws {
        let f = try fixture(nil)
        defer { try? FileManager.default.removeItem(at: f.folder) }
        #expect(LegacyImport.importFocus(from: f.file, into: f.context, device: "mac") == 0)
        #expect(!f.exists("focus.json.imported"))
    }
}
