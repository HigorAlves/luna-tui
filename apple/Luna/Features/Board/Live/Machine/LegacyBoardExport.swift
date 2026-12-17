import Foundation
import SwiftData

/// The board this Mac kept before it became the machine's, written out once, whole, as it was saved: the
/// records (`BoardStateRecord`, `BoardTaskRecord`) are only read here and never changed or deleted: they stay in
/// the store and your iCloud, retired. Offered from "Connect a Harness" as "Export my old board".
@MainActor
enum LegacyBoardExport {
    /// How many tickets the old board holds.
    static func tickets(in context: ModelContext) -> Int {
        (try? context.fetchCount(FetchDescriptor<BoardTaskRecord>())) ?? 0
    }

    /// The old board as one JSON document: its state (columns, projects, labels, settings) and every ticket, each as saved.
    static func json(in context: ModelContext) throws -> Data {
        func parsed(_ data: Data) -> Any { (try? JSONSerialization.jsonObject(with: data)) ?? NSNull() }
        let state = ((try? context.fetch(FetchDescriptor<BoardStateRecord>())) ?? []).max { $0.updatedAt < $1.updatedAt }
        let tasks = ((try? context.fetch(FetchDescriptor<BoardTaskRecord>())) ?? []).sorted { $0.updatedAt < $1.updatedAt }
        let whole: [String: Any] = ["state": state.map { parsed($0.payload) } ?? NSNull(), "tasks": tasks.map { parsed($0.payload) }]
        return try JSONSerialization.data(withJSONObject: whole, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// In `folder`, its user's only, never over an earlier export: the file's address.
    @discardableResult
    static func write(from context: ModelContext, to folder: URL = Self.folder, now: Date = Date()) throws -> URL {
        let files = FileManager.default
        try files.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = now.formatted(Date.ISO8601FormatStyle(dateSeparator: .omitted, timeSeparator: .omitted, timeZone: .current))
        let names = ["board-\(stamp)"] + (2...99).map { "board-\(stamp)-\($0)" }
        guard let name = names.first(where: { !files.fileExists(atPath: folder.appending(path: "\($0).json").path) }) else { throw CocoaError(.fileWriteFileExists) }
        let url = folder.appending(path: "\(name).json")
        try json(in: context).write(to: url, options: .withoutOverwriting)
        try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return url
    }

    /// Application Support/Luna/machine/exports.
    static var folder: URL { FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support/Luna/machine/exports") }
}
