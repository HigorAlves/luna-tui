import Foundation
import LunaCore
import LunaRuntime

/// A session started outside Luna: Claude Code's from its transcript, or a
/// Codex thread from its own list. What is read of it is held in memory.
struct OutsideSession: Sendable, Identifiable, Equatable {
    enum Source: Sendable, Equatable { case claudeCode, codex }
    /// The agent's own session or thread id: what resumes it.
    let id: String
    let source: Source
    let title: String
    let folder: String
    let turns: Int?
    let lastActivity: Date
    /// Its prompts and replies (a Codex thread's preview only).
    var messages: [SessionSearch.Message] = []

    var kind: AgentKind { source == .codex ? .codex : .claudeCode }

    /// As search reads it.
    var entry: SessionSearch.Entry {
        SessionSearch.Entry(id: "outside:" + id, title: title, folder: folder, place: .outside,
                            source: kind.displayName, lastActivity: lastActivity, messages: messages)
    }
}

/// Sessions from Claude Code and Codex (Labs: Session tools): read only, from
/// `~/.claude/projects/*/*.jsonl` and Codex's `thread/list` on its
/// app-server, on demand (when the page or search shows), never polled or
/// watched, never in the test host. Nothing is written to them; nothing
/// leaves the Mac. Sessions Luna runs are skipped by their id.
enum OutsideSessions {
    /// The newest transcripts read, and each one's size read whole; past it, its head and tail.
    nonisolated static let transcriptLimit = 200
    nonisolated static let wholeBytes = 16 << 20
    /// A session's prompts and replies kept (its newest), each this long at most.
    nonisolated static let messageLimit = 400
    nonisolated static let textLimit = 4_000
    nonisolated static let codexLimit = 100
    nonisolated static var codexListParams: [String: Any] { ["limit": codexLimit] }

    nonisolated static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: s)
    }

    // MARK: - Claude Code

    /// Every transcript under Claude Code's projects folder, newest first, but those Luna runs.
    nonisolated static func claude(projects: URL, skipping: Set<String>, limit: Int = transcriptLimit) -> [OutsideSession] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        let folders = (try? fm.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        var files: [(url: URL, at: Date)] = []
        for folder in folders {
            for url in (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
            where url.pathExtension == "jsonl" && !skipping.contains(url.deletingPathExtension().lastPathComponent) {
                files.append((url, (try? url.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast))
            }
        }
        let newest = files.sorted { $0.at > $1.at }.prefix(limit)
        return ordered(newest.compactMap { claude(at: $0.url) })
    }

    /// One transcript, read only: a big one by its head and its tail.
    nonisolated static func claude(at url: URL) -> OutsideSession? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: 0)
        let data: Data
        if size <= UInt64(wholeBytes) {
            data = (try? handle.readToEnd()) ?? Data()
        } else {
            var joined = (try? handle.read(upToCount: wholeBytes * 3 / 4)) ?? Data()
            try? handle.seek(toOffset: size - UInt64(wholeBytes / 4))
            joined.append(Data("\n".utf8))
            joined.append((try? handle.readToEnd()) ?? Data())
            data = joined
        }
        return claude(text: String(decoding: data, as: UTF8.self), sessionId: url.deletingPathExtension().lastPathComponent)
    }

    /// A transcript's text: its prompts (not tool results, command output,
    /// meta lines or a subagent's), its replies' words, its folder, last
    /// time and name. Nil when it holds no prompt.
    nonisolated static func claude(text: String, sessionId: String) -> OutsideSession? {
        var folder: String?
        var last: Date?
        var lines: [(SessionSearch.Role?, String, Date?, Int?)] = []
        var prompts = 0
        for raw in text.split(separator: "\n") {
            guard let entry = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any] else { continue }
            if folder == nil, let cwd = entry["cwd"] as? String, !cwd.isEmpty { folder = cwd }
            let at = (entry["timestamp"] as? String).flatMap(date)
            if let at { last = max(last ?? at, at) }
            guard entry["isSidechain"] as? Bool != true, entry["isMeta"] as? Bool != true,
                  let type = entry["type"] as? String, type == "user" || type == "assistant",
                  let message = entry["message"] as? [String: Any] else { continue }
            let words = Self.words(message["content"]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !words.isEmpty else { continue }
            if type == "user" {
                // `<command-name>`, `<local-command-stdout>` and the like are the CLI's, not a prompt.
                guard !words.hasPrefix("<") else { continue }
                prompts += 1
                lines.append((.prompt, String(words.prefix(textLimit)), at, prompts))
            } else {
                lines.append((.reply, String(words.prefix(textLimit)), at, nil))
            }
        }
        guard prompts > 0, let folder else { return nil }
        let names = SessionName.names(inTranscript: text)
        let first = lines.first { $0.0 == .prompt }.flatMap { SessionName.clean($0.1) }
        let kept = Array(lines.suffix(messageLimit))
        return OutsideSession(id: sessionId, source: .claudeCode,
                              title: names.custom ?? names.ai ?? first ?? URL(fileURLWithPath: folder).lastPathComponent,
                              folder: folder, turns: prompts, lastActivity: last ?? .distantPast,
                              messages: SessionSearch.messages(kept))
    }

    /// A message's words: its text, or its text blocks (never a tool's input, a result or thinking).
    nonisolated static func words(_ content: Any?) -> String {
        if let s = content as? String { return s }
        guard let blocks = content as? [[String: Any]] else { return "" }
        return blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator: "\n\n")
    }

    // MARK: - Codex

    /// `thread/list`'s answer as sessions, but Luna's own threads.
    nonisolated static func codex(threadList result: [String: JSONValue], skipping: Set<String>) -> [OutsideSession] {
        guard let threads = (result["data"] ?? result["threads"])?.array else { return [] }
        return ordered(threads.compactMap { value -> OutsideSession? in
            guard case .object(let t) = value, let id = t["id"]?.string, !skipping.contains(id) else { return nil }
            let folder = t["cwd"]?.string ?? ""
            let preview = (t["preview"]?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let seconds = t["updatedAt"]?.double ?? t["createdAt"]?.double ?? 0
            let turns = t["turns"]?.array.flatMap { $0.isEmpty ? nil : $0.count }
            let title = SessionName.clean(preview) ?? (folder.isEmpty ? "Codex thread" : URL(fileURLWithPath: folder).lastPathComponent)
            let at = Date(timeIntervalSince1970: seconds)
            return OutsideSession(id: id, source: .codex, title: title, folder: folder, turns: turns, lastActivity: at,
                                  messages: preview.isEmpty ? [] : [SessionSearch.Message(role: .prompt, text: String(preview.prefix(textLimit)), at: at,
                                                                                          index: 0, anchorIndex: 0, number: 1)])
        })
    }

    /// Codex's threads, asked of `codex app-server` (`initialize`, then
    /// `thread/list`) on the CLI's own sign-in with no key in its
    /// environment; the process ends once it answers, or after ten seconds.
    nonisolated static func codexThreads(skipping: Set<String>) async -> [OutsideSession] {
        guard !HookServer.isTestHost else { return [] }
        let found = await LoginShell.locate(AgentKind.codex.tool, fallbacks: AgentKind.codex.fallbacks)
        guard let url = found.url else { return [] }
        let command = CodexAppServerTransport.command(direct: false, path: found.path, extra: [:], billing: .subscription, secret: nil)
        let process = LineProcess(executable: url, arguments: command.arguments,
                                  cwd: URL(fileURLWithPath: NSHomeDirectory()), environment: command.environment)
        guard (try? process.run()) != nil else { return [] }
        defer { process.stop() }
        process.write(line: JSONRPC.request(id: 1, method: "initialize", params: CodexFrames.initializeParams))
        let answer = await withTaskGroup(of: [String: JSONValue]?.self) { group in
            group.addTask {
                for await line in process.lines {
                    guard case .response(let id, let result, _)? = JSONRPC.decode(line) else { continue }
                    if id == 1 {
                        process.write(line: JSONRPC.notification(method: "initialized"))
                        process.write(line: JSONRPC.request(id: 2, method: "thread/list", params: codexListParams))
                    } else if id == 2 {
                        return result ?? [:]
                    }
                }
                return nil
            }
            group.addTask { try? await Task.sleep(for: .seconds(10)); return nil }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        return answer.map { codex(threadList: $0, skipping: skipping) } ?? []
    }

    // MARK: - Words

    nonisolated static func ordered(_ s: [OutsideSession]) -> [OutsideSession] {
        s.sorted { $0.lastActivity > $1.lastActivity }
    }

    /// "Claude Code · 9 Nov · 41 turns".
    nonisolated static func line(_ s: OutsideSession, calendar: Calendar = .current) -> String {
        let f = DateFormatter()
        f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "d MMM"
        var parts = [s.kind.displayName, f.string(from: s.lastActivity)]
        if let n = s.turns { parts.append("\(n) turn\(n == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }

    nonisolated static func showLabel(_ picked: Int) -> String { picked > 0 ? "Show \(picked) in Luna" : "Show in Luna" }
}

/// What was last read of the sessions outside Luna, read again on demand
/// (the page, or search, showing) when older than a minute. Never in the test host.
@MainActor
@Observable
final class OutsideSessionsReader {
    static let shared = OutsideSessionsReader()

    private(set) var sessions: [OutsideSession] = []
    private(set) var reading = false
    private(set) var hasRead = false
    @ObservationIgnored private var readAt: Date?
    @ObservationIgnored private let projects: URL?
    @ObservationIgnored private let codex: Bool

    init(projects: URL? = HookServer.isTestHost ? nil : ClaudeTitles.live.projects, codex: Bool = !HookServer.isTestHost) {
        self.projects = projects
        self.codex = codex
    }

    /// The sessions not in Luna: `skipping` the ids of those it has, open or in Previous.
    func listed(skipping: Set<String>) -> [OutsideSession] { sessions.filter { !skipping.contains($0.id) } }

    func read(skipping: Set<String>, ifOlderThan age: TimeInterval = 0) async {
        guard projects != nil || codex, !reading else { return }
        if let readAt, Date().timeIntervalSince(readAt) < age { return }
        reading = true
        defer { reading = false }
        let projects = projects, codex = codex
        let claude = await Task.detached(priority: .utility) {
            projects.map { OutsideSessions.claude(projects: $0, skipping: skipping) } ?? []
        }.value
        let threads = codex ? await OutsideSessions.codexThreads(skipping: skipping) : []
        sessions = OutsideSessions.ordered(claude + threads)
        readAt = Date()
        hasRead = true
    }
}
