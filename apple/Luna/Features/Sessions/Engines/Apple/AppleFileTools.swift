import Foundation

/// The project's folder as Apple's runner may touch it: every path the model
/// names is resolved here first and refused when it is outside the folder
/// (absolute elsewhere, `..`, `~`, a symlink out), inside `.git`, a secret
/// (`.env`, keys, credentials) or over the size cap. Nothing here runs a
/// command: Apple's runner never has a shell.
struct AppleWorkspace: Sendable {
    /// The folder, its symlinks resolved, as every path is compared with.
    let root: URL
    /// The folder as the session names it (the model may echo it back).
    let named: URL

    /// A file larger than this is neither read nor written.
    nonisolated static let maxFileBytes = 256 * 1024
    /// Folders the search walks past: builds and dependencies, never the user's work.
    nonisolated static let skippedFolders: Set<String> = [".git", "node_modules", ".build", "DerivedData", "Pods", ".swiftpm", "build", "dist", ".next", ".venv", "venv", "__pycache__"]
    /// At most this many files are searched, so a huge tree can't hold a turn.
    nonisolated static let searchFileLimit = 4_000

    init(root: URL) {
        named = root.standardizedFileURL
        self.root = root.standardizedFileURL.resolvingSymlinksInPath()
    }

    enum Refusal: Error, Equatable, Sendable {
        case outside, parent, git, secret, tooLarge(bytes: Int), notFound, notText, isFolder, notFolder

        /// What the model is told, in a line it can act on.
        var note: String {
            switch self {
            case .outside:   "Refused: that path is outside the project's folder. Use a path relative to the project."
            case .parent:    "Refused: paths may not use \"..\". Use a path relative to the project's folder."
            case .git:       "Refused: .git is not readable or writable here."
            case .secret:    "Refused: that file may hold secrets (.env, keys, credentials). Leave it alone."
            case .tooLarge(let bytes): "Refused: the file is \(bytes / 1024) KB; Apple's runner reads and writes files up to \(AppleWorkspace.maxFileBytes / 1024) KB."
            case .notFound:  "No such file or folder."
            case .notText:   "Refused: not a text file."
            case .isFolder:  "That is a folder: use listFiles."
            case .notFolder: "That is a file: use readFile."
            }
        }
    }

    /// A path the model gave, as a URL inside the folder, or why not.
    func resolve(_ raw: String) -> Result<URL, Refusal> {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("~") { return .failure(.outside) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        if parts.contains("..") { return .failure(.parent) }
        if path.hasPrefix("/") {
            // The folder's own path, as the session or the system names it, is allowed back in.
            guard let inner = Self.relative(path, under: [named.path, root.path]) else { return .failure(.outside) }
            path = inner
        }
        let relative = path.split(separator: "/").filter { $0 != "." }.map(String.init)
        if let refusal = Self.refusal(for: relative) { return .failure(refusal) }
        let candidate = relative.reduce(root) { $0.appendingPathComponent($1) }
        // Symlinks resolved: through the nearest part that exists, the rest appended.
        let resolved = Self.resolvingExisting(candidate)
        guard resolved.path == root.path || resolved.path.hasPrefix(root.path + "/") else { return .failure(.outside) }
        let inside = resolved.path == root.path ? [] : String(resolved.path.dropFirst(root.path.count + 1)).split(separator: "/").map(String.init)
        if let refusal = Self.refusal(for: inside) { return .failure(refusal) }
        return .success(resolved)
    }

    /// The path relative to the folder, for rows and the model: "Sources/App.swift".
    func relativePath(_ url: URL) -> String {
        let p = url.standardizedFileURL.path
        if p == root.path { return "." }
        return p.hasPrefix(root.path + "/") ? String(p.dropFirst(root.path.count + 1)) : url.lastPathComponent
    }

    nonisolated private static func relative(_ path: String, under roots: [String]) -> String? {
        let standard = URL(fileURLWithPath: path).standardizedFileURL.path
        for r in roots {
            if standard == r { return "" }
            if standard.hasPrefix(r + "/") { return String(standard.dropFirst(r.count + 1)) }
        }
        return nil
    }

    nonisolated private static func resolvingExisting(_ url: URL) -> URL {
        var tail: [String] = []
        var head = url
        let fm = FileManager.default
        while !fm.fileExists(atPath: head.path), head.pathComponents.count > 1 {
            tail.insert(head.lastPathComponent, at: 0)
            head = head.deletingLastPathComponent()
        }
        return tail.reduce(head.resolvingSymlinksInPath()) { $0.appendingPathComponent($1) }.standardizedFileURL
    }

    /// `.git` anywhere, a secret's name last (or a secret's folder anywhere).
    nonisolated static func refusal(for parts: [String]) -> Refusal? {
        if parts.contains(where: { $0.lowercased() == ".git" }) { return .git }
        if parts.contains(where: { secretFolders.contains($0.lowercased()) }) { return .secret }
        if let last = parts.last, isSecret(last) { return .secret }
        return nil
    }

    nonisolated static let secretFolders: Set<String> = [".ssh", ".aws", ".gnupg", ".docker", ".kube"]
    nonisolated static let secretNames: Set<String> = [
        ".npmrc", ".netrc", ".pypirc", ".htpasswd", ".pgpass", ".dockercfg", "credentials", "credentials.json",
        "secrets.json", "secrets.yml", "secrets.yaml", "service-account.json", "auth.json", ".git-credentials",
    ]
    nonisolated static let secretExtensions: Set<String> = ["pem", "key", "p12", "pfx", "p8", "keystore", "jks", "ppk", "asc", "gpg", "mobileprovision"]

    /// A name that may hold a secret: `.env` and `.env.*`, keys, credentials.
    nonisolated static func isSecret(_ name: String) -> Bool {
        let n = name.lowercased()
        if n == ".env" || n.hasPrefix(".env.") || n.hasSuffix(".env") { return true }
        if secretNames.contains(n) { return true }
        if ["id_rsa", "id_dsa", "id_ecdsa", "id_ed25519"].contains(where: { n.hasPrefix($0) }) { return true }
        let ext = (n as NSString).pathExtension
        return secretExtensions.contains(ext)
    }
}

/// What a write would do, for the one approval queue: the notch's card and
/// the window's show it as Claude's Edit or Write.
struct AppleAsk: Equatable, Sendable {
    enum Tool: String, Sendable { case edit = "Edit", write = "Write" }
    let tool: Tool
    /// Absolute, inside the folder.
    let path: String
    /// The input as Claude's tool would carry it: `file_path`, and
    /// `old_string`/`new_string` or `content`.
    let input: [String: String]

    /// As a hook's PermissionRequest reads, for the queue. `agent` keeps it
    /// off the notch's sessions, which are Claude Code's.
    func payload(sessionId: String, cwd: String) -> [String: Any] {
        ["session_id": sessionId, "cwd": cwd, "agent": "apple", "tool_name": tool.rawValue, "tool_input": input]
    }
}

/// The user's click on a held write.
enum AppleDecision: Equatable, Sendable {
    case allow
    /// "Always": the rest of this session's writes go through without asking.
    case allowForSession
    case deny

    /// A held request's answer (`HookServer.streamDecision`'s body).
    nonisolated static func from(_ body: [String: Any]) -> AppleDecision {
        guard body["behavior"] as? String == "allow" else { return .deny }
        return body["updatedPermissions"] != nil ? .allowForSession : .allow
    }
}

/// What a session's mode lets Apple's runner do with a write: the composer's
/// modes, the same words as Claude's and Codex's.
enum AppleEditPolicy: Equatable, Sendable {
    /// Every write is held for the user's click.
    case ask
    /// Edits allowed: writes go through.
    case allow
    /// Nothing is written.
    case readOnly

    /// Its mode in Apple's own words (the composer's three).
    var mode: String {
        switch self {
        case .ask: "default"
        case .allow: "acceptEdits"
        case .readOnly: "plan"
        }
    }

    nonisolated static func of(mode: String) -> AppleEditPolicy {
        switch mode {
        case "acceptEdits", "bypassPermissions", "full-access", "danger-full-access": .allow
        case "plan", "read-only": .readOnly
        default: .ask
        }
    }
}

/// One call the model makes.
enum AppleToolCall: Equatable, Sendable {
    case list(path: String)
    case read(path: String, startLine: Int?, endLine: Int?)
    case search(query: String)
    case write(path: String, contents: String)
    case edit(path: String, find: String, replace: String)

    var name: String {
        switch self {
        case .list: "listFiles"
        case .read: "readFile"
        case .search: "searchFiles"
        case .write: "writeFile"
        case .edit: "editFile"
        }
    }
}

/// Apple's runner's five tools, decided here and nowhere else: the
/// FoundationModels adapters (`AppleRunModel.swift`) and tests both call
/// `call(_:)`. Reads answer at once; a write is held on the one approval
/// queue (`ask`) unless the mode allows edits, and a denial is the answer the
/// model reads. Each call is a row in the session's thread (`report`).
final class AppleFileTools: @unchecked Sendable {
    let workspace: AppleWorkspace
    /// The most a read, a listing or a search hands back, in characters: a
    /// share of the model's context, since every answer stays in it for the turn.
    let answerCharacters: Int
    private let policy: @Sendable () -> AppleEditPolicy
    private let ask: @Sendable (AppleAsk) async -> AppleDecision
    private let report: @Sendable (AgentEvent) -> Void
    private let lock = NSLock()
    private var allowedForSession = false

    init(workspace: AppleWorkspace, contextTokens: Int = AppleChatEngine.onDeviceTokens,
         policy: @escaping @Sendable () -> AppleEditPolicy,
         ask: @escaping @Sendable (AppleAsk) async -> AppleDecision,
         report: @escaping @Sendable (AgentEvent) -> Void = { _ in }) {
        self.workspace = workspace
        answerCharacters = Self.answerCharacters(contextTokens: contextTokens)
        self.policy = policy; self.ask = ask; self.report = report
    }

    /// About 30 % of the context: three characters a token, nine tenths of
    /// the context's tokens in characters; never under 2,000.
    nonisolated static func answerCharacters(contextTokens: Int) -> Int { max(2_000, contextTokens * 9 / 10) }

    nonisolated static let declined = "Nothing was changed: the user declined this change. Do not try it again; say what you would have changed instead."
    nonisolated static let readOnlyNote = "Nothing was changed: this session is read only. Say what you would change instead."

    /// The model's call, answered as text. Never throws: a refusal is an answer.
    func call(_ call: AppleToolCall) async -> String {
        let id = UUID().uuidString
        let (kind, label, detail) = row(call)
        var record = ToolRecord(id: id, kind: kind, label: label, detail: detail)
        if case .edit(_, let find, let replace) = call { record.diff = Diff.lines(old: Self.clip(find), new: Self.clip(replace)) }
        report(.toolStarted(record))
        let (output, failed) = await answer(call, record: &record)
        report(.toolFinished(id: id, output: output, isError: failed))
        return output
    }

    private func row(_ call: AppleToolCall) -> (ToolRecord.Kind, String, String) {
        let name = { (p: String) in p.isEmpty || p == "." ? "the project" : (p as NSString).lastPathComponent }
        switch call {
        case .list(let p):        return (.read, "List · \(name(p))", p.isEmpty ? "." : p)
        case .read(let p, _, _):  return (.read, "Read · \(name(p))", p)
        case .search(let q):      return (.read, "Search · \(q.prefix(40))", q)
        case .write(let p, _):    return (.edit, "Write · \(name(p))", p)
        case .edit(let p, _, _):  return (.edit, "Edit · \(name(p))", p)
        }
    }

    private func answer(_ call: AppleToolCall, record: inout ToolRecord) async -> (String, Bool) {
        switch call {
        case .list(let path): return list(path)
        case .read(let path, let start, let end): return read(path, start: start, end: end)
        case .search(let query): return search(query)
        case .write(let path, let contents): return await write(path, contents: contents, record: &record)
        case .edit(let path, let find, let replace): return await edit(path, find: find, replace: replace)
        }
    }

    // MARK: - Reading

    private func list(_ path: String) -> (String, Bool) {
        let url: URL
        switch workspace.resolve(path) { case .success(let u): url = u; case .failure(let r): return (r.note, true) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return (AppleWorkspace.Refusal.notFound.note, true) }
        guard isDir.boolValue else { return (AppleWorkspace.Refusal.notFolder.note, true) }
        let names = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        let rows = names.filter { $0.lowercased() != ".git" && !AppleWorkspace.isSecret($0) && $0 != ".DS_Store" }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { n -> String in
                var d: ObjCBool = false
                FileManager.default.fileExists(atPath: url.appendingPathComponent(n).path, isDirectory: &d)
                return d.boolValue ? n + "/" : n
            }
        guard !rows.isEmpty else { return ("(empty folder)", false) }
        return (Self.fit(rows, limit: answerCharacters), false)
    }

    private func read(_ path: String, start: Int?, end: Int?) -> (String, Bool) {
        switch text(at: path) {
        case .failure(let r): return (r.note, true)
        case .success(let (_, text)):
            let lines = text.components(separatedBy: "\n")
            let first = max(1, start ?? 1)
            guard first <= max(1, lines.count) else { return ("The file has \(lines.count) lines.", true) }
            let last = min(lines.count, max(first, end ?? lines.count))
            var out = "Lines \(first)–\(last) of \(lines.count):\n"
            var shownLast = first - 1
            for n in first...last {
                let line = "\(n): \(lines[n - 1])\n"
                if out.count + line.count > answerCharacters { break }
                out += line
                shownLast = n
            }
            if shownLast < last { out += "[Cut at line \(shownLast): read on with startLine \(shownLast + 1).]" }
            return (out, false)
        }
    }

    private func search(_ query: String) -> (String, Bool) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ("Give a word or a phrase to search for.", true) }
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: workspace.root, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey],
                                         options: [.skipsPackageDescendants]) else { return (AppleWorkspace.Refusal.notFound.note, true) }
        var hits: [String] = []
        var scanned = 0
        var size = 0
        for case let url as URL in walker {
            let name = url.lastPathComponent
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
            if values?.isDirectory == true {
                if AppleWorkspace.skippedFolders.contains(name) || AppleWorkspace.secretFolders.contains(name.lowercased()) { walker.skipDescendants() }
                continue
            }
            // A symlink is followed only by a read, which resolves it; the walk stays in the folder.
            if values?.isSymbolicLink == true || AppleWorkspace.isSecret(name) { continue }
            scanned += 1
            if scanned > AppleWorkspace.searchFileLimit { hits.append("[Stopped after \(AppleWorkspace.searchFileLimit) files.]"); break }
            let rel = workspace.relativePath(url)
            if name.localizedCaseInsensitiveContains(q) { hits.append("\(rel) (name)") }
            guard (values?.fileSize ?? 0) <= AppleWorkspace.maxFileBytes, let data = try? Data(contentsOf: url),
                  !data.contains(0), let text = String(data: data, encoding: .utf8) else { continue }
            for (i, line) in text.components(separatedBy: "\n").enumerated() where line.localizedCaseInsensitiveContains(q) {
                hits.append("\(rel):\(i + 1): \(line.trimmingCharacters(in: .whitespaces).prefix(160))")
                if hits.count >= 60 { break }
            }
            size = hits.reduce(0) { $0 + $1.count + 1 }
            if hits.count >= 60 || size > answerCharacters { break }
        }
        guard !hits.isEmpty else { return ("Nothing matches \"\(q)\".", false) }
        return (Self.fit(hits, limit: answerCharacters), false)
    }

    /// A file's text, refused past the cap, when binary, or when it's a folder.
    private func text(at path: String) -> Result<(URL, String), AppleWorkspace.Refusal> {
        let url: URL
        switch workspace.resolve(path) { case .success(let u): url = u; case .failure(let r): return .failure(r) }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { return .failure(.notFound) }
        if isDir.boolValue { return .failure(.isFolder) }
        let bytes = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        if bytes > AppleWorkspace.maxFileBytes { return .failure(.tooLarge(bytes: bytes)) }
        guard let data = try? Data(contentsOf: url), !data.contains(0), let text = String(data: data, encoding: .utf8) else { return .failure(.notText) }
        return .success((url, text))
    }

    // MARK: - Writing

    private func write(_ path: String, contents: String, record: inout ToolRecord) async -> (String, Bool) {
        let url: URL
        switch workspace.resolve(path) { case .success(let u): url = u; case .failure(let r): return (r.note, true) }
        let bytes = contents.utf8.count
        if bytes > AppleWorkspace.maxFileBytes { return (AppleWorkspace.Refusal.tooLarge(bytes: bytes).note, true) }
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        if isDir.boolValue { return ("That is a folder; give a file's path.", true) }
        var old = ""
        if exists {
            switch text(at: path) {
            case .failure(let r): return (r.note, true)
            case .success(let (_, t)): old = t
            }
        }
        record.diff = Diff.lines(old: Self.clip(old), new: Self.clip(contents))
        // The row shows what would change while the card asks.
        report(.toolUpdated(record))
        if let refusal = await permit(AppleAsk(tool: .write, path: url.path, input: ["file_path": url.path, "content": contents])) {
            return (refusal, true)
        }
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url, options: .atomic)
        } catch { return ("Could not write it: \(error.localizedDescription)", true) }
        return (exists ? "Wrote \(workspace.relativePath(url)) (\(bytes) bytes)." : "Created \(workspace.relativePath(url)) (\(bytes) bytes).", false)
    }

    private func edit(_ path: String, find: String, replace: String) async -> (String, Bool) {
        guard !find.isEmpty else { return ("Give the exact text to find; to make a new file use writeFile.", true) }
        let (url, text): (URL, String)
        switch self.text(at: path) { case .success(let v): (url, text) = v; case .failure(let r): return (r.note, true) }
        let count = text.components(separatedBy: find).count - 1
        if count == 0 { return ("Nothing was changed. Not found: the text to find is not in \(workspace.relativePath(url)). Read the file and copy it exactly.", true) }
        if count > 1 { return ("Nothing was changed. Found \(count) times in \(workspace.relativePath(url)): give more of the text around it, so it is found once.", true) }
        let updated = text.replacingOccurrences(of: find, with: replace)
        if updated.utf8.count > AppleWorkspace.maxFileBytes { return (AppleWorkspace.Refusal.tooLarge(bytes: updated.utf8.count).note, true) }
        if let refusal = await permit(AppleAsk(tool: .edit, path: url.path, input: ["file_path": url.path, "old_string": find, "new_string": replace])) {
            return (refusal, true)
        }
        do { try Data(updated.utf8).write(to: url, options: .atomic) } catch { return ("Could not write it: \(error.localizedDescription)", true) }
        return ("Edited \(workspace.relativePath(url)).", false)
    }

    /// Nil when the write may go ahead: the mode allows edits, "Always" was
    /// clicked this session, or the user allows this one on the queue.
    private func permit(_ request: AppleAsk) async -> String? {
        switch policy() {
        case .readOnly: return Self.readOnlyNote
        case .allow: return nil
        case .ask:
            if lock.withLock({ allowedForSession }) { return nil }
            switch await ask(request) {
            case .allow: return nil
            case .allowForSession: lock.withLock { allowedForSession = true }; return nil
            case .deny: return Self.declined
            }
        }
    }

    // MARK: - Helpers

    /// Lines joined up to `limit` characters, and how many were left out.
    nonisolated static func fit(_ rows: [String], limit: Int) -> String {
        var out: [String] = []
        var size = 0
        for r in rows {
            if size + r.count + 1 > limit { out.append("… and \(rows.count - out.count) more"); break }
            out.append(r)
            size += r.count + 1
        }
        return out.joined(separator: "\n")
    }

    /// The thread's diff draws a few hundred lines at most.
    nonisolated static func clip(_ text: String) -> String {
        let lines = text.components(separatedBy: "\n")
        return lines.count > 300 ? lines.prefix(300).joined(separator: "\n") : text
    }
}
