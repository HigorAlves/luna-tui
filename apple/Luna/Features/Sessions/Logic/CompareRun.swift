import Foundation

/// One prompt on two engines at once (docs/notch/SESSION-ROADMAP.md §4.16), pure:
/// each run's branch and worktree beside the project (`<repo>-worktrees/`),
/// the columns' words, and what Keep this one does.
enum CompareRun {
    /// `luna/compare-<n>-<engine>`: the run's branch, from the project's HEAD.
    nonisolated static func branch(_ n: Int, _ kind: AgentKind) -> String {
        "luna/compare-\(n)-\(SessionMentions.slug(kind.displayName))"
    }

    /// The next free number, from the branches the repository has.
    nonisolated static func next(after branches: [String]) -> Int {
        let used = branches.compactMap { b -> Int? in
            guard b.hasPrefix("luna/compare-") else { return nil }
            return Int(b.dropFirst("luna/compare-".count).prefix { $0.isNumber })
        }
        return (used.max() ?? 0) + 1
    }

    /// Two different engines, the first the one chosen; nil when there is only one.
    nonisolated static func engines(_ first: AgentKind, _ second: AgentKind?) -> [AgentKind]? {
        guard let second, second != first else { return nil }
        return [first, second]
    }

    /// A column's line: its state and what it changed, "+45 −12 · 3 files".
    nonisolated static func changed(_ messages: [AgentMessage], counts: (ToolRecord) -> (added: Int, removed: Int) = { Diff.counts($0.diff) }) -> String {
        var files = Set<String>(), added = 0, removed = 0
        for m in messages { guard let t = m.tool, t.kind == .edit else { continue }; files.insert(t.detail); let c = counts(t); added += c.added; removed += c.removed }
        return files.isEmpty ? "No changes yet" : "+\(added) −\(removed) · \(files.count) file\(files.count == 1 ? "" : "s")"
    }
}

/// Starting a comparison and keeping one side: the git it takes, from the
/// user's click only, direct build only, never in the test host. Each run is
/// an ordinary session in its own worktree; Keep this one applies that
/// worktree's changes (untracked files too) to the project's folder's working
/// tree with `git apply` (the user's index untouched; a conflict refuses the
/// whole patch, nothing half-applied), after a confirmation, then closes the
/// other session and removes its worktree (its branch stays).
@MainActor
enum CompareRunner {
    struct Failed: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// The prompt sent to each engine in its own worktree; the sessions' ids, in the engines' order.
    static func start(_ prompt: String, folder: URL, engines: [AgentKind], context: String = "", store: AgentSessionStore = .shared) async throws -> [UUID] {
        guard !HookServer.isTestHost else { throw Failed(message: "Not in the test host.") }
        let branches = (try? await ComposerGit.run(["-C", folder.path, "branch", "--format=%(refname:short)"], in: folder)) ?? ""
        let n = CompareRun.next(after: branches.split(whereSeparator: \.isNewline).map(String.init))
        let group = UUID()
        var ids: [UUID] = []
        for kind in engines {
            let branch = CompareRun.branch(n, kind)
            let dest = ComposerGit.worktreePath(project: folder, branch: branch)
            do { _ = try await ComposerGit.run(ComposerGit.worktreeArgs(folder, branch: branch, destination: dest, base: "HEAD"), in: folder) }
            catch { throw Failed(message: "Couldn't make a worktree for \(kind.displayName): \(error.localizedDescription)") }
            let id = try await store.open(kind: kind, cwd: dest, model: SessionsSettings.defaultModel(kind), mode: SessionsSettings.defaultMode(kind))
            store.setCompare(group, base: folder, for: id)
            ids.append(id)
        }
        for id in ids { try? await store.send(prompt, to: id, context: context) }
        return ids
    }

    /// The winner's changes onto the project's folder, then the others closed and their worktrees removed.
    static func keep(_ winner: UUID, store: AgentSessionStore = .shared) async throws {
        guard let w = store.sessions.first(where: { $0.id == winner }), let base = w.compareBase, let group = w.compareGroup else { return }
        guard let tree = await SessionCheckpoints.snapshot(w.cwd) else { throw Failed(message: "Couldn't read the worktree's changes.") }
        let patch = try await ComposerGit.run(["-C", w.cwd.path, "diff", "--binary", "HEAD", tree], in: w.cwd)
        if !patch.isEmpty {
            do { _ = try await ComposerGit.run(["-C", base.path, "apply", "--whitespace=nowarn", "-"], in: base, input: Data(patch.utf8)) }
            catch { throw Failed(message: "The changes don't apply cleanly to \(base.lastPathComponent) (it changed since the comparison began): nothing was applied. \(error.localizedDescription)") }
        }
        for other in store.sessions where other.compareGroup == group && other.id != winner {
            store.close(other.id)
            _ = try? await ComposerGit.run(["-C", base.path, "worktree", "remove", "--force", other.cwd.path], in: base)
        }
        store.setCompare(nil, base: nil, for: winner)
    }
}
