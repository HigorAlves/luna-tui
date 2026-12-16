import Foundation
import LunaRuntime

/// Where a session's files stood before each prompt (docs/notch/SESSION-ROADMAP.md
/// §3.9), the same for every engine: the folder written as a git tree under a
/// temporary index (`git add -A` then `git write-tree`), which puts objects in
/// `.git` and nothing else — no ref, no branch, no commit, the user's index and
/// working tree untouched; ignored files are never read. A rewind shows what
/// goes back (`preview`), then restores the tree from the user's click only.
/// A folder that isn't a git repository has none, and Rewind says so. Never in
/// the test host. Unreferenced, the trees go with git's own pruning.
enum SessionCheckpoints {
    /// What a rewind does to one file.
    struct Change: Equatable, Sendable {
        enum Action: Equatable, Sendable { case revert, delete, restore }
        var path: String
        var action: Action
        var added: Int
        var removed: Int
    }

    // MARK: - Pure

    /// `git diff --no-renames --name-status <checkpoint> <now>`: from the
    /// checkpoint to now, so A (made since) is deleted by a rewind, D (gone
    /// since) restored, M reverted.
    nonisolated static func changes(nameStatus: String, numstat: String) -> [Change] {
        var lines: [String: (Int, Int)] = [:]
        for row in numstat.split(whereSeparator: \.isNewline) {
            let f = row.split(separator: "\t", maxSplits: 2).map(String.init)
            guard f.count == 3 else { continue }
            lines[f[2]] = (Int(f[0]) ?? 0, Int(f[1]) ?? 0)
        }
        return nameStatus.split(whereSeparator: \.isNewline).compactMap { row in
            let f = row.split(separator: "\t", maxSplits: 1).map(String.init)
            guard f.count == 2, let s = f[0].first else { return nil }
            let action: Change.Action = switch s { case "A": .delete; case "D": .restore; default: .revert }
            let n = lines[f[1]] ?? (0, 0)
            // Lines as the rewind sees them: what it takes out is what was added since.
            return Change(path: f[1], action: action, added: n.1, removed: n.0)
        }
    }

    nonisolated static func summary(_ changes: [Change]) -> String {
        let files = changes.count
        let added = changes.reduce(0) { $0 + $1.added }, removed = changes.reduce(0) { $0 + $1.removed }
        return files == 0 ? "No file changed since then" : "\(files) file\(files == 1 ? "" : "s") go back · +\(added) −\(removed)"
    }

    // MARK: - Live

    /// The folder's tree now, or nil when it isn't a repository (or in the test host).
    static func snapshot(_ folder: URL) async -> String? {
        guard !HookServer.isTestHost else { return nil }
        let index = FileManager.default.temporaryDirectory.appendingPathComponent("luna-checkpoint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        // The repository's own index first, for its stat cache: then only changed files are read.
        if let own = await git(["rev-parse", "--git-path", "index"], in: folder) {
            let path = own.hasPrefix("/") ? own : folder.appendingPathComponent(own).path
            try? FileManager.default.copyItem(atPath: path, toPath: index.path)
        }
        let env = ["GIT_INDEX_FILE": index.path]
        guard await git(["add", "-A"], in: folder, environment: env, timeout: 20) != nil else { return nil }
        return await git(["write-tree"], in: folder, environment: env)
    }

    /// What rewinding to `tree` would change, or nil when it can't be read.
    static func preview(_ tree: String, folder: URL) async -> [Change]? {
        guard let now = await snapshot(folder) else { return nil }
        guard let names = await git(["diff", "--no-renames", "--name-status", tree, now], in: folder, trim: false),
              let numbers = await git(["diff", "--no-renames", "--numstat", tree, now], in: folder, trim: false) else { return nil }
        return changes(nameStatus: names, numstat: numbers)
    }

    struct Failed: LocalizedError {
        var errorDescription: String? { "Luna couldn't put the files back: git refused. Nothing was changed after the first refusal." }
    }

    /// The folder's files as they were at `tree`: files made since are deleted, the rest written back.
    static func restore(_ tree: String, folder: URL) async throws {
        guard let changes = await preview(tree, folder: folder) else { throw Failed() }
        for c in changes where c.action == .delete {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(c.path))
        }
        let index = FileManager.default.temporaryDirectory.appendingPathComponent("luna-checkpoint-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: index) }
        let env = ["GIT_INDEX_FILE": index.path]
        guard await git(["read-tree", tree], in: folder, environment: env) != nil,
              await git(["checkout-index", "-a", "-f"], in: folder, environment: env, timeout: 30) != nil else { throw Failed() }
    }

    private static func git(_ args: [String], in folder: URL, environment: [String: String] = [:], timeout: TimeInterval = 10,
                            trim: Bool = true) async -> String? {
        guard let out = await LoginShell.run(ComposerGit.git, ["-C", folder.path] + args, path: nil, timeout: timeout, environment: environment),
              out.exitCode == 0 else { return nil }
        return trim ? out.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : out.stdout
    }
}
