import Foundation

/// A coordinator's tools on Luna's MCP (Labs: Session tools, GxCoordinator
/// pin 40), pure: what a coordinator lists (`thread_propose`, `thread_send`,
/// `thread_read`, `work_update`), what a thread lists (`thread_report`), a
/// proposal read and refused, a thread's branch and worktree. A proposal
/// starts nothing: only Start N threads, the user's click, does. No tool
/// approves, answers, merges, closes or deletes anything.
enum CoordinatorTools {
    /// One thread a coordinator proposes.
    struct ThreadSpec: Equatable, Sendable {
        let name: String
        let prompt: String
        let engine: AgentKind
        /// `luna/…`, always.
        let branch: String
    }

    /// Threads one coordinator may have.
    nonisolated static let maxThreads = 6
    nonisolated static let nameLimit = 60
    nonisolated static let promptLimit = 16 << 10
    /// What `thread_read` hands back, at most.
    nonisolated static let readLimit = 6000

    nonisolated static let coordinatorNames: Set<String> = ["thread_propose", "thread_send", "thread_read", "work_update"]
    nonisolated static let threadNames: Set<String> = ["thread_report"]
    nonisolated static var names: Set<String> { coordinatorNames.union(threadNames) }

    nonisolated static var coordinatorTools: [[String: Any]] { [
        ["name": "thread_propose",
         "description": "Propose threads to split the work: each a separate agent session in its own git worktree beside this "
            + "repository. The user sees your plan as a card and nothing starts until they press Start; you're told when the threads "
            + "start. At most \(maxThreads) threads. End your turn after proposing.",
         "inputSchema": ["type": "object", "required": ["threads"], "properties": [
            "threads": ["type": "array", "items": ["type": "object", "required": ["name", "prompt"], "properties": [
                "name": ["type": "string", "description": "A few words: \"Mod side\"."],
                "prompt": ["type": "string", "description": "The thread's first message: its whole job."],
                "engine": ["type": "string", "enum": ["claude", "codex"], "description": "Claude Code (default) or Codex."],
                "worktree": ["type": "string", "description": "Its branch, under luna/: \"luna/held-mod\"."]]]]]]],
        ["name": "thread_send",
         "description": "Send a message to one of your own threads, by its name. It joins the thread's next turn. "
            + "This never approves or answers anything for the user.",
         "inputSchema": ["type": "object", "required": ["thread", "message"], "properties": [
            "thread": ["type": "string"], "message": ["type": "string"]]]],
        ["name": "thread_read",
         "description": "Read where one of your own threads stands: its status, what waits on the user, its last reply.",
         "inputSchema": ["type": "object", "required": ["thread"], "properties": ["thread": ["type": "string"]]]],
        ["name": "work_update",
         "description": "Keep your Work list, shown beside your chat: items W1, W2… with a status (needsYou, blocked, moving, "
            + "done), the thread they're in and a short note. An item with an id changes it; one without is added.",
         "inputSchema": ["type": "object", "required": ["items"], "properties": [
            "items": ["type": "array", "items": ["type": "object", "properties": [
                "id": ["type": "string"], "title": ["type": "string"],
                "status": ["type": "string", "enum": WorkItem.Status.allCases.map(\.rawValue)],
                "thread": ["type": "string"], "note": ["type": "string"]]]]]]],
    ] }

    nonisolated static var threadTools: [[String: Any]] { [
        ["name": "thread_report",
         "description": "Report to the coordinator that started you: what you did, what's next, what blocks you. Your final "
            + "reply at each turn's end goes to it anyway; use this to report sooner.",
         "inputSchema": ["type": "object", "required": ["report"], "properties": [
            "report": ["type": "string", "description": "A few sentences."]]]],
    ] }

    /// `{threads:[{name, prompt, engine?, worktree?}]}`, read and refused in words the agent can act on.
    nonisolated static func proposal(from json: String, kind: AgentKind, existing: Int = 0) -> Result<[ThreadSpec], Refusal> {
        guard let args = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              let threads = args["threads"] as? [[String: Any]], !threads.isEmpty else {
            return .failure(Refusal("thread_propose needs threads: [{name, prompt, engine?, worktree?}]."))
        }
        guard threads.count + existing <= maxThreads else {
            return .failure(Refusal("A coordinator has \(maxThreads) threads at most; you have \(existing)."))
        }
        var specs: [ThreadSpec] = []
        for raw in threads {
            let name = (raw["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let prompt = (raw["prompt"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, !prompt.isEmpty else { return .failure(Refusal("Each thread needs a name and a prompt.")) }
            guard !specs.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                return .failure(Refusal("Two threads are named \(name): names tell them apart."))
            }
            guard let engine = engine(raw["engine"] as? String, default: kind) else {
                return .failure(Refusal("A thread runs on Claude Code or Codex."))
            }
            specs.append(ThreadSpec(name: String(name.prefix(nameLimit)), prompt: String(prompt.prefix(promptLimit)), engine: engine,
                                    branch: branch(raw["worktree"] as? String, name: name)))
        }
        return .success(specs)
    }

    struct Refusal: Error, Equatable {
        let words: String
        init(_ words: String) { self.words = words }
    }

    /// "claude", "Claude Code", "codex"; none, the coordinator's own when it can be a thread's.
    nonisolated static func engine(_ raw: String?, default kind: AgentKind) -> AgentKind? {
        guard let raw = raw?.lowercased().trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return kind == .codex ? .codex : .claudeCode
        }
        if raw.hasPrefix("claude") { return .claudeCode }
        if raw.hasPrefix("codex") { return .codex }
        return nil
    }

    /// A branch Luna makes: lowercased words and dashes, always under `luna/`.
    nonisolated static func branch(_ raw: String?, name: String) -> String {
        func slug(_ s: String) -> String {
            let words = s.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
                .split(separator: "-").joined(separator: "-")
            return String(words.prefix(48)).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        }
        var given = (raw ?? "").trimmingCharacters(in: .whitespaces)
        if given.lowercased().hasPrefix("luna/") { given = String(given.dropFirst(5)) }
        let cut = slug(given)
        return "luna/" + (cut.isEmpty ? (slug(name).isEmpty ? "thread" : slug(name)) : cut)
    }

    /// Where a thread works: `<repo>-worktrees/<branch's name>`, `-2`, `-3`
    /// on a clash, as a ticket's run (`RunFolder`).
    nonisolated static func worktree(repo: URL, spec: ThreadSpec, branches: [String], exists: (URL) -> Bool) -> RunFolder.Worktree {
        let parent = repo.deletingLastPathComponent().appendingPathComponent("\(repo.lastPathComponent)-worktrees")
        let name = String(spec.branch.dropFirst("luna/".count))
        var n = 1
        while true {
            let suffix = n == 1 ? "" : "-\(n)"
            let folder = parent.appendingPathComponent(name + suffix)
            if !exists(folder) && !branches.contains(spec.branch + suffix) {
                return RunFolder.Worktree(repo: repo, folder: folder, branch: spec.branch + suffix)
            }
            n += 1
        }
    }

    /// What goes with a thread's first message, after its words.
    nonisolated static func threadContext(coordinator: String) -> String {
        "\n\n(You are a thread of the Luna coordinator session \"\(coordinator)\", in a git worktree of your own. Do only this job. "
            + "Your final reply at each turn's end goes to the coordinator as your report; thread_report reports sooner.)"
    }

    /// What goes with a coordinator's first message, after its words.
    nonisolated static let leadContext = "\n\n(You are a Luna coordinator. Plan the work and keep your Work list with work_update. "
        + "To split it, propose threads with thread_propose: the user starts them with a click, each in its own worktree. Then "
        + "thread_send and thread_read reach your own threads, whose reports come to you as messages. You never approve, answer, "
        + "merge or close anything: the user does.)"

    /// The coordinator hears its threads started: names and branches.
    nonisolated static func started(_ specs: [ThreadSpec]) -> String {
        "Started \(specs.count) thread\(specs.count == 1 ? "" : "s"): "
            + specs.map { "\($0.name) (\($0.branch))" }.joined(separator: ", ")
            + ". Their reports will come to you as messages; thread_send and thread_read reach them."
    }

    /// `thread_read`'s answer: where the thread stands, what waits on the user, its last reply.
    nonisolated static func read(_ s: AgentSession) -> String {
        var out = "\(s.title) · \(s.statusLabel) · \(s.kind.displayName) · \(s.cwd.lastPathComponent)"
        if let a = s.pendingApproval { out += "\nWaiting on the user: \(a.detail)" }
        if let reply = s.messages.last(where: { $0.role == .assistant })?.text {
            out += "\n\nLast reply:\n" + reply
        }
        return out.count > readLimit ? String(out.prefix(readLimit)) + "…" : out
    }
}
