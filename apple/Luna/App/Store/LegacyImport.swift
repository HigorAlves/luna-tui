import Foundation
import CryptoKit
import SwiftData

/// Moves what earlier builds kept in JSON files into `LunaStore`, once.
///
/// Safe to run on every launch: a file is renamed `.imported` once its records
/// are saved, and each record's id is derived from what it stands for, so an
/// import cut short before the rename adds nothing the second time.
@MainActor
enum LegacyImport {
    static var focusURL: URL { URL.applicationSupportDirectory.appending(path: "Luna/focus.json") }

    /// At launch, before `PomodoroEngine.shared` first reads the history. Not
    /// from the test host, whose files are the user's.
    @discardableResult
    static func atLaunch(into context: @autoclosure () -> ModelContext = Composition.mainContext) -> Int {
        guard !HookServer.isTestHost else { return 0 }
        return importFocus(from: focusURL, into: context(), device: DeviceIdentity.current.id)
    }

    /// One record per day of `focus.json`, carrying the day's total and its
    /// session count. A missing or unreadable file imports nothing and stays
    /// where it is. Returns the records written.
    @discardableResult
    static func importFocus(from url: URL, into context: ModelContext, device: String) -> Int {
        guard let data = try? Data(contentsOf: url),
              let legacy = try? JSONDecoder().decode(FocusStore.self, from: data) else { return 0 }
        let saved = Set(((try? context.fetch(FetchDescriptor<FocusSessionRecord>())) ?? []).map(\.id))
        var written = 0
        for day in legacy.days where day.minutes > 0 {
            let id = recordID(device: device, day: day.date)
            guard !saved.contains(id) else { continue }
            context.insert(FocusSessionRecord(id: id, deviceId: device, day: day.date,
                                              endedAt: FocusStore.date(from: day.date) ?? .distantPast,
                                              minutes: day.minutes, count: max(1, day.sessions)))
            written += 1
        }
        // Not saved: keep the file, and try again next launch.
        guard (try? context.save()) != nil else { return 0 }
        let aside = url.appendingPathExtension("imported")
        try? FileManager.default.removeItem(at: aside)
        try? FileManager.default.moveItem(at: url, to: aside)
        return written
    }

    /// The same device and day always give the same id: the first 16 bytes of
    /// a SHA-256, marked as a version 8 (custom hash) UUID.
    nonisolated static func recordID(device: String, day: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("\(device)|\(day)|focus.json".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x80
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
