import Foundation
import Observation

/// Where each project lives on this Mac. Not synced: the project travels
/// through iCloud, but a path on one Mac means nothing on another, so each
/// Mac picks its own folder and only then shows Start. Observed: a folder
/// picked or cleared shows or hides Start at once.
@MainActor
@Observable
final class ProjectFolders {
    static let shared = ProjectFolders(defaults: HookServer.isTestHost ? nil : .standard)

    private static let key = "board.projectFolders"
    @ObservationIgnored private let defaults: UserDefaults?
    private var paths: [UUID: String]

    /// No defaults: held in memory only (tests, the test host).
    init(defaults: UserDefaults?) {
        self.defaults = defaults
        let raw = defaults?.dictionary(forKey: Self.key) as? [String: String] ?? [:]
        paths = Dictionary(uniqueKeysWithValues: raw.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
    }

    func folder(of project: UUID?) -> URL? {
        guard let project, let path = paths[project] else { return nil }
        return URL(fileURLWithPath: path)
    }

    func set(_ folder: URL?, for project: UUID) {
        paths[project] = folder?.standardizedFileURL.path
        defaults?.set(Dictionary(uniqueKeysWithValues: paths.map { ($0.key.uuidString, $0.value) }), forKey: Self.key)
    }

    /// The project whose folder this is, for a session started outside the board.
    /// Every project with a folder on this Mac.
    var all: [(project: UUID, folder: URL)] { paths.map { ($0.key, URL(fileURLWithPath: $0.value)) } }

    func project(at folder: URL) -> UUID? {
        let path = folder.standardizedFileURL.path
        return paths.first { $0.value == path }?.key
    }
}
