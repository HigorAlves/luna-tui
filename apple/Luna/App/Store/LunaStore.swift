import Foundation
import SwiftData

/// The one SwiftData container everything Luna keeps lives in, synced through
/// the user's own iCloud when `CloudSync` says so and on this Mac otherwise.
@MainActor
final class LunaStore {
    /// An explicit path: the direct build is not sandboxed, and SwiftData's
    /// `default.store` there is shared with every other unsandboxed app.
    nonisolated static let url = URL.applicationSupportDirectory.appending(path: "Luna/Luna.store")

    /// The app's store, reopened when the iCloud switch changes its mode.
    private(set) static var shared = make(mode: CloudSync.mode(enabled: CloudSync.enabled()))

    let container: ModelContainer
    let mode: CloudSync.Mode
    /// Tests' stores, the test host's, and the last resort when the disk fails.
    let inMemory: Bool

    /// The main thread's context, which the app's facades read and write.
    var mainContext: ModelContext { container.mainContext }

    init(mode: CloudSync.Mode, inMemory: Bool = false, url: URL = LunaStore.url) throws {
        let schema = Schema(versionedSchema: LunaSchemaCurrent.self)
        let configuration: ModelConfiguration
        if inMemory {
            configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        } else {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let database: ModelConfiguration.CloudKitDatabase = switch mode {
            case .cloud(let container): .private(container)
            case .local: .none
            }
            configuration = ModelConfiguration(schema: schema, url: url, cloudKitDatabase: database)
        }
        container = try ModelContainer(for: schema, migrationPlan: LunaMigrationPlan.self,
                                       configurations: configuration)
        self.mode = mode
        self.inMemory = inMemory
    }

    /// The app's store in `mode`. The test host's is in memory: tests never
    /// open the user's store, nor reach their iCloud.
    static func make(mode: CloudSync.Mode) -> LunaStore {
        HookServer.isTestHost ? try! LunaStore(mode: mode, inMemory: true) : open(mode: mode)
    }

    /// Opens `shared` again in `mode`, on the same file: turning iCloud off
    /// keeps everything on this Mac. Whoever reads the store rebinds to the new
    /// one; returns false, and keeps the store, when it is in that mode already.
    @discardableResult
    static func reopen(mode: CloudSync.Mode) -> Bool {
        guard mode != shared.mode else { return false }
        shared = make(mode: mode)
        return true
    }

    /// Opens the store at `url`, never failing: a store that will not open is
    /// moved aside (kept, renamed `.broken-<time>`) for a fresh one, and if
    /// even that fails Luna runs on memory. Losing history is annoying;
    /// refusing to launch over it would be worse.
    static func open(mode: CloudSync.Mode, url: URL = LunaStore.url) -> LunaStore {
        if let store = try? LunaStore(mode: mode, url: url) { return store }
        moveAside(url)
        if let store = try? LunaStore(mode: mode, url: url) { return store }
        return try! LunaStore(mode: mode, inMemory: true)
    }

    /// The store and SQLite's two companion files, renamed together.
    private static func moveAside(_ url: URL) {
        let stamp = Int(Date().timeIntervalSince1970)
        for suffix in ["", "-shm", "-wal"] {
            let file = URL(filePath: url.path(percentEncoded: false) + suffix)
            let aside = URL(filePath: url.path(percentEncoded: false) + suffix + ".broken-\(stamp)")
            try? FileManager.default.moveItem(at: file, to: aside)
        }
    }
}
